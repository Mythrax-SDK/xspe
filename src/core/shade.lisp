;;;; shade.lisp - the abstract programmable pipeline: stages, interfaces, 4-lane values, the shading machine.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GFX.LISP is the vocabulary of a GPU's fixed state; this file is that of
;;;; its programmable stages. A guest's shader programs (the RSX's vertex and
;;;; fragment programs, later the GameCube/Wii TEV, a fixed-function
;;;; combiner written as a program) and a host's shading language (SPIR-V)
;;;; both map to it, so ctil can match one against the other
;;;; (docs/shade.md).
;;;;
;;;; Values. A shading value is a VEC4: four IEEE single floats as a v128,
;;;; component i (x y z w) in lane i of width 32 (lane 0 most significant,
;;;; vec.lisp), each its bits. That is also how src/isa/spirv models a
;;;; v4f32, so a lane-wise operation of a guest and of SPIR-V are the same
;;;; VMAP over the same IEEE primitives (src/core/float.lisp):
;;;;
;;;;   (fmap (a b) (fmul :f32 :rne a b) x y)     ; lane-wise, on the bits
;;;;   ==> (vmap 32 (lambda (a b) (fmul :f32 :rne a b)) x y)
;;;;
;;;; Float constants are written (fconst :f32 1.0), the bits of 1.0.
;;;;
;;;; Swizzles (VEC4-SWIZZLE, 2 bits per component, component k of the
;;;; result from (ldb (byte 2 (* 2 k)) sel)), write masks (VEC4-MERGE, bit k
;;;; = component k), saturation (FSAT), condition codes (SHADE-COND-MASK:
;;;; which lanes of a condition register compare with 0 as asked).
;;;;
;;;; Stages and interfaces. A stage (SHADE-STAGE: vertex, fragment) reads
;;;; inputs and writes outputs through slots whose meaning is a SHADE-SLOT:
;;;; a vertex attribute, a value interpolated from the previous stage (a
;;;; varying, with an interpolation mode), the position, point size, clip
;;;; distances, the fragment's window position and facing, colour targets,
;;;; depth. It reads uniform banks (constants) and samples textures
;;;; (SHADE-DIM, projection, LOD bias or explicit LOD or gradients, shadow
;;;; compare). A guest translator records what a program uses in a
;;;; SHADE-IFACE; the host realises the declarations from it.
;;;;
;;;; The machine. SHADE is the state of one invocation of a stage, for
;;;; reference interpreters (the semantics executed in Lisp and C):
;;;; temporaries, inputs, outputs, constants, condition registers, address
;;;; registers (relative constant indexing), a program counter, a call
;;;; stack, loop counters, the kill flag. A guest ISA's instructions are
;;;; DEFINSNs over it (src/isa/rsx/vp.lisp, fp.lisp). Texture sampling and
;;;; derivatives are hooks (SHADE-SAMPLE, SHADE-DERIVATIVE) a harness
;;;; defines again.

(in-package :core)

;;; ---- enumerations: canonical codes (gfx-code reads them) -------------------------------------------

(defgfxenum shade-stage vertex fragment)

;; what an input or output slot carries
(defgfxenum shade-slot
  none
  attribute                             ; vertex input: an attribute (index = location)
  varying                               ; out of one stage, interpolated into the next (index = location)
  position                              ; vertex output: clip-space position
  point-size                            ; vertex output: x
  clip-distance                         ; vertex output: one distance (index = plane)
  frag-coord                            ; fragment input: window x y z, 1/w
  front-facing                          ; fragment input: the primitive faces the viewer
  color                                 ; fragment output: colour target (index = target)
  depth)                                ; fragment output: depth

(defgfxenum shade-interp smooth flat noperspective)

;; texture dimensionality (a 1D texture is a 2D one of height 1 on hosts that prefer it)
(defgfxenum shade-dim dim-1d dim-2d dim-3d dim-cube)

;; how a texture is sampled; projection and shadow compare are flags (SHADE-SAMPLE-...)
(defgfxenum shade-lod implicit bias explicit gradient)

(defconstant +shade-sample-project+ 1)  ; coordinates divided by w (or the last component) first
(defconstant +shade-sample-shadow+ 2)   ; a depth compare against the reference in the coordinates

