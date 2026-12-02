;;;; rsxspvshape.lisp - several RSX fragment-program instructions as one expression, for the cover.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Super-matching (choice 12): a shape of several guest instructions may
;;;; match one host form. The cover already matches a tile's body of any
;;;; depth against an expression; what a shape needs is that expression.
;;;; FP-SHAPE runs a straight-line fragment program symbolically: each
;;;; instruction's lane map (rsxspv.lisp's RSXSPV-LANE-MAP) with its sources
;;;; (temporaries, inputs, constants; swizzled, absolute, negated) replaced
;;;; by the expressions the registers hold, lane by lane; a write keeps the
;;;; masked lanes. The registers' first values are the leaves R<n>.<c> and
;;;; IN<n>.<c>; a constant is its bits. What FP-SHAPE does not run (flow,
;;;; condition codes, precisions, half registers, scaling, saturation,
;;;; texture samples, indexed or perspective inputs, the colour inputs'
;;;; clamp) it refuses, naming the instruction and the reason.
;;;;
;;;;   (fp-shape address)        -> ((reg lane expression) ...) of every
;;;;                                lane the program writes, its last value
;;;;   (fp-shape-cover expr)     -> the cover of one such lane: cost and plan
;;;;                                (the SPIR-V float tiles, as RSXSPV-PLANS,
;;;;                                and the shapes below)
;;;;
;;;; A shape (DEFSHAPE name vars pattern replacement) says that an expression
;;;; of several instructions' making equals one the host covers better.
;;;; It is no identity of the vocabulary (a rewrite would apply everywhere):
;;;; it holds for its pattern, and SHAPE-CHECK proves that on the meanings,
;;;; both sides evaluated on random lanes and on every special value (both
;;;; zeros, infinities, NaNs, the smallest and largest numbers). The cover
;;;; tries a matched shape's replacement as an alternative.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(fp-shape fp-shape-cover fp-shape-leaves)))

