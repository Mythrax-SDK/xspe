;;;; eefloat.lisp - the Emotion Engine's single precision as rules around the IEEE primitives: the arithmetic of its FPU (COP1) and of the VUs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The EE's FPU and its vector units use the IEEE 754 single format but
;;;; not its rules [EEUM] ch. 8 "FPU", [VUUM] "Floating-Point Operations":
;;;;
;;;;  - no infinities or NaNs: exponent 255 is an ordinary exponent, so the
;;;;    largest magnitude is #x7FFFFFFF (about 6.8e38), MAX below;
;;;;  - no denormals: an operand with exponent 0 is a zero (of its sign);
;;;;  - every result is rounded toward zero (truncated), but the FPU's
;;;;    quotient and square root, which a console rounds to nearest
;;;;    (EE-PACK-NEAR; fpu.lisp says where);
;;;;  - a result too large is +-MAX and sets the overflow flag (O); one
;;;;    below the smallest normal (2^-126) is a zero of its sign and sets
;;;;    the underflow flag (U);
;;;;  - x / 0 is +-MAX with the divide-by-zero flag (D); 0 / 0 and the
;;;;    square root of a negative number set the invalid flag (I), the root
;;;;    being taken of the magnitude.
;;;;
;;;; Written with the kit's IEEE primitives (src/core/float.lisp,
;;;; docs/float.md) and two format rules around them:
;;;;
;;;;  - EE-F64: every EE value (exponent 255 included, a zero for exponent 0)
;;;;    is exactly an IEEE double, so an operation is the IEEE double
;;;;    operation on the operands' doubles, rounded toward zero (:rtz);
;;;;  - EE-PACK: the double result back in the EE's format, truncated to 24
;;;;    significant bits, +-MAX with O above the EE's range, a zero of its
;;;;    sign with U below 2^-126. Below exponent 255 it is (fcvt :f32 :f64
;;;;    :rtz r); IEEE single has no exponent 255, so it is a rule on bits.
;;;;
;;;; Why one double operation toward zero and then the truncation give the
;;;; EE's result, the exact value truncated to 24 bits, as the integer
;;;; implementation this replaces computed it (tests/isa/mips/eeref.lisp
;;;; keeps it as the reference of mips_eefloat):
;;;;  - truncations nest: a value truncated to 53 bits and then to 24 is the
;;;;    value truncated to 24, the 24-bit values being among the 53-bit ones;
;;;;  - products of two 24-bit significands are exact in 53 bits, and every
;;;;    EE operand and result lies far inside the double's exponent range
;;;;    (2^-381 .. 2^258 at most), so no double rounding underflows or
;;;;    overflows;
;;;;  - A / sqrt(B), "truncated once" (RSQRT), is sqrt(A*A / B): A*A is
;;;;    exact, and for a 24-bit g, g*g <= A*A/B holds exactly when g*g is at
;;;;    most A*A/B truncated to 53 bits (g*g has 48 significant bits), so the
;;;;    largest such g, the result, is the same for both.
;;;;
;;;; Every function returns the result's 32 bits with the flags it raised
;;;; above them (EF-O, EF-U, EF-D, EF-I at bits 32..35); the FPU and the VUs
;;;; put them in their own registers (fpu.lisp, vu0.lisp, src/isa/vu).
;;;;
;;;; What this does not reproduce: the hardware's adder keeps fewer guard
;;;; bits than an exact sum, so that some sums of operands of different
;;;; exponents differ from the truncated exact sum by one unit in the last
;;;; place. The FPU's adder has its rule, a rule on the operands'
;;;; significands before EE-FADD (fpu.lisp, FPU-ALIGN: one guard bit); the
;;;; VUs' sums are still the exact sum truncated, no console's result for
;;;; them being at hand. The FPU's multiply-add truncates the product
;;;; before adding and keeps a product that overflowed (fpu.lisp,
;;;; FPU-MADD); the VUs' adds ACC to the clamped product as before.

(in-package :isa.mips)

