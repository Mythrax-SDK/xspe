;;;; mul.lisp - A64 multiply and divide, written by hand from the stubs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As int.lisp: the Sail of gen/stubs.lisp (a64.sail) in the normalized
;;;; vocabulary. Register 31 is the zero register in every operand here.

(in-package :isa.a64)

;;; ---- MADD, MSUB ([a64.sail] execute_..._mul_uniform_add_sub) --------------------
;; Ra plus or minus Rn * Rm, at the width (MUL and MNEG are these with Ra 31)
(defa64w madd (w) (set-x rd w (wrap w (+ (xreg ra w) (* (xreg rn w) (xreg rm w))))))
(defa64w msub (w) (set-x rd w (wrap w (- (xreg ra w) (* (xreg rn w) (xreg rm w))))))

;;; ---- SMADDL, UMADDL ([a64.sail] execute_..._mul_widening_32_64) -----------------
;; Xa + Wn * Wm, the 32-bit operands extended by their sign or not
(defa64 smaddl (:doc "smaddl")
  (set-x rd 64 (wrap 64 (+ (xreg ra 64) (* (sext 32 (xreg rn 32)) (sext 32 (xreg rm 32)))))))
(defa64 umaddl (:doc "umaddl")
  (set-x rd 64 (wrap 64 (+ (xreg ra 64) (* (xreg rn 32) (xreg rm 32))))))

;;; ---- SMULH, UMULH ([a64.sail] execute_..._mul_widening_64_128hi) ----------------
;; the high 64 bits of the 128-bit product, signed or unsigned (the core's MULH)
(defa64 smulh (:doc "smulh") (set-x rd 64 (mulh 64 (xreg rn 64) (xreg rm 64) :signed)))
(defa64 umulh (:doc "umulh") (set-x rd 64 (mulh 64 (xreg rn 64) (xreg rm 64) :unsigned)))

;;; ---- SDIV, UDIV ([a64.sail] execute_aarch64_instrs_integer_arithmetic_div) -------
;; the quotient rounded toward zero; a divisor of 0 gives 0; INT_MIN / -1 is
;; INT_MIN (the exact 2^(W-1) wrapped to the width). A divisor of -1 negates
;; at the width, so the quotient 2^63 is never formed: lowered code divides
;; in signed 64 bits, where it does not fit, and trapped on it
(defa64w sdiv (w)
  (let ((d (sext w (xreg rm w))))
    (set-x rd w (cond ((= d 0) 0)
                      ((= d -1) (wrap w (- (xreg rn w))))
                      (t (wrap w (truncate (sext w (xreg rn w)) d)))))))
(defa64w udiv (w)
  (let ((d (xreg rm w)))
    (set-x rd w (if (= d 0) 0 (truncate (xreg rn w) d)))))
