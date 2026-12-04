;; Textures, vertex formats, render to texture and write-back on the real
;; device (tests/present/gpu.cmake, golden texgpu.out). Each case renders a
;; 16 x 16 A8R8G8B8 surface with a quad and flips it; the pixels of the
;; shown frame are printed as R G B A.
;;
;;   formats   every RSX texture format, 4 x 4 texels, linear, sampled
;;             (nearest) by a translated fragment program at the fragment's
;;             position (TEX at WPOS / 16): texel i has channel R (or the format's first
;;             field) at its maximum when bit 0 of i is set, G bit 1, B
;;             bit 2, A bit 3, else 0. The texels are built from the
;;             formats' own descriptions; what this checks is the derived
;;             plan, the byte order, the upload and the view's mapping
;;   swizzle   A8R8G8B8 Morton-ordered (4 x 4 and 8 x 4): the same texels
;;   remap     A8R8G8B8 with CONTROL1 = A one, R from B, G, B from R
;;   rtt       a surface cleared on the GPU, then sampled at its address
;;   writeback the shown surface's first pixel in guest memory after the flip
;;   vertex    the colour (array 3, through the vertex program) in F, SF, S1,
;;             UB and CMP formats

(in-package :rsxvk)

(defconstant +local+ #xC0000000)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; texbc.lisp sets it before this file: the DXT formats only, each with random interpolated blocks
  (defvar *texgpu-bc* nil)
  (defparameter *texgpu-formats*
    (if *texgpu-bc*
        (loop for c in '(#x86 #x87 #x88) append (make-list 8 :initial-element c))
        '(#x81 #x82 #x83 #x84 #x85 #x86 #x87 #x88 #x8B #x8F #x90 #x91 #x92 #x93 #x94 #x95 #x97 #x98 #x99
          #x9A #x9B #x9C #x9D #x9E #x9F)))

  (defun texgpu-role (name)
    "the bit of the texel index that sets field NAME"
    (let ((n (symbol-name name)))
      (cond ((member n '("R" "X" "D" "H") :test #'string=) 0)
            ((member n '("G" "Y" "S" "L") :test #'string=) 1)
            ((string= n "B") 2)
            (t 3))))

  (defun texgpu-max (bits kind)
    "a field's largest value that is still 1.0 or below (all ones for integers)"
    (let ((k (symbol-name kind)))
      (cond ((string= k "SNORM") (1- (ash 1 (1- bits))))
            ((and (string= k "SFLOAT") (= bits 16)) #x3C00)
            ((and (string= k "SFLOAT") (= bits 32)) #x3F800000)
            ((string= k "UFLOAT") #x7F0000)
            (t (1- (ash 1 bits))))))

  (defun texgpu-texel-bytes (f i)
    "texel I of format F as guest bytes (big-endian words)"
    (let ((out nil))
      (dolist (w (tf-words f) out)
        (let ((v 0) (hi (first w)))
          (dolist (fl (rest w))
            (setq hi (- hi (second fl)))
            (when (logbitp (texgpu-role (first fl)) i)
              (setq v (logior v (ash (texgpu-max (second fl) (third fl)) hi)))))
          (setq out (append out (loop for b from (- (/ (first w) 8) 1) downto 0
                                      collect (ldb (byte 8 (* 8 b)) v))))))))

  (defun texgpu-le (n bytes) (loop for b below bytes collect (ldb (byte 8 (* 8 b)) n)))

  (defun texgpu-bc-colour ()
    "a BC1 colour block: texel i white when bit 0 of i is set, else black"
    (append (texgpu-le #xFFFF 2) (texgpu-le 0 2)
            (texgpu-le (loop for i below 16 sum (ash (if (logbitp 0 i) 0 1) (* 2 i))) 4)))

  (defun texgpu-bc-random (code n)
    "block N of DXT format CODE for texbc.lisp: random bytes (xorshift), colour 0 > colour 1 for an even N, else
     not (BC1's three-colour mode)"
    (let* ((s (+ (* 7919 code) (* 104729 (1+ n)))) (bytes (if (= code #x86) 8 16))
           (b (loop repeat bytes collect (progn (setq s (logand (logxor s (ash s 13)) #xFFFFFFFF))
                                                (setq s (logxor s (ash s -17)))
                                                (setq s (logand (logxor s (ash s 5)) #xFFFFFFFF))
                                                (logand s 255))))
           (c (- bytes 8))                                       ; where the colour block starts
           (c0 (logior (nth c b) (ash (nth (+ c 1) b) 8))) (c1 (logior (nth (+ c 2) b) (ash (nth (+ c 3) b) 8))))
      (if (eq (evenp n) (> c0 c1))
          b
          (append (subseq b 0 c) (subseq b (+ c 2) (+ c 4)) (subseq b c (+ c 2)) (subseq b (+ c 4))))))

  (defun texgpu-data (code &optional (n 0))
    "the 16 texels of RSX texture format CODE as guest bytes (case N of it)"
    (if (and *texgpu-bc* (member code '(#x86 #x87 #x88)))
        (texgpu-bc-random code n)
    (case code
      (#x86 (texgpu-bc-colour))
      (#x87 (append (texgpu-le (loop for i below 16 sum (ash (if (logbitp 3 i) 15 0) (* 4 i))) 8)
                    (texgpu-bc-colour)))
      (#x88 (append (list 255 0)
                    (texgpu-le (loop for i below 16 sum (ash (if (logbitp 3 i) 0 1) (* 3 i))) 6)
                    (texgpu-bc-colour)))
      (t (let ((f (texfmt-find (+ #x10000 code))))
           (loop for i below 16 append (texgpu-texel-bytes f i)))))))

  (defun texgpu-all ()
    "every format's texels, 256 bytes apart"
    (loop for code in *texgpu-formats* for n from 0
          append (let ((d (texgpu-data code n))) (append d (make-list (- 256 (length d)) :initial-element 0))))))

;; (define-bytes name form): a typed u8 array computed at compile time
(defmacro define-bytes (name form)
  (let ((bytes (eval form)))
    `(progn
       (declaim (type (simple-array (unsigned-byte 8) (,(length bytes))) ,name))
       (defparameter ,name (make-array ,(length bytes) :element-type '(unsigned-byte 8)
                                                       :initial-contents ',bytes)))))

(define-bytes *texgpu-texels* (texgpu-all))
(define-bytes *texgpu-codes* *texgpu-formats*)

(defmacro m (name &rest index-and-value)
  "write a method of the test's RSX: (m NAME value) or (m NAME i value)"
  (let ((mi (rsx-find-method name)))
    (if (cdr index-and-value)
        `(rsx-method *rsx* (+ ,(rmi-base mi) (* ,(rmi-stride mi) ,(first index-and-value))) ,(second index-and-value))
        `(rsx-method *rsx* ,(rmi-base mi) ,(first index-and-value)))))

(declaim (type rsx *rsx*))
(defvar *rsx* (make-rsx))

;;; ---- the programs --------------------------------------------------------------------------------
;;; The vertex program passes the position (array 0) and the colour (array 3);
;;; the sampling fragment program reads texture unit 0 at WPOS / 16, the
;;; plain one writes the colour. Both are translated (src/isel/rsxspvt.lisp).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun texgpu-vp-words ()
    (loop for i in (list (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 0 :isrc 0
                                               :src0 (isa.rsx::vp-src-bits :input 0))
                         (isa.rsx::vp-assemble :vec 'isa.rsx::vmov :vres t :dst 1 :isrc 3
                                               :src0 (isa.rsx::vp-src-bits :input 0) :end t))
          append (loop for k below 4 collect (ldb (byte 32 (* 32 (- 3 k))) i))))
  (defun texgpu-fp-words ()
    "the sampling program at local #x60000 (3 slots), the plain one at #x60100"
    (append (isa.rsx::fp-memory-words
             (list (isa.rsx::fp-assemble 'isa.rsx::mul :dst 1 :attr 0 :src0 (isa.rsx::fp-src-bits :input 0)
                                         :src1 (isa.rsx::fp-src-bits :const 0))
                   (isa.rsx::fp-constant 0.0625 0.0625 0.0 0.0)
                   (isa.rsx::fp-assemble 'isa.rsx::tex :dst 0 :tex 0 :src0 (isa.rsx::fp-src-bits :temp 1) :end t)))
            (make-list 52 :initial-element 0)
            (isa.rsx::fp-memory-words
             (list (isa.rsx::fp-assemble 'isa.rsx::mov :dst 0 :attr 1 :src0 (isa.rsx::fp-src-bits :input 0)
                                         :end t))))))

(defmacro texgpu-words (form)
  (let ((w (eval form)))
    `(make-array ,(length w) :element-type '(unsigned-byte 32) :initial-contents ',w)))

(declaim (type (simple-array (unsigned-byte 32) (8)) *texgpu-vp*)
         (type (simple-array (unsigned-byte 32) (68)) *texgpu-fp*))
(defvar *texgpu-vp* (texgpu-words (texgpu-vp-words)))
(defvar *texgpu-fp* (texgpu-words (texgpu-fp-words)))

(defun texgpu-programs ()
  "the vertex program uploaded, the fragment programs in local memory"
  (m NV4097_SET_TRANSFORM_PROGRAM_LOAD 0)
  (dotimes (i 8) (m NV4097_SET_TRANSFORM_PROGRAM i (aref *texgpu-vp* i)))
  (m NV4097_SET_TRANSFORM_PROGRAM_START 0)
  (m NV4097_SET_VERTEX_ATTRIB_OUTPUT_MASK 3)
  (m NV4097_SET_SHADER_CONTROL #x40)
  (dotimes (i 68) (mem-write 32 (+ +local+ #x60000 (* 4 i)) (aref *texgpu-fp* i)))
  nil)

(defun texgpu-sampling (on)
  "the fragment program: 1 sampling, 0 plain"
  (declare (type u1 on))
  (m NV4097_SET_SHADER_PROGRAM (if (= on 1) #x60001 #x60101)))

;;; ---- frames ----------------------------------------------------------------------------------------

(defun texgpu-surface (offset)
  "the colour surface: A8R8G8B8 at local OFFSET, 16 x 16, pitch 64; no depth"
  (declare (type u32 offset))
  (m NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000)
  (m NV4097_SET_SURFACE_PITCH_A 64)
  (m NV4097_SET_SURFACE_COLOR_AOFFSET offset)
  (m NV4097_SET_SURFACE_FORMAT #x108)
  (m NV4097_SET_SURFACE_COLOR_TARGET 1)
  (m NV4097_SET_SURFACE_CLIP_HORIZONTAL (ash 16 16))
  (m NV4097_SET_SURFACE_CLIP_VERTICAL (ash 16 16)))

(defun texgpu-setup ()
  (texgpu-surface 0)
  (m NV4097_SET_VIEWPORT_HORIZONTAL (ash 16 16))
  (m NV4097_SET_VIEWPORT_VERTICAL (ash 16 16))
  (m NV4097_SET_VIEWPORT_OFFSET 0 (f32-bits 8.0)) (m NV4097_SET_VIEWPORT_OFFSET 1 (f32-bits 8.0))
  (m NV4097_SET_VIEWPORT_OFFSET 2 (f32-bits 0.5))
  (m NV4097_SET_VIEWPORT_SCALE 0 (f32-bits 8.0)) (m NV4097_SET_VIEWPORT_SCALE 1 (f32-bits 8.0))
  (m NV4097_SET_VIEWPORT_SCALE 2 (f32-bits 0.5))
  (m NV4097_SET_SCISSOR_HORIZONTAL (ash 16 16))
  (m NV4097_SET_SCISSOR_VERTICAL (ash 16 16))
  (m NV4097_SET_COLOR_CLEAR_VALUE #xFF204080)
  (m NV4097_SET_CLEAR_RECT_HORIZONTAL (ash 16 16))
  (m NV4097_SET_CLEAR_RECT_VERTICAL (ash 16 16))
  ;; array 0: a quad over the surface, float4 at local #x80000
  (dotimes (v 4)
    (mem-write 32 (+ +local+ #x80000 (* 16 v)) (f32-bits (if (or (= v 1) (= v 2)) 1.0 -1.0)))
    (mem-write 32 (+ +local+ #x80004 (* 16 v)) (f32-bits (if (>= v 2) 1.0 -1.0)))
    (mem-write 32 (+ +local+ #x80008 (* 16 v)) (f32-bits 0.5))
    (mem-write 32 (+ +local+ #x8000C (* 16 v)) (f32-bits 1.0)))
  (m NV4097_SET_VERTEX_DATA_ARRAY_OFFSET 0 #x80000)
  (m NV4097_SET_VERTEX_DATA_ARRAY_FORMAT 0 #x1042)
  nil)

(defun texgpu-draw ()
  "clear, the quad, a flip"
  (m NV4097_CLEAR_SURFACE #xF0)
  (m NV4097_SET_BEGIN_END 8)
  (m NV4097_DRAW_ARRAYS (ash 3 24))
  (m NV4097_SET_BEGIN_END 0)
  (m GCM_FLIP_COMMAND 0)
  nil)

(defun texgpu-texture (code offset width height swizzled remap)
  "texture unit 0: format CODE at local OFFSET, WIDTH x HEIGHT, linear or SWIZZLED, CONTROL1 REMAP"
  (declare (type u32 code offset width height remap) (type u1 swizzled))
  (m NV4097_SET_TEXTURE_OFFSET 0 offset)
  (m NV4097_SET_TEXTURE_FORMAT 0 (logior 1 8 (ash 2 4) (ash (logior code (if (= swizzled 1) 0 #x20)) 8) (ash 1 16)))
  (m NV4097_SET_TEXTURE_ADDRESS 0 #x00030303)
  (m NV4097_SET_TEXTURE_CONTROL0 0 #x80000000)
  (m NV4097_SET_TEXTURE_CONTROL1 0 remap)
  (m NV4097_SET_TEXTURE_FILTER 0 (logior (ash 1 16) (ash 1 24)))
  (m NV4097_SET_TEXTURE_IMAGE_RECT 0 (logior (ash width 16) height))
  (m NV4097_SET_TEXTURE_CONTROL3 0 (* width (rsx-format-bytes (+ #x10000 code))))
  nil)

(defun texgpu-pixels (n step)
  "the pixels at the centres of an N-wide grid of 4 x 4 (STEP 4) or 2 x 4 (STEP 2) cells"
  (declare (type u32 n step))
  (dotimes (i n)
    (host-write-string " ")
    (host-write-hex (host-vkp-pixel (+ (* step (mod i (floor 16 step))) (floor step 2))
                                    (+ (* 4 (floor i (floor 16 step))) 2))
                    8))
  (host-newline))

(defun texgpu-name (code)
  (declare (type u32 code))
  (host-write-string "format ")
  (host-write-hex code 2)
  (host-write-string ":"))

(define-entry main "main" ()
  (let ((r *rsx*))
    (setf (rsx-io-base r) #x10000000 (rsx-io-size r) #x1000000 (rsx-label-base r) #x0FF00000
          (aref (rsx-display-width r) 0) 16 (aref (rsx-display-height r) 0) 16
          (aref (rsx-display-pitch r) 0) 64 (rsx-display-count r) 1)
    (dotimes (i (length *texgpu-texels*))
      (mem-write 8 (+ +local+ #x100000 i) (aref *texgpu-texels* i)))
    (when (/= (present-open 16 16 2) 0)
      (host-write-string "SKIP: no Vulkan device")
      (host-newline)
      (return-from main nil))
    (let* ((p *present*))
      (texgpu-setup)
      (texgpu-programs)
      ;; every texture format
      (texgpu-sampling 1)
      (dotimes (k (length *texgpu-codes*))
        (let ((code (aref *texgpu-codes* k)))
          (texgpu-texture code (+ #x100000 (* 256 k)) 4 4 0 #xAAE4)
          (texgpu-draw)
          (texgpu-name code)
          (texgpu-pixels 16 4)))
      ;; Morton order: A8R8G8B8 4 x 4, then 8 x 4 (texel i mod 16 at Z position i)
      (dotimes (i 16)
        (dotimes (b 4)
          (mem-write 8 (+ +local+ #x200000 (* 4 (texfmt-morton-2d (mod i 4) (floor i 4) 2 2)) b)
                     (mem-read 8 (+ +local+ #x100000 (* 256 4) (* 4 i) b)))))
      (texgpu-texture #x85 #x200000 4 4 1 #xAAE4)
      (texgpu-draw)
      (host-write-string "swizzled 4x4:")
      (texgpu-pixels 16 4)
      (dotimes (i 32)
        (dotimes (b 4)
          (mem-write 8 (+ +local+ #x201000 (* 4 (texfmt-morton-2d (mod i 8) (floor i 8) 3 2)) b)
                     (mem-read 8 (+ +local+ #x100000 (* 256 4) (* 4 (mod i 16)) b)))))
      (texgpu-texture #x85 #x201000 8 4 1 #xAAE4)
      (texgpu-draw)
      (host-write-string "swizzled 8x4:")
      (texgpu-pixels 32 2)
      ;; remap: A one, R from B, G from G, B from R
      (texgpu-texture #x85 (+ #x100000 (* 256 4)) 4 4 0 #xA96C)
      (texgpu-draw)
      (host-write-string "remap:")
      (texgpu-pixels 16 4)
      ;; render to texture: clear a surface at #x40000, then sample it from the first
      (texgpu-surface #x40000)
      (m NV4097_SET_COLOR_CLEAR_VALUE #x80FF8040)
      (m NV4097_CLEAR_SURFACE #xF0)
      (m NV4097_SET_COLOR_CLEAR_VALUE #xFF204080)
      (texgpu-surface 0)
      (m NV4097_SET_TEXTURE_OFFSET 0 #x40000)
      (m NV4097_SET_TEXTURE_FORMAT 0 (logior 1 8 (ash 2 4) (ash #xA5 8) (ash 1 16)))
      (m NV4097_SET_TEXTURE_IMAGE_RECT 0 (logior (ash 16 16) 16))
      (m NV4097_SET_TEXTURE_CONTROL3 0 64)
      (m NV4097_SET_TEXTURE_CONTROL1 0 #xAAE4)
      (texgpu-draw)
      (host-write-string "rtt:")
      (texgpu-pixels 2 4)
      (host-write-string "render to texture lookups ")
      (host-write-udec (tc-rtt *texcache*))
      (host-newline)
      ;; write-back: the shown surface's first pixel in guest memory, A R G B
      (host-write-string "writeback ")
      (host-write-hex (mem-read 32 +local+) 8)
      (host-newline)
      ;; vertex formats: array 3 (the placeholder colour) in F, SF, S1, UB, CMP, stride 0
      (texgpu-sampling 0)
      (m NV4097_SET_TEXTURE_CONTROL0 0 0)
      (mem-write 32 (+ +local+ #x90000) (f32-bits 1.0)) (mem-write 32 (+ +local+ #x90004) 0)
      (mem-write 32 (+ +local+ #x90008) (f32-bits 1.0)) (mem-write 32 (+ +local+ #x9000C) (f32-bits 1.0))
      (mem-write 32 (+ +local+ #x90100) #x3C000000) (mem-write 32 (+ +local+ #x90104) #x3C003C00)
      (mem-write 32 (+ +local+ #x90200) #x7FFF0000) (mem-write 32 (+ +local+ #x90204) #x7FFF7FFF)
      (mem-write 32 (+ +local+ #x90300) #xFF00FFFF)
      (mem-write 32 (+ +local+ #x90400) (logior (ash #x1FF 22) (ash 0 11) #x3FF))       ; CMP: x 1, y 0, z 1
      (m NV4097_SET_VERTEX_DATA_ARRAY_OFFSET 3 #x90000) (m NV4097_SET_VERTEX_DATA_ARRAY_FORMAT 3 #x0042)
      (texgpu-draw)
      (host-write-string "vertex F:") (texgpu-pixels 1 4)
      (m NV4097_SET_VERTEX_DATA_ARRAY_OFFSET 3 #x90100) (m NV4097_SET_VERTEX_DATA_ARRAY_FORMAT 3 #x0043)
      (texgpu-draw)
      (host-write-string "vertex SF:") (texgpu-pixels 1 4)
      (m NV4097_SET_VERTEX_DATA_ARRAY_OFFSET 3 #x90200) (m NV4097_SET_VERTEX_DATA_ARRAY_FORMAT 3 #x0041)
      (texgpu-draw)
      (host-write-string "vertex S1:") (texgpu-pixels 1 4)
      (m NV4097_SET_VERTEX_DATA_ARRAY_OFFSET 3 #x90300) (m NV4097_SET_VERTEX_DATA_ARRAY_FORMAT 3 #x0044)
      (texgpu-draw)
      (host-write-string "vertex UB:") (texgpu-pixels 1 4)
      (m NV4097_SET_VERTEX_DATA_ARRAY_OFFSET 3 #x90400) (m NV4097_SET_VERTEX_DATA_ARRAY_FORMAT 3 #x0016)
      (texgpu-draw)
      (host-write-string "vertex CMP:") (texgpu-pixels 1 4)
      (host-write-string "frames ") (host-write-udec (pr-frames p))
      (host-write-string " draws ") (host-write-udec (pr-draws p))
      (host-write-string " skipped ") (host-write-udec (pr-skipped p))
      (host-write-string " uploads ") (host-write-udec (tc-uploads *texcache*))
      (host-newline)
      (host-vkp-dump "texgpu.ppm")
      (present-close))))
