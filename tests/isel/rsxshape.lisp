;; Shapes of several fragment-program instructions as one expression
;; (src/isel/rsxspvshape.lisp), covered by the SPIR-V float tiles: FLR then
;; ADD of the negated floor is FRC, one GLSL.std.450 Fract where it took two
;; operations; the composed expressions agree with the interpreter on random
;; registers

(in-package :isel)

(setq *print-pretty* nil)

(defun shape-program (address slots)
  (loop for w in (isa.rsx::fp-memory-words slots) for a from address by 4 do (mem-write 32 a w)))

(defun shape-of (address slots)
  (shape-program address slots)
  (fp-shape address))

(defun shape-line (label shape reg lane)
  (let ((e (third (find-if (lambda (x) (and (= (first x) reg) (= (second x) lane))) shape))))
    (multiple-value-bind (cost plan) (fp-shape-cover e)
      (format t "~A: R~D.~C = ~S~%  cover cost ~A ops ~S~%" label reg (char "xyzw" lane) e cost (plan-ops plan))
      (plan-ops plan))))

(defparameter *flr-add*
  (list (isa.rsx::fp-assemble 'isa.rsx::flr :dst 1 :src0 (isa.rsx::fp-src-bits :temp 0))
        (isa.rsx::fp-assemble 'isa.rsx::add :dst 2 :src0 (isa.rsx::fp-src-bits :temp 0)
                              :src1 (isa.rsx::fp-src-bits :temp 1 :neg t) :end t)))
(defparameter *frc*
  (list (isa.rsx::fp-assemble 'isa.rsx::frc :dst 2 :src0 (isa.rsx::fp-src-bits :temp 0) :end t)))

(let ((a (shape-line "flr, add" (shape-of #x30000 *flr-add*) 2 0))
      (b (shape-line "frc" (shape-of #x31000 *frc*) 2 0)))
  (format t "the same host operations: ~A~%" (if (equal a b) "yes" "no")))

;; the composition against the interpreter: R0 random, every written lane
(defvar *seed* 20261203)
(defun rnd-f32 ()
  (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
  (f32-bits (/ (float (- (ldb (byte 16 40) *seed*) 32768) 1.0) 997.0)))

(let ((shape (shape-of #x30000 *flr-add*)) (bad 0))
  (dotimes (k 64)
    (let ((r0 (list (rnd-f32) (rnd-f32) (rnd-f32) (rnd-f32))) (sh (make-shade)))
      (shade-reset sh)
      (shade-set-temp sh 0 (vec4-bits (first r0) (second r0) (third r0) (fourth r0)))
      (isa.rsx:fp-run sh #x30000 100)
      (dolist (w shape)
        (let ((want (vec4-ref (shade-temp sh (first w)) (second w)))
              (got (eval `(let ,(loop for l below 4 collect (list (intern (format nil "R0.~C" (char "XYZW" l)) :isel) (nth l r0)))
                            (declare (ignorable ,@(loop for l below 4 collect (intern (format nil "R0.~C" (char "XYZW" l)) :isel))))
                            ,(third w)))))
          (unless (= want got) (incf bad))))))
  (format t "64 random R0: ~D lanes differ from the interpreter~%" bad))

;; what the check refuses: a pattern that is not its replacement (x - floor(x) for x + floor(x))
(let ((bad (shape-check 'wrong '(x) '(fadd :f32 :rne x (fround-int :f32 :rdn x)) '(fsub :f32 :rne x (fround-int :f32 :rdn x)))))
  (format t "x + floor(x) as x - floor(x): ~:[proved~;refused, at ~:*~{~(~A~) ~8,'0X~^, ~}~]~%"
          (and bad (loop for (v x) in (second bad) append (list v x)))))
;; and the first shape's own check: for any a and b, not only b = floor(a)
(format t "a + -b = a - b for any a, b (every pair of special values): ~:[holds~;fails~]~%"
        (shape-check 'general '(a b) '(fadd :f32 :rne a (logxor b 2147483648)) '(fsub :f32 :rne a b)))