;;; ---- float constants and transcendental functions: LOCAL HELPERS --------------------------
;;; Not (yet) in src/core/float.lisp, asked of its owner (docs/float.md):
;;;  - FCONST, a float literal as its bits, resolved when it expands;
;;;  - the transcendental functions IEEE 754-2019 9.2 recommends (exp, exp2,
;;;    log2, sin, cos, pow), which SPIR-V (GLSL.std.450), the RSX and the
;;;;   VUs' EFU use. Here each is the host's function on the value as a CL
;;;;   float of the format, as before the primitives: not correctly rounded,
;;;;   which none of those ISAs is either (their precision is their own
;;;;   rule: [VKSPEC]'s bounds, the RSX's and the EFU's approximations).

(defmacro fconst (fmt x)
  "the bits of the float literal X in FMT (:f32, :f64), a constant"
  (ecase fmt (:f32 (f32-bits (float x 1.0))) (:f64 (f64-bits (float x 1d0)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun host-float-form (fmt fn args)
    "FN (a function of float forms to a float form) on the bits ARGS in FMT, as bits"
    (ecase fmt
      (:f32 `(f32-bits ,(apply fn (mapcar (lambda (a) `(bits-f32 ,a)) args))))
      (:f64 `(f64-bits ,(apply fn (mapcar (lambda (a) `(bits-f64 ,a)) args)))))))

(defmacro fexp2 (fmt a) "2^A (local helper)" (host-float-form fmt (lambda (x) `(expt 2 ,x)) (list a)))
(defmacro fexp (fmt a) "e^A (local helper)" (host-float-form fmt (lambda (x) `(exp ,x)) (list a)))
(defmacro flog2 (fmt a) "log2(A) (local helper)" (host-float-form fmt (lambda (x) `(log ,x 2)) (list a)))
(defmacro fsin (fmt a) "sin(A) (local helper)" (host-float-form fmt (lambda (x) `(sin ,x)) (list a)))
(defmacro fcos (fmt a) "cos(A) (local helper)" (host-float-form fmt (lambda (x) `(cos ,x)) (list a)))
(defmacro fpow (fmt a b) "A^B (local helper)" (host-float-form fmt (lambda (x y) `(expt ,x ,y)) (list a b)))

;;; ---- 4-lane float values --------------------------------------------------------------------------

