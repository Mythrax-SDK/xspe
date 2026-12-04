;;;; rsqflag.lisp - RSQRT.S's flags in both builds (src/isa/mips/fpu.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; RSQRT.S updates D and I in every build. O and U are an open point
;;;; (src/isa/mips/README.md, "Open points"): the description updates them,
;;;; but an hle build leaves them as they were. Run without a build model
;;;; (mips_rsqflag: the LLE side) and with the hle switch on
;;;; (mips_rsqflag_hle, eehle.lisp first). The results are the same in both.
(in-package :isa.mips)

(defvar *rsq-fails* 0)

(let ((cpu (make-mips)))
  (labels ((f (n) (aref (mips-fpr cpu) n))
           (setf-f (n v) (setf (aref (mips-fpr cpu) n) v))
           (run (name &rest fields)
             (mips-reset cpu #x1000)
             (r5900-execute cpu (apply #'isa-encode 'r5900 name fields)))
           (want (what got expected)
             (format t "~44A ~8,'0X~:[  WRONG, want ~8,'0X~;~]~%" what got (eql got expected) expected)
             (unless (eql got expected) (incf *rsq-fails*)))
           (op (name a b)
             (setf-f 1 a) (setf-f 2 b)
             (run name :fd 3 :fs 1 :ft 2)
             (f 3))
           ;; I D O U and SI SD SO SU
           (flags () (logand (mips-fcr31 cpu) #x3C078)))
    (format t "build: ~A~%" (build-case (:hle "hle") (t "no model (lle)")))
    ;; MAX / sqrt(2^-126) is above the range: MAX
    (setf (mips-fcr31 cpu) 0)
    (want "rsqrt.s MAX / sqrt(2^-126) = MAX" (op 'rsqrt.s #x7FFFFFFF #x00800000) #x7FFFFFFF)
    (want "  flags (O SO; hle none)" (flags) (build-case (:hle 0) (t #x8010)))
    ;; 2^-126 / sqrt(MAX) is below the range: a zero
    (setf (mips-fcr31 cpu) 0)
    (want "rsqrt.s 2^-126 / sqrt(MAX) = 0" (op 'rsqrt.s #x00800000 #x7FFFFFFF) 0)
    (want "  flags (U SU; hle none)" (flags) (build-case (:hle 0) (t #x4008)))
    ;; O left by mul.s: an rsqrt.s in range clears it, an hle build's keeps it
    (setf (mips-fcr31 cpu) 0)
    (want "mul.s MAX * MAX = MAX" (op 'mul.s #x7FFFFFFF #x7FFFFFFF) #x7FFFFFFF)
    (want "  flags O SO" (flags) #x8010)
    (want "rsqrt.s 1 / sqrt(4)" (op 'rsqrt.s #x3F800000 #x40800000) #x3F000000)
    (want "  flags (SO; hle O SO)" (flags) (build-case (:hle #x8010) (t #x10)))
    ;; D and I in both builds
    (setf (mips-fcr31 cpu) 0)
    (want "rsqrt.s 1 / sqrt(0) = MAX" (op 'rsqrt.s #x3F800000 0) #x7FFFFFFF)
    (want "  flags D SD" (flags) #x10020)
    (want "rsqrt.s 1 / sqrt(-4)" (op 'rsqrt.s #x3F800000 #xC0800000) #x3F000000)
    (want "  flags I SI, D cleared, SD kept" (flags) #x20060)))

(format t "~D wrong~%" *rsq-fails*)
(unless (= *rsq-fails* 0) (error "RSQRT.S's flags differ from the description's rule"))
