;;;; int.lisp - the C bitcode's integer instructions: arithmetic, comparisons, conversions, memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each is what one operator of C does once its operands have a type of W
;;;; bits ([C23] 6.5), with what C leaves undefined given a meaning here, so
;;;; that the bitcode has none: a shift takes its count modulo W; the
;;;; signed division of the least value by -1 wraps; a division by zero
;;;; raises :divide-error.

(in-package :isa.cbc)

;;; ---- arithmetic ([C23] 6.5.5, 6.5.6): modulo 2^W ---------------------------------------

(defcbcw add #x01 :dab (:asm "add" rd ra rb) (:doc "Add")
  (dst w (+ (src w ra) (src w rb))))
(defcbcw sub #x02 :dab (:asm "sub" rd ra rb) (:doc "Subtract")
  (dst w (- (src w ra) (src w rb))))
(defcbcw mul #x03 :dab (:asm "mul" rd ra rb) (:doc "Multiply")
  (dst w (* (src w ra) (src w rb))))

;; "the result of the / operator is the algebraic quotient with any fractional part
;; discarded"; "(a/b)*b + a%b shall equal a" (6.5.5)
(defcbcw divu #x04 :dab (:asm "divu" rd ra rb) (:doc "Divide, unsigned")
  (if (= (src w rb) 0)
      (raise :divide-error)
      (dst w (truncate (src w ra) (src w rb)))))
(defcbcw divs #x05 :dab (:asm "divs" rd ra rb) (:doc "Divide, signed")
  (if (= (src w rb) 0)
      (raise :divide-error)
      (dst w (truncate (ssrc w ra) (ssrc w rb)))))
(defcbcw remu #x06 :dab (:asm "remu" rd ra rb) (:doc "Remainder, unsigned")
  (if (= (src w rb) 0)
      (raise :divide-error)
      (dst w (rem (src w ra) (src w rb)))))
(defcbcw rems #x07 :dab (:asm "rems" rd ra rb) (:doc "Remainder, signed")
  (if (= (src w rb) 0)
      (raise :divide-error)
      (dst w (rem (ssrc w ra) (ssrc w rb)))))

;;; ---- bitwise ([C23] 6.5.3.3, 6.5.10 to 6.5.12) and shifts (6.5.7) -----------------------

(defcbcw and #x08 :dab (:asm "and" rd ra rb) (:doc "AND")
  (dst w (logand (src w ra) (src w rb))))
(defcbcw or #x09 :dab (:asm "or" rd ra rb) (:doc "OR")
  (dst w (logior (src w ra) (src w rb))))
(defcbcw xor #x0A :dab (:asm "xor" rd ra rb) (:doc "Exclusive OR")
  (dst w (logxor (src w ra) (src w rb))))
;; the count modulo W, where C leaves a count of W or more undefined
(defcbcw shl #x0B :dab (:asm "shl" rd ra rb) (:doc "Shift left")
  (dst w (ash (src w ra) (logand (reg gpr rb) (- w 1)))))
(defcbcw shru #x0C :dab (:asm "shru" rd ra rb) (:doc "Shift right, zeros in")
  (dst w (ash (src w ra) (- (logand (reg gpr rb) (- w 1))))))
(defcbcw shrs #x0D :dab (:asm "shrs" rd ra rb) (:doc "Shift right, the sign in")
  (dst w (ash (ssrc w ra) (- (logand (reg gpr rb) (- w 1))))))

;;; ---- comparisons ([C23] 6.5.8, 6.5.9): 1 or 0 ---------------------------------------------

(defcbcw eq #x10 :dab (:asm "eq" rd ra rb) (:doc "Equal")
  (set-reg gpr rd (if (= (src w ra) (src w rb)) 1 0)))
(defcbcw ne #x11 :dab (:asm "ne" rd ra rb) (:doc "Not equal")
  (set-reg gpr rd (if (/= (src w ra) (src w rb)) 1 0)))
(defcbcw ltu #x12 :dab (:asm "ltu" rd ra rb) (:doc "Less than, unsigned")
  (set-reg gpr rd (if (< (src w ra) (src w rb)) 1 0)))
(defcbcw lts #x13 :dab (:asm "lts" rd ra rb) (:doc "Less than, signed")
  (set-reg gpr rd (if (< (ssrc w ra) (ssrc w rb)) 1 0)))
(defcbcw leu #x14 :dab (:asm "leu" rd ra rb) (:doc "Less than or equal, unsigned")
  (set-reg gpr rd (if (<= (src w ra) (src w rb)) 1 0)))
(defcbcw les #x15 :dab (:asm "les" rd ra rb) (:doc "Less than or equal, signed")
  (set-reg gpr rd (if (<= (ssrc w ra) (ssrc w rb)) 1 0)))

;;; ---- conversions ([C23] 6.3.1.3) and constants ---------------------------------------------

;; a W-bit value to 64 bits: its zeros (a move, a truncation) or its sign
(defcbcw zext #x18 :da (:asm "zext" rd ra) (:doc "The low W bits, zeros above")
  (set-reg gpr rd (src w ra)))
(defcbcw sext #x19 :da (:asm "sext" rd ra) (:doc "The low W bits, their sign above")
  (set-reg gpr rd (wrap 64 (ssrc w ra))))

;; a constant in two halves: li gives the sign-extended low half, lih replaces the high one
(defcbc li #x1A :di (:asm "li" rd (simm imm)) (:doc "Load a signed 32-bit constant")
  (set-reg gpr rd (wrap 64 (sext 32 imm))))
(defcbc lih #x1B :di (:asm "lih" rd (simm imm)) (:doc "Load the high 32 bits, the low 32 kept")
  (set-reg gpr rd (logior (ash imm 32) (wrap 32 (reg gpr rd)))))
;; an address from a base: the frame's objects, a struct's members
(defcbc addi #x1C :dai (:asm "addi" rd ra (simm imm)) (:doc "Add a signed 16-bit constant, 64 bits")
  (set-reg gpr rd (wrap 64 (+ (reg gpr ra) (sext 16 imm)))))

;;; ---- memory: little-endian, at ra + a signed 16-bit offset --------------------------------

(defcbcw ld #x20 :dai (:asm "ld" rd (simm imm) ra) (:doc "Load W bits, zeros above")
  (set-reg gpr rd (mem w (+ (reg gpr ra) (sext 16 imm)))))
(defcbcw st #x21 :iab (:asm "st" rb (simm imm) ra) (:doc "Store the low W bits")
  (set-mem w (+ (reg gpr ra) (sext 16 imm)) (src w rb)))