(deftype vec4 () '(unsigned-byte 128))

;; (fmap (a b ...) expr va vb ...): a lane-wise float operation; each
;; parameter is lane i of its vector (single float bits), EXPR gives the
;; lane's bits, written with the IEEE primitives
(defmacro fmap (params expr &rest vectors)
  `(vmap 32 (lambda ,params ,expr) ,@vectors))

;; (vec4-bits x y z w): four floats' bits
(defmacro vec4-bits (x y z w)
  `(logior (ash ,x 96) (ash ,y 64) (ash ,z 32) ,w))

;; (vec4 x y z w): four CL floats (for harnesses and tests)
(defmacro vec4 (x y z w)
  `(vec4-bits (f32-bits ,x) (f32-bits ,y) (f32-bits ,z) (f32-bits ,w)))

;; the bits f in every component
(defmacro vec4-splat (f) `(vsplat 32 ,f))

;; component i: its bits; its value as a CL float (for listings and harnesses)
(defmacro vec4-ref (v i) `(lane 32 ,v ,i))
(defmacro vec4-float (v i) `(bits-f32 (lane 32 ,v ,i)))

(defun vec4-swizzle (v sel)
  "component k of the result is component (ldb (byte 2 (* 2 k)) sel) of V"
  (declare (type vec4 v) (type (unsigned-byte 8) sel))
  (vlanes 32 (k) (lane 32 v (ldb (byte 2 (* 2 k)) sel))))

(defun vec4-merge (old new mask)
  "NEW in the components whose bit is set in MASK (bit k = component k), OLD elsewhere"
  (declare (type vec4 old new) (type (unsigned-byte 4) mask))
  (vlanes 32 (k) (if (logbitp k mask) (lane 32 new k) (lane 32 old k))))

(defun vec4-dot (n a b)
  "the dot product of the first N components (bits), summed in order x y z w, each step rounded"
  (declare (type vec4 a b) (type (unsigned-byte 3) n))
  (let ((s (fmul :f32 :rne (lane 32 a 0) (lane 32 b 0))))
    (declare (type u32 s))
    (dotimes (k (- n 1) s)
      (setq s (fadd :f32 :rne s (fmul :f32 :rne (lane 32 a (+ k 1)) (lane 32 b (+ k 1))))))))

(defun fsat (x)
  "the float X clamped to [0, 1]; a NaN becomes 0, -0 becomes +0"
  (declare (type u32 x))
  (cond ((= (flt :f32 (fconst :f32 1.0) x) 1) (fconst :f32 1.0))
        ((= (flt :f32 0 x) 1) x)
        (t 0)))

(defun fmax2 (a b)
  "B if A < B, else A: the maximum of C (a > b ? a : b), CL's MAX on floats; A when either is a NaN"
  (declare (type u32 a b))
  (if (= (flt :f32 a b) 1) b a))

(defun fmin2 (a b)
  "B if B < A, else A: CL's MIN on floats; A when either is a NaN"
  (declare (type u32 a b))
  (if (= (flt :f32 b a) 1) b a))

(defun fclamp (x lo hi)
  "min(max(X, LO), HI) as FMAX2 and FMIN2 (a NaN X stays a NaN)"
  (declare (type u32 x lo hi))
  (fmin2 (fmax2 x lo) hi))

(defun f32-floor (x)
  "the float bits of floor(X) (X float bits): exact, -0 kept"
  (declare (type (unsigned-byte 32) x))
  (fround-int :f32 :rdn x))

(defun f32-fract (x)
  "x - floor(x), as float bits"
  (declare (type (unsigned-byte 32) x))
  (fsub :f32 :rne x (fround-int :f32 :rdn x)))

(defun f32-sign (x)
  "-1, 0 or 1 by the sign of X (float bits); a zero stays itself, a NaN gives 0"
  (declare (type (unsigned-byte 32) x))
  (cond ((= (flt :f32 0 x) 1) (fconst :f32 1.0))
        ((= (flt :f32 x 0) 1) (fconst :f32 -1.0))
        (t (if (fnan-p :f32 x) 0 x))))

(defun shade-cond-mask (cc sel lt eq gt)
  "the 4-bit lane mask of the condition register CC (swizzled by SEL): lane k
   is set when its value compares with 0 as LT, EQ, GT ask (all three: always;
   none: never). A NaN is in no relation (except for always)."
  (declare (type vec4 cc) (type (unsigned-byte 8) sel) (type (unsigned-byte 1) lt eq gt))
  (let ((c (vec4-swizzle cc sel)) (m 0))
    (declare (type (unsigned-byte 4) m))
    (when (= (+ lt eq gt) 3)
      (return-from shade-cond-mask 15))
    (dotimes (k 4 m)
      (let ((f (lane 32 c k)))
        (when (or (and (= lt 1) (= (flt :f32 f 0) 1)) (and (= eq 1) (= (feq :f32 f 0) 1))
                  (and (= gt 1) (= (flt :f32 0 f) 1)))
          (setq m (logior m (ash 1 k))))))))

;;; ---- the interface of a stage ---------------------------------------------------------------------

(defmacro shade-slots () 32)            ; input and output slots per stage
(defmacro shade-samplers () 20)         ; texture units a stage may sample

(defstruct (shade-iface (:conc-name sif-))
  (stage 0 :type u8)
  ;; slot i: what it carries (a shade-slot code), its index, interpolation
  (in-kind (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (in-index (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (in-interp (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (in-used 0 :type u32)                 ; bit i: slot i is read
  (out-kind (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (out-index (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (out-used 0 :type u32)                ; bit i: slot i is written
  ;; uniform banks: vec4 counts (bank 0 the program's constants, bank 1 parameters)
  (bank-size (make-array 2 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (2)))
  ;; texture units: dimensionality (shade-dim), flags (+shade-sample-...+ ever used)
  (sampler-used 0 :type u32)
  (sampler-dim (make-array 20 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (20)))
  (sampler-flags (make-array 20 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (20)))
  ;; what the program does: discards, exports depth, uses derivatives
  (kills 0 :type u1)
  (derivatives 0 :type u1))

(defun shade-iface-reset (f stage)
  "make F the empty interface of STAGE (a shade-stage code)"
  (declare (type shade-iface f) (type u8 stage))
  (setf (sif-stage f) stage (sif-in-used f) 0 (sif-out-used f) 0 (sif-sampler-used f) 0
        (sif-kills f) 0 (sif-derivatives f) 0)
  (dotimes (i 32)
    (setf (aref (sif-in-kind f) i) 0 (aref (sif-in-index f) i) 0 (aref (sif-in-interp f) i) 0
          (aref (sif-out-kind f) i) 0 (aref (sif-out-index f) i) 0))
  (dotimes (i 2) (setf (aref (sif-bank-size f) i) 0))
  (dotimes (i 20) (setf (aref (sif-sampler-dim f) i) 0 (aref (sif-sampler-flags f) i) 0))
  nil)

(defun shade-iface-input (f slot kind index interp)
  "slot SLOT of F's inputs carries KIND (shade-slot) INDEX, interpolated as INTERP"
  (declare (type shade-iface f) (type u8 slot kind index interp))
  (setf (aref (sif-in-kind f) slot) kind (aref (sif-in-index f) slot) index
        (aref (sif-in-interp f) slot) interp)
  nil)

(defun shade-iface-output (f slot kind index)
  "slot SLOT of F's outputs carries KIND (shade-slot) INDEX"
  (declare (type shade-iface f) (type u8 slot kind index))
  (setf (aref (sif-out-kind f) slot) kind (aref (sif-out-index f) slot) index)
  nil)

;;; ---- the shading machine (reference interpretation) -----------------------------------------------

(defmacro shade-temps () 64)
(defmacro shade-consts () 512)
(defmacro shade-stack () 16)

;; registers are vec4s stored as 4 u32 words, component x first
(defstruct (shade (:conc-name sh-))
  (temp (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (in (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (out (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (const (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2048)))
  (cc (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (addr (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0) ; s32 lanes
   :type (simple-array (unsigned-byte 32) (8)))
  ;; control
  (pc 0 :type u32)
  (next 0 :type u32)                    ; the instruction after this one (set by the runner)
  (stack (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (sp 0 :type u8)
  (loop-count (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (loop-index (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) ; s32
   :type (simple-array (unsigned-byte 32) (4)))
  (loop-step (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)  ; s32
   :type (simple-array (unsigned-byte 32) (4)))
  (loop-start (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (loop-end (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (loops 0 :type u8)                    ; loop depth
  ;; structured ifs: where the taken branch's code ends (else) and the construct ends
  (if-else (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (if-end (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (ifs 0 :type u8)
  (base 0 :type u32)                    ; where the program is (a guest address), for programs in memory
  (branch-bits 0 :type u32)             ; static branch booleans (the RSX's transform branch bits)
  (facing 1 :type u1)                   ; fragment: 1 front-facing
  (killed 0 :type u1)
  (done 0 :type u1)
  (steps 0 :type u32)
  ;; which register lanes went through a NaN or an infinity on their way (bit k = component
  ;; k of temporary register i; cc-taint bit i, any lane of condition register i): a lane is
  ;; tainted when an instruction that read a tainted value, or that made a NaN or an infinity
  ;; in it, wrote it. Kept by the fragment-program interpreter for the differential GPU tests,
  ;; which compare such lanes no closer than Vulkan's float environment promises
  (taint (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (64)))
  (cc-taint 0 :type u8)
  (src-taint 0 :type u1))                ; the instruction being run read a tainted value

(defmacro define-shade-bank (name slot)
  (let ((get (intern (format nil "SHADE-~A" name) :core))
        (set (intern (format nil "SHADE-SET-~A" name) :core)))
    `(progn
       (defun ,get (sh i)
         ,(format nil "~(~A~) register I as a vec4" name)
         (declare (type shade sh) (type u32 i))
         (let ((a (,slot sh)) (b (* 4 i)))
           (logior (ash (aref a b) 96) (ash (aref a (+ b 1)) 64) (ash (aref a (+ b 2)) 32) (aref a (+ b 3)))))
       (defun ,set (sh i v)
         ,(format nil "~(~A~) register I := V" name)
         (declare (type shade sh) (type u32 i) (type vec4 v))
         (let ((a (,slot sh)) (b (* 4 i)))
           (setf (aref a b) (lane 32 v 0) (aref a (+ b 1)) (lane 32 v 1)
                 (aref a (+ b 2)) (lane 32 v 2) (aref a (+ b 3)) (lane 32 v 3)))
         nil))))

(define-shade-bank temp sh-temp)
(define-shade-bank in sh-in)
(define-shade-bank out sh-out)
(define-shade-bank const sh-const)
(define-shade-bank cc sh-cc)
(define-shade-bank addr sh-addr)

(defun shade-reset (sh)
  "a fresh invocation: every register 0, outputs (0 0 0 1), control at slot 0"
  (declare (type shade sh))
  (dotimes (i 256) (setf (aref (sh-temp sh) i) 0))
  (dotimes (i 16) (shade-set-out sh i (vec4 0.0 0.0 0.0 1.0)))
  (dotimes (i 8) (setf (aref (sh-cc sh) i) 0 (aref (sh-addr sh) i) 0))
  (setf (sh-pc sh) 0 (sh-next sh) 0 (sh-sp sh) 0 (sh-loops sh) 0 (sh-ifs sh) 0 (sh-killed sh) 0 (sh-done sh) 0
        (sh-steps sh) 0)
  (dotimes (i 64) (setf (aref (sh-taint sh) i) 0))
  (setf (sh-cc-taint sh) 0 (sh-src-taint sh) 0)
  nil)

;;; Hooks: a harness that has textures or neighbouring fragments defines
;;; them again.
(declaim (notinline shade-sample shade-derivative))

(defun shade-sample (sh unit dim coords lod-kind lod dx dy flags)
  "texture UNIT (of dimensionality DIM, a shade-dim code) sampled at COORDS
   (a vec4) with LOD-KIND (shade-lod) and LOD (a float's bits: bias or level) or
   the gradients DX DY (vec4s), FLAGS +shade-sample-...+ -> a vec4. Here: (0 0 0 0)."
  (declare (type shade sh) (type u8 unit dim lod-kind flags) (type vec4 coords dx dy) (type u32 lod)
           (ignorable sh unit dim coords lod-kind lod dx dy flags))
  0)

(defun shade-derivative (sh v axis)
  "the screen-space derivative of V along AXIS (0 x, 1 y) -> a vec4. One
   invocation alone has no neighbours: here 0."
  (declare (type shade sh) (type vec4 v) (type u1 axis) (ignorable sh v axis))
  0)

;; the accessors of the two structs are vocabulary too
(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(sif-stage sif-in-kind sif-in-index sif-in-interp sif-in-used sif-out-kind sif-out-index
            sif-out-used sif-bank-size sif-sampler-used sif-sampler-dim sif-sampler-flags sif-kills
            sif-derivatives
            sh-temp sh-in sh-out sh-const sh-cc sh-addr sh-pc sh-next sh-stack sh-sp sh-loop-count
            sh-loop-index sh-loop-step sh-loop-start sh-loop-end sh-loops sh-if-else sh-if-end sh-ifs sh-base
            sh-branch-bits sh-facing
            sh-killed sh-done sh-steps sh-taint sh-cc-taint sh-src-taint)
          :core))

;;; ---- packing: four or two components in one 32-bit word, component x lowest -----------------
;;; As GLSL.std.450's Pack/Unpack instructions define them [GLSL450]; sRGB [SRGB].

(defun f32-round-even (x)
  "the float X (bits) rounded to the nearest whole number, ties to even, as an integer (|X| < 2^31)"
  (declare (type u32 x))
  (fcvt-to-int :f32 :rne x -2147483648 2147483647))

(defun shade-pack-unorm8 (v)
  "GLSL packUnorm4x8: round(clamp(c, 0, 1) * 255) per component, x in bits 0..7"
  (declare (type vec4 v))
  (let ((r 0))
    (declare (type u32 r))
    (dotimes (k 4 r)
      (setq r (logior r (ash (f32-round-even (fmul :f32 :rne (fsat (vec4-ref v k)) (fconst :f32 255.0)))
                             (* 8 k)))))))

(defun shade-pack-snorm8 (v)
  "GLSL packSnorm4x8: round(clamp(c, -1, 1) * 127) per component, two's complement bytes; a NaN as 0"
  (declare (type vec4 v))
  (let ((r 0))
    (declare (type u32 r))
    (dotimes (k 4 r)
      (let* ((x (vec4-ref v k))
             (c (if (fnan-p :f32 x) 0 (fclamp x (fconst :f32 -1.0) (fconst :f32 1.0)))))
        (setq r (logior r (ash (wrap 8 (f32-round-even (fmul :f32 :rne c (fconst :f32 127.0)))) (* 8 k))))))))

(defun shade-pack-unorm16 (v)
  "GLSL packUnorm2x16 of x and y"
  (declare (type vec4 v))
  (logior (f32-round-even (fmul :f32 :rne (fsat (vec4-ref v 0)) (fconst :f32 65535.0)))
          (ash (f32-round-even (fmul :f32 :rne (fsat (vec4-ref v 1)) (fconst :f32 65535.0))) 16)))

(defun shade-pack-half (v)
  "GLSL packHalf2x16 of x and y"
  (declare (type vec4 v))
  (logior (fcvt :f16 :f32 :rne (vec4-ref v 0)) (ash (fcvt :f16 :f32 :rne (vec4-ref v 1)) 16)))

;; the unsigned integer I over D (a constant), a float
(defmacro shade-unorm (i d) `(fdiv :f32 :rne (int-to-f :f32 :rne ,i) (fconst :f32 ,d)))

(defun shade-unpack-unorm8 (u)
  (declare (type u32 u))
  (vec4-bits (shade-unorm (ldb (byte 8 0) u) 255.0) (shade-unorm (ldb (byte 8 8) u) 255.0)
        (shade-unorm (ldb (byte 8 16) u) 255.0) (shade-unorm (ldb (byte 8 24) u) 255.0)))

(defun shade-unpack-snorm8 (u)
  "max(-1, b / 127) per signed byte"
  (declare (type u32 u))
  (vlanes 32 (k) (let ((q (fdiv :f32 :rne (int-to-f :f32 :rne (sext 8 (ldb (byte 8 (* 8 k)) u))) (fconst :f32 127.0))))
                   (if (= (flt :f32 q (fconst :f32 -1.0)) 1) (fconst :f32 -1.0) q))))

(defun shade-unpack-unorm16 (u)
  "x y x y"
  (declare (type u32 u))
  (let ((x (shade-unorm (ldb (byte 16 0) u) 65535.0)) (y (shade-unorm (ldb (byte 16 16) u) 65535.0)))
    (vec4-bits x y x y)))

(defun shade-unpack-half (u)
  "x y x y"
  (declare (type u32 u))
  (let ((x (fcvt :f32 :f16 :rne (ldb (byte 16 0) u))) (y (fcvt :f32 :f16 :rne (ldb (byte 16 16) u))))
    (vec4-bits x y x y)))

(defun shade-srgb-encode (c)
  "linear to sRGB of one component (bits), clamped to [0, 1] first"
  (declare (type u32 c))
  (let ((c (fsat c)))
    (if (= (fle :f32 c (fconst :f32 0.0031308)) 1)
        (fmul :f32 :rne c (fconst :f32 12.92))
        (fsub :f32 :rne (fmul :f32 :rne (fconst :f32 1.055) (fpow :f32 c (fdiv :f32 :rne (fconst :f32 1.0) (fconst :f32 2.4))))
              (fconst :f32 0.055)))))

(defun shade-srgb-decode (c)
  "sRGB to linear of one component (bits)"
  (declare (type u32 c))
  (if (= (fle :f32 c (fconst :f32 0.04045)) 1)
      (fdiv :f32 :rne c (fconst :f32 12.92))
      (fpow :f32 (fdiv :f32 :rne (fadd :f32 :rne c (fconst :f32 0.055)) (fconst :f32 1.055)) (fconst :f32 2.4))))