(defconstant +ee-max+ #x7FFFFFFF "the largest magnitude")
(defconstant +ef-o+ 1)
(defconstant +ef-u+ 2)
(defconstant +ef-d+ 4)
(defconstant +ef-i+ 8)

;; the parts of single X: sign bit, biased exponent, mantissa with the
;; hidden bit (0 for exponent 0: zero and denormals)
(defmacro ef-sign (x) `(bit-at ,x 31))
(defmacro ef-bexp (x) `(bit-field ,x 23 8))
(defmacro ef-mant (x) `(if (= (bit-field ,x 23 8) 0) 0 (logior (bit-field ,x 0 23) #x800000)))

;; is X a zero for the EE (exponent 0: a zero or a denormal)?
(defmacro ef-zero-p (x) `(= (bit-field ,x 23 8) 0))

(defun ee-f64 (x)
  "the IEEE double of the EE single X, exactly: exponent 255 is a normal
   exponent, exponent 0 a zero of X's sign"
  (declare (type (unsigned-byte 32) x))
  (if (ef-zero-p x)
      (ash (ef-sign x) 63)
      (logior (ash (ef-sign x) 63) (ash (+ (ef-bexp x) 896) 52) (ash (bit-field x 0 23) 29))))

(defun ee-pack (r)
  "the double R (finite, not below 2^-1022 unless zero) as an EE single
   truncated to 24 bits, overflow +-MAX with EF-O, below 2^-126 a zero of
   its sign with EF-U; the flags at bit 32"
  (declare (type (unsigned-byte 64) r))
  (let ((s (bit-at r 63)) (e (- (bit-field r 52 11) 896)))
    (cond ((fzero-p :f64 r) (ash s 31))
          ((> e 255) (logior (ash s 31) +ee-max+ (ash +ef-o+ 32)))
          ((< e 1) (logior (ash s 31) (ash +ef-u+ 32)))
          (t (logior (ash s 31) (ash e 23) (bit-field r 29 23))))))

(defun ee-pack-near (r)
  "the double R (not a zero) as an EE single rounded to nearest: half a
   unit of the single's last place (bit 28 of the double) added to the
   magnitude, then truncated by EE-PACK. For a quotient or a square root
   of EE singles truncated to 53 bits: its bit 28 is the exact one, and
   no such value lies halfway between two singles (a 25-bit odd
   significand times a divisor, or squared, has more than 24 bits)"
  (declare (type (unsigned-byte 64) r))
  (ee-pack (wrap 64 (+ r (ash 1 28)))))

(defun ee-fadd (a b)
  "A + B"
  (declare (type (unsigned-byte 32) a b))
  (ee-pack (fadd :f64 :rtz (ee-f64 a) (ee-f64 b))))

(defun ee-fneg (a)
  (declare (type (unsigned-byte 32) a))
  (fneg :f32 a))

(defun ee-fsub (a b)
  "A - B"
  (declare (type (unsigned-byte 32) a b))
  (ee-pack (fsub :f64 :rtz (ee-f64 a) (ee-f64 b))))

(defun ee-fmul (a b)
  "A * B (exact as a double: truncated once, by EE-PACK)"
  (declare (type (unsigned-byte 32) a b))
  (ee-pack (fmul :f64 :rtz (ee-f64 a) (ee-f64 b))))

(defun ee-fdiv (a b)
  "A / B; by zero +-MAX with EF-D, or EF-I for 0 / 0"
  (declare (type (unsigned-byte 32) a b))
  (if (ef-zero-p b)
      (logior (ash (logxor (ef-sign a) (ef-sign b)) 31) +ee-max+ (ash (if (ef-zero-p a) +ef-i+ +ef-d+) 32))
      (ee-pack (fdiv :f64 :rtz (ee-f64 a) (ee-f64 b)))))

(defun ee-fsqrt (b)
  "the square root of B; of the magnitude with EF-I when B is negative; a
   zero is kept with its sign"
  (declare (type (unsigned-byte 32) b))
  (if (ef-zero-p b)
      (ash (ef-sign b) 31)
      (logior (ee-pack (fsqrt :f64 :rtz (fabs :f64 (ee-f64 b))))
              (if (= (ef-sign b) 1) (ash +ef-i+ 32) 0))))

(defun ee-frsqrt (a b)
  "A / sqrt(B), truncated once (as sqrt(A * A / B), see above); B zero:
   +-MAX (B's sign) with EF-D; B negative: of its magnitude with EF-I (as
   PCSX2's RSQRT_S)"
  (declare (type (unsigned-byte 32) a b))
  (let ((flag (if (= (ef-sign b) 1) (ash +ef-i+ 32) 0)))
    (cond ((ef-zero-p b) (logior (ash (ef-sign b) 31) +ee-max+ (ash +ef-d+ 32)))
          ((ef-zero-p a) (logior (ash (ef-sign a) 31) flag))
          (t (let* ((x (ee-f64 a))
                    (q (fdiv :f64 :rtz (fmul :f64 :rtz x x) (fabs :f64 (ee-f64 b)))))
               (logior (ee-pack (fcopysign :f64 (fsqrt :f64 :rtz q) x)) flag))))))

(defun ee-fcvt-sw (x)
  "the 32-bit signed integer X as a single, truncated (always an IEEE
   normal single: no flags)"
  (declare (type (unsigned-byte 32) x))
  (int-to-f :f32 :rtz (sext 32 x)))

(defun ee-fcvt-ws (x)
  "single X as a 32-bit signed integer, truncated toward zero; beyond the
   range #x7FFFFFFF or #x80000000 by its sign"
  (declare (type (unsigned-byte 32) x))
  (wrap 32 (fcvt-to-int :f64 :rtz (ee-f64 x) -2147483648 2147483647)))

;; the EE's comparisons: as numbers, denormals and both zeros equal, 1 or 0
(defmacro ee-feq (a b) `(feq :f64 (ee-f64 ,a) (ee-f64 ,b)))
(defmacro ee-flt (a b) `(flt :f64 (ee-f64 ,a) (ee-f64 ,b)))
(defmacro ee-fle (a b) `(fle :f64 (ee-f64 ,a) (ee-f64 ,b)))

;; MAX.S, MIN.S and the VUs' MAX/MINI are not numeric comparisons: they
;; compare the bits as sign and magnitude (a denormal is above zero), as
;; PCSX2's fp_max/fp_min do. An integer rule of the EE's, no primitive.
(defun ee-fmax (a b)
  "the larger of A and B as the EE compares them (sign and magnitude, on
   the bits as they are; PCSX2 fp_max)"
  (declare (type (unsigned-byte 32) a b))
  (let ((x (sext 32 a)) (y (sext 32 b)))
    (if (and (< x 0) (< y 0))
        (if (< x y) a b)
        (if (> x y) a b))))

(defun ee-fmin (a b)
  (declare (type (unsigned-byte 32) a b))
  (let ((x (sext 32 a)) (y (sext 32 b)))
    (if (and (< x 0) (< y 0))
        (if (> x y) a b)
        (if (< x y) a b))))

;; FTOIn: "ft <- int(fs * 2^n)", truncated, saturated to the signed 32-bit
;; range; ITOFn: "ft <- float(fs) / 2^n", fs a signed 32-bit integer,
;; truncated [VUUM]. The scaling by 2^n is exact.
(defun ee-ftoi (x n)
  (declare (type (unsigned-byte 32) x) (type (unsigned-byte 4) n))
  (wrap 32 (fcvt-to-int :f64 :rtz (fmul :f64 :rne (ee-f64 x) (ash (+ 1023 n) 52)) -2147483648 2147483647)))

(defun ee-itof (x n)
  (declare (type (unsigned-byte 32) x) (type (unsigned-byte 4) n))
  (wrap 32 (ee-pack (fmul :f64 :rne (int-to-f :f64 :rne (sext 32 x)) (ash (- 1023 n) 52)))))