;; build-time only, as rsxspv.lisp's matcher: nothing here is lowered into the kit
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun fp-shape-insn (word)
    "the RSX fragment-program instruction (an insn-info) WORD is"
    (or (find-if (lambda (i) (= (logand word (insn-mask i)) (insn-match i))) (isa-insn-list 'isa.rsx::rsx-fp))
        (error "fp-shape: #x~32,'0X is no fragment-program instruction" word)))

  (defun fp-shape-refuse (word what)
    (error "fp-shape: ~(~A~) ~A: not a shape FP-SHAPE runs" (insn-name (fp-shape-insn word)) what))

  (defun fp-shape-leaf (kind n lane)
    (intern (format nil "~A~D.~A" kind n (char "XYZW" lane)) :isel))

  (defun fp-shape-source (word k regs constant)
    "the four lane expressions of source K of WORD; REGS: (reg . lane) -> expression"
    (let* ((at (case k (0 64) (1 32) (otherwise 0)))
           (operand (ldb (byte 18 at) word))
           (type (ldb (byte 2 0) operand)) (index (ldb (byte 6 2) operand))
           (prec (ldb (byte 3 (case k (0 51) (1 54) (otherwise 57))) word))
           (abs (ldb (byte 1 (case k (0 93) (1 50) (otherwise 18))) word))
           (neg (ldb (byte 1 17) operand)))
      (unless (= prec 0) (fp-shape-refuse word (format nil "source ~D has a precision modifier" k)))
      (when (= (ldb (byte 1 8) operand) 1) (fp-shape-refuse word (format nil "source ~D is a half register" k)))
      (let ((raw (case type
                   (0 (loop for l below 4 collect (or (gethash (cons index l) regs) (fp-shape-leaf "R" index l))))
                   (1 (when (= (ldb (byte 1 30) word) 1) (fp-shape-refuse word "an indexed input"))
                      (let ((i (ldb (byte 4 109) word)))
                        (when (or (= i 1) (= i 2)) (fp-shape-refuse word "a colour input (clamped)"))
                        (when (and (>= i 4) (<= i 13) (= (ldb (byte 1 31) word) 1))
                          (fp-shape-refuse word "a perspective input"))
                        (loop for l below 4 collect (fp-shape-leaf "IN" i l))))
                   (2 (loop for l below 4 collect (ldb (byte 32 (* 32 (- 3 l))) constant)))
                   (otherwise (fp-shape-refuse word (format nil "source ~D has register type 3" k))))))
        (loop for l below 4
              collect (let ((x (nth (ldb (byte 2 (+ 9 (* 2 l))) operand) raw)))
                        (when (= abs 1) (setq x `(fabs :f32 ,x)))
                        (when (= neg 1) (setq x `(fneg :f32 ,x)))
                        x)))))

  (defun fp-shape (address &optional (limit 256))
    "the program at guest ADDRESS run symbolically: ((reg lane expression) ...) of each lane it
     writes (its last value), registers in order"
    (let ((regs (make-hash-table :test 'equal)) (written nil) (slot 0))
      (loop
        (when (>= slot limit) (error "fp-shape: no end within ~D slots" limit))
        (let* ((word (isa.rsx:fp-fetch address slot)) (insn (fp-shape-insn word))
               (constant (if (= (isa.rsx:fp-has-constant word) 1) (isa.rsx:fp-fetch address (+ slot 1)) 0)))
          (unless (= (ldb (byte 3 82) word) 7) (fp-shape-refuse word "a condition"))
          (dolist (f '((126 "saturation") (104 "setcc") (103 "a half destination") (125 "no destination")))
            (when (= (ldb (byte 1 (first f)) word) 1) (fp-shape-refuse word (second f))))
          (unless (= (ldb (byte 3 60) word) 0) (fp-shape-refuse word "scaling"))
          (unless (= (ldb (byte 2 118) word) 0) (fp-shape-refuse word "a precision"))
          (unless (string= (symbol-name (insn-name insn)) "NOP")
            (multiple-value-bind (params body sources) (rsxspv-lane-map insn)
              (unless params (fp-shape-refuse word "not a lane map (written by hand)"))
              (let ((lanes (mapcar (lambda (s)
                                     (let ((v (fp-shape-source word (second s) regs constant)))
                                       (if (string= (symbol-name (car s)) "FP-SRCX") (list (first v) (first v) (first v) (first v)) v)))
                                   sources))
                    (dreg (ldb (byte 6 97) word)))
                (dotimes (l 4)
                  (when (logbitp (+ 105 l) word)
                    (setf (gethash (cons dreg l) regs)
                          (canon (sublis (mapcar (lambda (p v) (cons p (nth l v))) params lanes) body)))
                    (pushnew (cons dreg l) written :test #'equal))))))
          (setq slot (+ slot 1 (isa.rsx:fp-has-constant word)))
          (when (= (ldb (byte 1 96) word) 1) (return))))
      (mapcar (lambda (k) (list (car k) (cdr k) (gethash k regs)))
              (sort written (lambda (a b) (or (< (car a) (car b)) (and (= (car a) (car b)) (< (cdr a) (cdr b)))))))))

  (defun fp-shape-leaves (expr)
    "the register leaves (R<n>.<c>, IN<n>.<c>) EXPR reads"
    (let ((out nil))
      (labels ((walk (x)
                 (cond ((and (symbolp x) x (let ((n (symbol-name x))) (and (> (length n) 3) (find #\. n)
                                                                           (or (string= "R" n :end2 1) (string= "IN" n :end2 2)))))
                        (pushnew x out))
                       ((consp x) (mapc #'walk x)))))
        (walk expr))
      (nreverse out)))

  (defvar *shapes* nil "((name vars pattern replacement) ...): DEFSHAPE's, in order")

  (defun shape-alternatives (expr kind)
    "the replacements of the shapes EXPR matches (the cover's *ALTERNATIVES*)"
    (declare (ignore kind))
    (loop for (name vars pattern replacement) in *shapes*
          for b = (unify pattern expr vars nil)
          unless (eq b :fail) collect (sublis b replacement)))

  (defparameter *shape-specials*
    '(0 #x80000000 #x7F800000 #xFF800000 #x7FC00000 #xFFC00000 #x7F800001 #x00000001 #x80000001
      #x00800000 #x7F7FFFFF #xFF7FFFFF #x3F800000 #xBF800000 #x3F000000 #xBF000000)
    "f32 lanes every shape is checked on: zeros, infinities, NaNs (quiet, signalling), the
     smallest subnormal and normal, the largest, 1, -1, 1/2, -1/2")

  (defun shape-check (name vars pattern replacement &optional (samples 4096))
    "the lanes on which PATTERN and REPLACEMENT differ, VARS taking every special value (and
     random ones): nil when they agree; else the first such binding"
    (let ((seed 20261203))
      (flet ((rnd () (setq seed (ldb (byte 64 0) (+ (* seed 6364136223846793005) 1442695040888963407)))
               (ldb (byte 32 16) seed))
             (run (form binding) (eval `(let ,binding (declare (ignorable ,@vars)) ,form))))
        ;; every combination of the special values (up to two variables), then random lanes
        (let ((cases (append (if (<= (length vars) 2)
                                 (let ((combos (list nil)))
                                   (dolist (v vars combos)
                                     (declare (ignore v))
                                     (setq combos (loop for c in combos append (loop for x in *shape-specials* collect (cons x c))))))
                                 (mapcar (lambda (x) (mapcar (lambda (v) (declare (ignore v)) x) vars)) *shape-specials*))
                             (loop repeat samples collect (mapcar (lambda (v) (declare (ignore v)) (rnd)) vars)))))
          (dolist (c cases nil)
            (let ((binding (mapcar #'list vars c)))
              (unless (= (run pattern binding) (run replacement binding))
                (return (list name binding)))))))))

  (defmacro defshape (name vars pattern replacement)
    "PATTERN (over the lane variables VARS) equals REPLACEMENT where a program makes it: proved by
     SHAPE-CHECK when it is defined, refused otherwise"
    (let ((bad (shape-check name vars pattern replacement)))
      (when bad
        (error "shape ~A: its pattern and replacement differ at ~S" name (second bad)))
      `(eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *shapes* (append (remove ',name *shapes* :key #'first)
                                (list (list ',name ',vars ',pattern ',replacement))))
         ',name)))

  (defun fp-shape-cover (expr)
    "the cheapest cover of the lane EXPR by the SPIR-V float tiles and the shapes: cost and plan"
    (with-isel-host ((spv-float-host *rsxspv-fenv*))
      (let ((*alternatives* #'shape-alternatives) (*uwidth-leaf* nil))
        (cover (explicit-conditions expr) :f32 (fp-shape-leaves expr) (make-hash-table :test 'equal))))))

;; FLR then ADD of the negated floor: FRC's x - floor(x), which SPIR-V
;; covers with one operation fewer. The first shape, to show the mechanism;
;; it happens to hold for any b as well (a NaN gives the default NaN on both
;; sides: core's IEEE-ADD), so it could be a rewrite of the vocabulary.
(defshape floor-subtract (x)
  (fadd :f32 :rne x (logxor (fround-int :f32 :rdn x) 2147483648))
  (fsub :f32 :rne x (fround-int :f32 :rdn x)))

