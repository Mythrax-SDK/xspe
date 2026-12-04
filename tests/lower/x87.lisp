;; Results that one IEEE rounding gives and two roundings do not (ctilrt.h, "the x87"): lowered to C and run
;; here (lower_x87) and as a 32-bit i486 program, whose floats are the x87's (lower_x87_i486), against the
;; same golden file. Each value is derived by hand below and was checked with exact rational arithmetic:
;;
;;  1. fmul :f64 of (1 + 2^-30) 2^-600 and 1.5 (1 - 2^-30) 2^-474: the product is 1.5 (1 - 2^-60) 2^-1074,
;;     under the tie 1.5 2^-1074, so 2^-1074 (bits 1). At 53 bits first it is 1.5 2^-1074, a tie that goes
;;     to the even 2^-1073 (bits 2).
;;  2. fdiv :f64 of (1.5 + 2^-52) 2^-600 by (1 + 2^-52) 2^474: the quotient is 2^-1074 (1.5 - 2^-53 / (1 +
;;     2^-52)), under the tie: bits 1; at 53 bits first 1.5 2^-1074, then 2 (the same tie).
;;  3. fadd :f64 of 1 and 2^-53 (1 + 2^-52): 1 + 2^-53 + 2^-105 is over the tie 1 + 2^-53, so 1 + 2^-52
;;     (bits 3FF0000000000001); at 64 bits first (the x87's precision control at its reset value) 1 + 2^-53,
;;     a tie that goes to 1.
;;  4. int-to-f :f32 of 2^63 + 2^39 + 1: the float's last place there is 2^40, the value is over the tie
;;     2^63 + 2^39, so 2^63 + 2^40 (bits 5F000001); converted signed plus 2^64 at 53 bits it is 2^63 + 2^39,
;;     a tie that goes to 2^63 (bits 5F000000).
;;  5. int-to-f :f64 of 2^63 + 2^10 + 1: over the tie 2^63 + 2^10, so 2^63 + 2^11 (bits 43E0000000000001).
;;  6. (+ 1.0 2^-24 2^-24) of single floats: 1 + 2^-24 is a tie that goes to 1, and so is the second sum:
;;     1.0 (bits 3F800000). Held at 53 bits between the two sums it is 1 + 2^-23 (bits 3F800001).
;;  7. (* a b) of the double floats of 1.: 2^-1074 (bits 1), as fmul :f64 gives.
;;  8. (/ a b) of the double floats of 2.: bits 1.
(in-package :core)

(defvar *x87-in* (make-array 9 :element-type '(unsigned-byte 64)
                               :initial-contents '(#x1A70000000400000 #x2257FFFFFFA00000
                                                   #x1A78000000000001 #x5D90000000000001
                                                   #x3FF0000000000000 #x3CA0000000000001
                                                   #x8000008000000001 #x8000000000000401
                                                   #x33800000)))
(declaim (type (simple-array (unsigned-byte 64) (9)) *x87-in*))

(defun x87-line (n v digits)
  (declare (type u8 n digits) (type u64 v))
  (host-write-dec n)
  (host-write-string " ")
  (host-write-hex v digits)
  (host-newline))

(defun x87-in (i)
  "input I through guest memory (the resolute's functions), so that the C compiler cannot fold the cases"
  (declare (type u8 i))
  (host-mem-write64 (* 8 i) (aref *x87-in* i))
  (host-mem-read64 (* 8 i)))

(define-entry main "main" ()
  (let ((a (x87-in 0)) (b (x87-in 1)) (c (x87-in 2)) (d (x87-in 3))
        (e (x87-in 4)) (f (x87-in 5)) (g (x87-in 6)) (h (x87-in 7)))
    (declare (type u64 a b c d e f g h))
    (x87-line 1 (fmul :f64 :rne a b) 16)
    (x87-line 2 (fdiv :f64 :rne c d) 16)
    (x87-line 3 (fadd :f64 :rne e f) 16)
    (x87-line 4 (int-to-f :f32 :rne g) 8)
    (x87-line 5 (int-to-f :f64 :rne h) 16)
    ;; 1.0 and 2^-24
    (let ((one (bits-f32 #x3F800000)) (u (bits-f32 (ldb (byte 32 0) (x87-in 8)))))
      (x87-line 6 (f32-bits (+ one u u)) 8))
    (x87-line 7 (f64-bits (* (bits-f64 a) (bits-f64 b))) 16)
    (x87-line 8 (f64-bits (/ (bits-f64 c) (bits-f64 d))) 16)))
