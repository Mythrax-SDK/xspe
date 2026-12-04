;;;; fpu.lisp - the R5900's FPU (coprocessor 1): single precision only, not IEEE 754.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EEUM] (EE Core User's Manual) ch. 8 "FPU" and [EECORE] (EE Core
;;;; Instruction Set Manual) "COP1 instructions"; the arithmetic, which is
;;;; the EE's own (no infinities, NaNs or denormals, truncation, results
;;;; clamped to +-MAX), is eefloat.lisp's, after the FPU's adder has
;;;; aligned the operands of a sum (FPU-ALIGN). PCSX2 [PCSX2] (pcsx2/FPU.cpp,
;;;; DebugTools/DisR5900asm.cpp at commit 2d5faa6) where it settles a
;;;; detail. The R3000A has no FPU: its table has the MIPS I COP1 encodings,
;;;; without semantics; every DEFMIPS here is (:only :r5900).
;;;;
;;;; State: mips-fpr (32 registers of 32 bits, the single's bits), mips-facc
;;;; (the accumulator ACC of adda.s, madd.s ...), mips-fcr31 (FCR31):
;;;;   bit 23 C   the condition (c.cond.s, bc1f/bc1t)
;;;;   bit 17 I, 16 D, 15 O, 14 U: the flags of the last operation that
;;;;       updates them (invalid, divide by zero, overflow, underflow)
;;;;   bit 6 SI, 5 SD, 4 SO, 3 SU: the same, sticky (only CTC1 clears them)
;;;; Which flags an instruction updates follows the instruction set manual
;;;; as PCSX2 reads it (FPU.cpp, clearFPUFlags): the arithmetic O and U,
;;;; div.s and sqrt.s D and I, abs/neg/max/min clear O and U. A quotient
;;;; of div.s out of the range is +-MAX or a zero and leaves O and U as
;;;; they were (2^-126 / 3 = 0 with no flag on a console [PS2AUTOTESTS],
;;;; ee_fpu/fcr "Underflow"; PCSX2's DIV_S passes no flag either).
;;;; RSQRT.S's O and U are an open point (README.md, "Open points"): the
;;;; description updates them where the build keeps float flags, and an
;;;; hle build leaves them as they were (RSQRT.S below).
;;;; The control registers as a console reads them [PS2AUTOTESTS] (ee_fpu/fcr,
;;;; ee_fpu/transfer): CFC1 of the registers 0 to 15 gives FCR0, #x2E30
;;;; (implementation and revision), and of 16 to 31 FCR31; FCR31's bits 24
;;;; and 0 read as 1, and CTC1 writes only C, the flags and the sticky flags
;;;; (+FCR31-WRITABLE+); CTC1 to FCR0 changes nothing. CTC1 to the
;;;; registers 1 to 30 is not in the suite: nothing is written, as PCSX2's
;;;; CTC1.
;;;; The FPU raises no exceptions; Coprocessor Unusable (Status.CU1 clear)
;;;; is not checked, as in PCSX2's interpreter.
;;;;
;;;; The R5900's encodings are binutils' (gen/opcodes.lisp), except sqrt.s:
;;;; the EE reads its operand from the ft field (bits 20..16), "SQRT.S fd,
;;;; ft" [EECORE], as PCSX2's interpreter (SQRT_S: _Ft_) and disassembler
;;;; (DisR5900asm.cpp: "sqrt.s fd, ft") do, while binutils 2.44 gives the
;;;; R5900 MIPS II's sqrt.s (fs, bits 15..11). The R5900's entry is
;;;; replaced here (DEFMIPSENC replaces the entry of the same name and
;;;; models); binutils' cvt.w.s for the R5900 is named trunc.w.s (the EE's
;;;; conversion truncates), kept, with "cvt.w.s" as its assembler mnemonic.

(in-package :isa.mips)

(defmipsenc sqrt.s "01000110000 ft:5 00000 fd:5 000100" :in (:r5900)
  :args "D,T" :pinfo (:wr-1 :rd-2 :fp-s))

;;; ---- registers and flags ------------------------------------------------------------


(defconstant +fcr-c+ #x800000)
(defconstant +fcr0+ #x2E30 "FCR0: implementation #x2E, revision 3.0")
(defconstant +fcr31-ones+ #x01000001 "FCR31's bits that read as 1")
;; C, I D O U, SI SD SO SU
(defconstant +fcr31-writable+ #x0083C078)

;; FCR31's bits for flags F (EF-...): the current ones and the sticky ones
(defmacro ef-cur (f)
  `(logior (ash (bit-at ,f 0) 15) (ash (bit-at ,f 1) 14) (ash (bit-at ,f 2) 16) (ash (bit-at ,f 3) 17)))
(defmacro ef-sticky (f)
  `(logior (ash (bit-at ,f 0) 4) (ash (bit-at ,f 1) 3) (ash (bit-at ,f 2) 5) (ash (bit-at ,f 3) 6)))

(defun ee-fcr31 (fcr flags track)
  "FCR31 after an operation that raised FLAGS and updates the flags TRACK
   (both EF-... sets): TRACK's current flags replaced, sticky ones added"
  (declare (type (unsigned-byte 32) fcr) (type (unsigned-byte 4) flags track))
  (let ((f (logand flags track)))
    (logior (logand fcr (wrap 32 (lognot (ef-cur track)))) (ef-cur f) (ef-sticky f))))

;; DEST, a register ((reg fpr fd), (reg facc)), <- the low 32 bits of R (an
;; eefloat result), the flags of TRACK updated
(defmacro fpu-set (dest r track)
  `(let ((v ,r))
     (set-reg ,@(cdr dest) (wrap 32 v))
     (set-reg fcr31 (ee-fcr31 (reg fcr31) (bit-field v 32 4) ,track))))

(defconstant +ef-ou+ 3)                 ; O and U
(defconstant +ef-di+ 12)                ; D and I

;;; ---- the adder ----------------------------------------------------------------------
;;; The FPU's adder does not sum exactly and then truncate. It aligns the
;;; operand of the smaller exponent to the other one and keeps one guard
;;; bit below the larger operand's last place: the bits of the smaller
;;; operand below the guard bit are dropped before the sum. An operand
;;; whose exponent is 25 or more below the other's leaves a zero of its
;;; sign. On a console [PS2AUTOTESTS] (ee_fpu/arithmetic): -MAX + 1 = -MAX,
;;; MAX - 1 = MAX, #x7F800001 - 1 = #x7F800001, where the exact sums
;;; truncated end in ...E and ...0. Those lines have exponents 128 apart;
;;; that the adder keeps one guard bit, no more, is PCSX2's [PCSX2]
;;; (pcsx2/x86/iFPUd.cpp, FPU_ADD_SUB, "the PS2 uses a single guard bit?").
;;; A sum of operands of the same sign is the exact sum truncated either
;;; way; a difference can be one unit of the last place larger.

(defun fpu-align (x y)
  "the single X as the adder takes it beside Y: its bits below the guard
   bit of Y's exponent dropped"
  (declare (type (unsigned-byte 32) x y))
  (let ((d (- (ef-bexp y) (ef-bexp x))))
    (cond ((< d 2) x)
          ((> d 24) (logand x #x80000000))
          (t (ash (ash x (- 1 d)) (- d 1))))))

(defun fpu-fadd (a b)
  "A + B by the FPU's adder"
  (declare (type (unsigned-byte 32) a b))
  (ee-fadd (fpu-align a b) (fpu-align b a)))

(defun fpu-fsub (a b)
  "A - B by the FPU's adder"
  (declare (type (unsigned-byte 32) a b))
  (ee-fsub (fpu-align a b) (fpu-align b a)))

;;; ---- the divider --------------------------------------------------------------------
;;; On a console [PS2AUTOTESTS] (ee_fpu/muldiv, ee_fpu/sqrt) DIV.S and SQRT.S do
;;; not truncate: 1 / #x3FFFFFFF = #x3F000001, sqrt(#x3FFFFFFF) =
;;; #x3FB504F3, sqrt(MAX) = #x5FB504F3, sqrt(#x5EADBEEF) = #x4F152108, each
;;; one unit of the last place above the truncated value and the nearest
;;; single to the exact one. Every quotient (36 lines) and root (21) of the
;;; suite is the exact value rounded to nearest, which is the rule here;
;;; the divider's own algorithm is not documented *(unverified beyond those
;;; lines)*. The square root of a zero is +0, of -0 too. RSQRT.S with ft a
;;; zero gives +-MAX by the sign of fs (+0, -0: #x7FFFFFFF; -0, +0:
;;; #xFFFFFFFF), where PCSX2's RSQRT_S takes the sign of ft. RSQRT.S's
;;; other results are eefloat.lisp's (fs / sqrt(ft) truncated once): 2 of
;;; the suite's 39 lines are one unit above it (1 / sqrt(25) = #x3E4CCCCD,
;;; 1 / sqrt(#x7F800001) = #x1F800000), and no rule of one or two
;;; roundings gives all 39 (README.md, "Approximate or left out").

(defun fpu-fdiv (a b)
  "A / B rounded to nearest; a zero operand as EE-FDIV"
  (declare (type (unsigned-byte 32) a b))
  (if (or (ef-zero-p a) (ef-zero-p b))
      (ee-fdiv a b)
      (ee-pack-near (fdiv :f64 :rtz (ee-f64 a) (ee-f64 b)))))

(defun fpu-fsqrt (b)
  "the square root of B rounded to nearest; of the magnitude with EF-I
   when B is negative; +0 for a zero of either sign"
  (declare (type (unsigned-byte 32) b))
  (if (ef-zero-p b)
      0
      (logior (ee-pack-near (fsqrt :f64 :rtz (fabs :f64 (ee-f64 b))))
              (if (= (ef-sign b) 1) (ash +ef-i+ 32) 0))))

(defun fpu-frsqrt (a b)
  "A / sqrt(B) as EE-FRSQRT; B a zero: +-MAX by A's sign, with EF-D"
  (declare (type (unsigned-byte 32) a b))
  (if (ef-zero-p b)
      (logior (ash (ef-sign a) 31) +ee-max+ (ash +ef-d+ 32))
      (ee-frsqrt a b)))

;; ACC +- fs * ft: the product truncated first, its flags kept; the sum by
;; the adder (#x7F800001 - 1 * 1 = #x7F800001 [PS2AUTOTESTS], ee_fpu/muldiv).
;; A product that overflowed is the result, +-MAX by its sign (negated by
;; the subtracting forms): ACC is not added to it (-MAX + MAX * MAX = MAX,
;; #x7F800000 - #x7F800000 * #x7F800000 = -MAX, the same lines).
(defmacro fpu-madd (acc a b sub)
  `(let* ((p (ee-fmul ,a ,b))
          (q (wrap 32 ,(if sub '(ee-fneg (wrap 32 p)) 'p)))
          (r (if (= (bit-at p 32) 1) q (fpu-fadd ,acc q))))
     (logior r (logand p #xF00000000))))

;;; ---- moves ([EECORE] MFC1 MTC1 CFC1 CTC1 LWC1 SWC1 MOV.S) ----------------------------

(defmips mfc1 (:only :r5900) (:asm "mfc1" rt fs) (:doc "Move Word from Floating Point")
  (set-reg gpr rt (reg32 (reg fpr fs))))
(defmips mtc1 (:only :r5900) (:asm "mtc1" rt fs) (:doc "Move Word to Floating Point")
  (set-reg fpr fs (wrap 32 (reg gpr rt))))
(defmips cfc1 (:only :r5900) (:asm "cfc1" rt rd) (:doc "Move Control Word from Floating Point")
  (set-reg gpr rt (reg32 (if (< rd 16) +fcr0+ (logior (reg fcr31) +fcr31-ones+)))))
(defmips ctc1 (:only :r5900) (:asm "ctc1" rt rd) (:doc "Move Control Word to Floating Point")
  (when (= rd 31) (set-reg fcr31 (logand (wrap 32 (reg gpr rt)) +fcr31-writable+))))

(defmips lwc1 (:only :r5900) (:asm "lwc1" ft (simm imm) rs) (:doc "Load Word to Floating Point")
  (let ((a (vaddr rs imm)))
    (if (/= (wrap 2 a) 0)
        (raise :address-error :access :load)
        (set-reg fpr ft (mem 32 a)))))
(defmips swc1 (:only :r5900) (:asm "swc1" ft (simm imm) rs) (:doc "Store Word from Floating Point")
  (let ((a (vaddr rs imm)))
    (if (/= (wrap 2 a) 0)
        (raise :address-error :access :store)
        (set-mem 32 a (reg fpr ft)))))

(defmips mov.s (:only :r5900) (:asm "mov.s" fd fs) (:doc "Floating Point Move")
  (set-reg fpr fd (reg fpr fs)))

;;; ---- arithmetic ([EECORE] ADD.S SUB.S MUL.S DIV.S SQRT.S RSQRT.S ABS.S NEG.S) ---------

(defmips add.s (:only :r5900) (:asm "add.s" fd fs ft) (:doc "Floating Point Add")
  (fpu-set (reg fpr fd) (fpu-fadd (reg fpr fs) (reg fpr ft)) +ef-ou+))
(defmips sub.s (:only :r5900) (:asm "sub.s" fd fs ft) (:doc "Floating Point Subtract")
  (fpu-set (reg fpr fd) (fpu-fsub (reg fpr fs) (reg fpr ft)) +ef-ou+))
(defmips mul.s (:only :r5900) (:asm "mul.s" fd fs ft) (:doc "Floating Point Multiply")
  (fpu-set (reg fpr fd) (ee-fmul (reg fpr fs) (reg fpr ft)) +ef-ou+))
(defmips div.s (:only :r5900) (:asm "div.s" fd fs ft) (:doc "Floating Point Divide")
  (fpu-set (reg fpr fd) (fpu-fdiv (reg fpr fs) (reg fpr ft)) +ef-di+))
(defmips sqrt.s (:only :r5900) (:asm "sqrt.s" fd ft) (:doc "Floating Point Square Root")
  (fpu-set (reg fpr fd) (fpu-fsqrt (reg fpr ft)) +ef-di+))
;; RSQRT.S updates D and I. Whether a console's also updates O and U is
;; not known: PCSX2's RSQRT_S [PCSX2] (pcsx2/FPU.cpp) passes no flag
;; to its overflow and underflow checks, and the suite has no line that
;; decides [PS2AUTOTESTS] (ee_fpu/sqrt prints no flags). They are updated
;; here, as before, but in an hle build, which leaves them as they were
;; (docs/design.md, "HLE and LLE": float flags no game reads; the PS2's
;; builds are hle only for now). The result is the same in both.
(defmips rsqrt.s (:only :r5900) (:asm "rsqrt.s" fd fs ft) (:doc "Floating Point Reciprocal Square Root")
  (fpu-set (reg fpr fd) (fpu-frsqrt (reg fpr fs) (reg fpr ft))
           (build-case (:hle +ef-di+)
                       ;; LLE: O and U of the result (an open point, README.md)
                       (t (logior +ef-ou+ +ef-di+)))))

;; ABS.S, NEG.S: the sign bit only; O and U cleared
(defmips abs.s (:only :r5900) (:asm "abs.s" fd fs) (:doc "Floating Point Absolute Value")
  (fpu-set (reg fpr fd) (logand (reg fpr fs) #x7FFFFFFF) +ef-ou+))
(defmips neg.s (:only :r5900) (:asm "neg.s" fd fs) (:doc "Floating Point Negate")
  (fpu-set (reg fpr fd) (ee-fneg (reg fpr fs)) +ef-ou+))

;;; ---- the accumulator ([EECORE] ADDA.S SUBA.S MULA.S MADD.S MSUB.S MADDA.S MSUBA.S) ---

(defmips adda.s (:only :r5900) (:asm "adda.s" fs ft) (:doc "Floating Point Add to Accumulator")
  (fpu-set (reg facc) (fpu-fadd (reg fpr fs) (reg fpr ft)) +ef-ou+))
(defmips suba.s (:only :r5900) (:asm "suba.s" fs ft) (:doc "Floating Point Subtract to Accumulator")
  (fpu-set (reg facc) (fpu-fsub (reg fpr fs) (reg fpr ft)) +ef-ou+))
(defmips mula.s (:only :r5900) (:asm "mula.s" fs ft) (:doc "Floating Point Multiply to Accumulator")
  (fpu-set (reg facc) (ee-fmul (reg fpr fs) (reg fpr ft)) +ef-ou+))
;; MADD.S: "fd <- ACC + fs * ft"; MSUB.S: "fd <- ACC - fs * ft"
(defmips madd.s (:only :r5900) (:asm "madd.s" fd fs ft) (:doc "Floating Point Multiply-Add")
  (fpu-set (reg fpr fd) (fpu-madd (reg facc) (reg fpr fs) (reg fpr ft) nil) +ef-ou+))
(defmips msub.s (:only :r5900) (:asm "msub.s" fd fs ft) (:doc "Floating Point Multiply-Subtract")
  (fpu-set (reg fpr fd) (fpu-madd (reg facc) (reg fpr fs) (reg fpr ft) t) +ef-ou+))
(defmips madda.s (:only :r5900) (:asm "madda.s" fs ft) (:doc "Floating Point Multiply-Add to Accumulator")
  (fpu-set (reg facc) (fpu-madd (reg facc) (reg fpr fs) (reg fpr ft) nil) +ef-ou+))
(defmips msuba.s (:only :r5900) (:asm "msuba.s" fs ft) (:doc "Floating Point Multiply-Subtract to Accumulator")
  (fpu-set (reg facc) (fpu-madd (reg facc) (reg fpr fs) (reg fpr ft) t) +ef-ou+))

;;; ---- maximum, minimum ([EECORE] MAX.S MIN.S): O and U cleared ------------------------

(defmips max.s (:only :r5900) (:asm "max.s" fd fs ft) (:doc "Floating Point Maximum")
  (fpu-set (reg fpr fd) (ee-fmax (reg fpr fs) (reg fpr ft)) +ef-ou+))
(defmips min.s (:only :r5900) (:asm "min.s" fd fs ft) (:doc "Floating Point Minimum")
  (fpu-set (reg fpr fd) (ee-fmin (reg fpr fs) (reg fpr ft)) +ef-ou+))

;;; ---- conversions ([EECORE] CVT.S.W CVT.W.S) -----------------------------------------

(defmips cvt.s.w (:only :r5900) (:asm "cvt.s.w" fd fs) (:doc "Fixed-point Convert to Single Floating Point")
  (set-reg fpr fd (wrap 32 (ee-fcvt-sw (reg fpr fs)))))
;; CVT.W.S (binutils' trunc.w.s for the R5900): toward zero, saturating
(defmips trunc.w.s (:only :r5900) (:asm "cvt.w.s" fd fs) (:doc "Floating Point Convert to Word Fixed-point")
  (set-reg fpr fd (ee-fcvt-ws (reg fpr fs))))

;;; ---- compares and branches ([EECORE] C.F.S C.EQ.S C.LT.S C.LE.S BC1F BC1T BC1FL BC1TL)
;;; compare as numbers (denormals and both zeros equal), C <- the result

(defmacro set-fcc (test) `(set-reg-field fcr31 c (b2i ,test)))

(defmips c.f.s (:only :r5900) (:asm "c.f.s" fs ft) (:doc "Floating Point Compare False")
  (set-fcc nil))
(defmips c.eq.s (:only :r5900) (:asm "c.eq.s" fs ft) (:doc "Floating Point Compare Equal")
  (set-fcc (= (ee-feq (reg fpr fs) (reg fpr ft)) 1)))
(defmips c.lt.s (:only :r5900) (:asm "c.lt.s" fs ft) (:doc "Floating Point Compare Less Than")
  (set-fcc (= (ee-flt (reg fpr fs) (reg fpr ft)) 1)))
(defmips c.le.s (:only :r5900) (:asm "c.le.s" fs ft) (:doc "Floating Point Compare Less Than or Equal")
  (set-fcc (= (ee-fle (reg fpr fs) (reg fpr ft)) 1)))

(defmacro fcc () `(reg-field fcr31 c))

(defmips bc1f (:only :r5900) (:asm "bc1f" (b-rel offset)) (:doc "Branch on FP False")
  (when (= (fcc) 0) (branch-to (branch-target offset))))
(defmips bc1t (:only :r5900) (:asm "bc1t" (b-rel offset)) (:doc "Branch on FP True")
  (when (= (fcc) 1) (branch-to (branch-target offset))))
(defmips bc1fl (:only :r5900) (:asm "bc1fl" (b-rel offset)) (:doc "Branch on FP False Likely")
  (if (= (fcc) 0) (branch-to (branch-target offset)) (nullify)))
(defmips bc1tl (:only :r5900) (:asm "bc1tl" (b-rel offset)) (:doc "Branch on FP True Likely")
  (if (= (fcc) 1) (branch-to (branch-target offset)) (nullify)))
