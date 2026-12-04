;;;; vu0.lisp - the R5900's coprocessor 2: VU0 in macro mode (its upper and lower instructions issued by the EE core), moves to and from it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [VUUM] (VU User's Manual: "Macro Mode", the FMAC/FDIV/IALU/RANDU
;;;; instructions, "Flags") and [EECORE] (COP2 instructions QMFC2 QMTC2 CFC2
;;;; CTC2 LQC2 SQC2 BC2*); PCSX2 [PCSX2] (pcsx2/VU0.cpp, VUops.cpp,
;;;; VUflags.cpp, COP2.cpp at commit 2d5faa6) where it settles a detail. The
;;;; arithmetic is the EE's single precision of eefloat.lisp (no infinities
;;;; or NaNs, truncation, +-MAX, denormals as zero). Sums and differences
;;;; (ADD, SUB, their ACC forms, the sum of MADD, MSUB and OPMSUB) are its
;;;; adder's, one guard bit (EE-SUM, EE-DIFF: what rests on PCSX2 and what
;;;; is an inference is said there); the square root of a zero is +0
;;;; (EE-FSQRT-POS). The FPU's rounding of its quotient and root to
;;;; nearest and its multiply-add's kept product are not the VUs': DIV,
;;;; SQRT and RSQRT truncate (PCSX2 has a rounding mode of its own for the
;;;; FPU's divider, FPUDivFPCR, nearest, and none for a VU's, which runs
;;;; in the VU's own mode: pcsx2/Pcsx2Config.cpp), and MADD adds ACC to
;;;; the clamped product.
;;;;
;;;; State:
;;;;  - mips-vf: vf0..vf31, lanes x y z w at 4r+0 .. 4r+3 (the order of the
;;;;    lanes in memory and in a GPR after QMFC2: x is bits 31..0). vf0 reads
;;;;    (0, 0, 0, 1.0) and writes to it are dropped (VF), whatever the array
;;;;    holds.
;;;;  - mips-vacc: ACC, lanes x y z w.
;;;;  - mips-cop2c, by CFC2 number: 0-15 vi0..vi15 (16 bits; vi0 reads 0),
;;;;    16 Status, 17 MAC, 18 Clipping, 20 R, 21 I, 22 Q, 26 TPC, 27 CMSAR0,
;;;;    28 FBRST, 29 VPU-STAT, 31 CMSAR1.
;;;;  - VU0's data memory (4 KiB) is the EE's physical #x11004000 [EEUM]
;;;;    "Memory map"; VLQI, VSQI, VILWR ... address it by quadword (vi * 16,
;;;;    modulo 4 KiB) through the core's guest memory, little-endian, x at
;;;;    the lowest address. The machine maps that range.
;;;;
;;;; Flags [VUUM] "MAC Flags", "Status Flags": an FMAC instruction (add, sub,
;;;; mul, madd, msub, their ACC forms, opmula, opmsub) sets the MAC flag's
;;;; four bits per lane, Z (bit 3-lane), S (4 + 3-lane), U (8 + ...), O (12 +
;;;; ...), x the highest of each group, for the lanes it writes, and clears
;;;; them for the others; then Status bits 0-3 (Z S U O: any lane) and their
;;;; sticky copies 6-9. FDIV (vdiv, vsqrt, vrsqrt) sets Status I (4) and D
;;;; (5) and the sticky 10, 11. In macro mode every result is available to
;;;; the next instruction (VWAITQ does nothing); the flags are those of the
;;;; last instruction, as PCSX2's macro mode keeps them.
;;;;
;;;; Out of scope: VCALLMS and VCALLMSR start a VU0 micro program, which
;;;; this file does not run. Their recorded effect is the state they leave
;;;; for a machine's micro-mode interpreter: TPC (26) <- the start address
;;;; (imm15, or CMSAR0), VPU-STAT (29) bit 0 (VU0 busy) <- 1. CTC2 to
;;;; CMSAR1 (which starts VU1) and FBRST's resets are likewise the
;;;; machine's: the values are only stored. BC2F/BC2T test CPCOND[2], which
;;;; is VPU-STAT bit 8 (VU1 busy) as PCSX2's COP2.cpp wires it.
;;;;
;;;; Field names are mipsgen's: in vdiv, vsqrt and vrsqrt the field called
;;;; fsf (bits 24..23) selects ft's lane (the manual's ftf) and bc (bits
;;;; 22..21) fs's lane (the manual's fsf); binutils' +7+M and +6+L.

(in-package :isa.mips)

;;; ---- registers ------------------------------------------------------------------

(defconstant +vu-status+ 16)
(defconstant +vu-mac+ 17)
(defconstant +vu-clip+ 18)
(defconstant +vu-r+ 20)
(defconstant +vu-i+ 21)
(defconstant +vu-q+ 22)
(defconstant +vu-tpc+ 26)
(defconstant +vu-cmsar0+ 27)
(defconstant +vu-stat+ 29)
(defconstant +vu0-mem+ #x11004000)

;; lane L (0 x .. 3 w) of vf R; vf0 is (0, 0, 0, 1.0)
(defmacro vf (r l)
  `(if (= ,r 0) (if (= ,l 3) #x3F800000 0) (aref (mips-vf cpu) (+ (* 4 ,r) ,l))))
(defmacro set-vf (r l v)
  `(unless (= ,r 0) (setf (aref (mips-vf cpu) (+ (* 4 ,r) ,l)) (wrap 32 ,v))))
(defmacro vacc (l) `(aref (mips-vacc cpu) ,l))
(defmacro vc2 (n) `(aref (mips-cop2c cpu) ,n))
;; vi N, 16 bits; vi0 is 0
(defmacro vi (n) `(if (= ,n 0) 0 (bit-field (vc2 ,n) 0 16)))
(defmacro set-vi (n v) `(unless (= ,n 0) (setf (vc2 ,n) (wrap 16 ,v))))
;; is lane L in the dest mask (bit 3 x .. bit 0 w)?
(defmacro dest-p (l) `(= (bit-at dest ,(- 3 l)) 1))

;; the address in guest memory of lane L of VU0 data memory quadword Q
(defmacro vu0-addr (q l) `(+ +vu0-mem+ (* 16 (wrap 8 ,q)) ,(* 4 l)))

;;; ---- flags ----------------------------------------------------------------------

;; the MAC bits of lane L for the eefloat result R (with its flags)
(defmacro vu-lane-mac (r l)
  (let ((sh (- 3 l)))
    `(logior (ash (b2i (= (bit-field ,r 0 31) 0)) ,sh) (ash (bit-at ,r 31) ,(+ 4 sh))
             (ash (bit-at ,r 33) ,(+ 8 sh)) (ash (bit-at ,r 32) ,(+ 12 sh)))))

(defun vu0-set-mac (cpu mac)
  "MAC <- MAC; Status Z S U O from it, and their sticky bits"
  (declare (type mips cpu) (type (unsigned-byte 16) mac))
  (let ((new (logior (b2i (/= (logand mac #xF) 0)) (ash (b2i (/= (logand mac #xF0) 0)) 1)
                     (ash (b2i (/= (logand mac #xF00) 0)) 2) (ash (b2i (/= (logand mac #xF000) 0)) 3))))
    (setf (vc2 +vu-mac+) mac
          (vc2 +vu-status+) (logior (logand (vc2 +vu-status+) #xFF0) new (ash new 6)))))

(defun vu0-set-fdiv (cpu flags)
  "Status I and D from eefloat FLAGS (EF-I, EF-D), and their sticky bits"
  (declare (type mips cpu) (type (unsigned-byte 4) flags))
  (let ((new (logior (ash (bit-at flags 3) 4) (ash (bit-at flags 2) 5))))
    (setf (vc2 +vu-status+) (logior (logand (vc2 +vu-status+) #xFCF) new (ash new 6)))))

;; ACC +- a * b, the product truncated first, the sum by the adder (as
;; the FPU's, fpu.lisp; a product that overflowed is +-MAX and ACC is
;; added to it, unlike the FPU's)
(defmacro vu-madd (acc a b sub)
  `(let* ((p (ee-fmul ,a ,b))
          (r (ee-sum ,acc (wrap 32 ,(if sub '(ee-fneg (wrap 32 p)) 'p)))))
     (logior r (logand p #xF00000000))))

;;; ---- the FMAC instructions ([VUUM] ADD SUB MUL MADD MSUB, with bc/i/q and ACC forms)
;;; (vu-fmac kind op src): every lane L of the dest mask gets (op fs.L src),
;;; src being ft.L, ft's lane K (the bc forms: vaddx is ft.x), I or Q; kind
;;; :fd writes fd, :acc ACC. All lanes are read before any is written.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-src (src l)
    (case src
      (:ft `(vf ft ,l))
      (:i '(vc2 +vu-i+))
      (:q '(vc2 +vu-q+))
      (t `(vf ft ,src))))

  (defun vu-op-form (op a b l)
    (ecase op
      (add `(ee-sum ,a ,b))
      (sub `(ee-diff ,a ,b))
      (mul `(ee-fmul ,a ,b))
      (madd `(vu-madd (vacc ,l) ,a ,b nil))
      (msub `(vu-madd (vacc ,l) ,a ,b t)))))

(defmacro vu-fmac (kind op src)
  (let ((rs (loop for l below 4 collect (intern (format nil "R~D" l)))))
    `(let ,(loop for l below 4 for r in rs collect `(,r ,(vu-op-form op `(vf fs ,l) (vu-src src l) l)))
       ,@(loop for l below 4 for r in rs
               collect `(when (dest-p ,l)
                          ,(if (eq kind :acc) `(setf (vacc ,l) (wrap 32 ,r)) `(set-vf fd ,l ,r))))
       (vu0-set-mac cpu (logior ,@(loop for l below 4 for r in rs
                                        collect `(if (dest-p ,l) (vu-lane-mac ,r ,l) 0)))))))

;; (vu-fmac-family vadd add): vadd vaddi vaddq vaddx..w, vadda vaddai vaddaq vaddax..w
(defmacro vu-fmac-family (base op docname)
  (flet ((name (suffix) (intern (format nil "~A~A" (symbol-name base) suffix) :isa.mips)))
    `(progn
       ,@(loop for (suffix kind src what) in
               '(("" :fd :ft "") ("I" :fd :i " by I") ("Q" :fd :q " by Q")
                 ("X" :fd 0 " by ft.x") ("Y" :fd 1 " by ft.y") ("Z" :fd 2 " by ft.z") ("W" :fd 3 " by ft.w")
                 ("A" :acc :ft " to ACC") ("AI" :acc :i " by I to ACC") ("AQ" :acc :q " by Q to ACC")
                 ("AX" :acc 0 " by ft.x to ACC") ("AY" :acc 1 " by ft.y to ACC")
                 ("AZ" :acc 2 " by ft.z to ACC") ("AW" :acc 3 " by ft.w to ACC"))
               collect `(defmips ,(name suffix)
                          (:asm ,(string-downcase (symbol-name (name suffix)))
                                dest ,@(if (eq kind :fd) '(fd) nil) fs ,@(if (member src '(:i :q)) nil '(ft)))
                          (:doc ,(format nil "VU0 ~A~A" docname what))
                          (vu-fmac ,kind ,op ,src))))))

(vu-fmac-family vadd add "Add")
(vu-fmac-family vsub sub "Subtract")
(vu-fmac-family vmul mul "Multiply")
(vu-fmac-family vmadd madd "Multiply-Add")
(vu-fmac-family vmsub msub "Multiply-Subtract")

;; OPMULA: "ACC.x <- fs.y * ft.z, ACC.y <- fs.z * ft.x, ACC.z <- fs.x * ft.y"
;; (the first half of a cross product; w untouched, its MAC bits cleared)
(defmips vopmula.xyz (:asm "vopmula.xyz" fs ft) (:doc "VU0 Outer Product Multiply to ACC")
  (let ((r0 (ee-fmul (vf fs 1) (vf ft 2))) (r1 (ee-fmul (vf fs 2) (vf ft 0))) (r2 (ee-fmul (vf fs 0) (vf ft 1))))
    (setf (vacc 0) (wrap 32 r0) (vacc 1) (wrap 32 r1) (vacc 2) (wrap 32 r2))
    (vu0-set-mac cpu (logior (vu-lane-mac r0 0) (vu-lane-mac r1 1) (vu-lane-mac r2 2)))))

;; OPMSUB: "fd.x <- ACC.x - fs.y * ft.z, fd.y <- ACC.y - fs.z * ft.x, fd.z <- ACC.z - fs.x * ft.y"
(defmips vopmsub.xyz (:asm "vopmsub.xyz" fd fs ft) (:doc "VU0 Outer Product Multiply-Subtract")
  (let ((r0 (vu-madd (vacc 0) (vf fs 1) (vf ft 2) t))
        (r1 (vu-madd (vacc 1) (vf fs 2) (vf ft 0) t))
        (r2 (vu-madd (vacc 2) (vf fs 0) (vf ft 1) t)))
    (set-vf fd 0 r0) (set-vf fd 1 r1) (set-vf fd 2 r2)
    (vu0-set-mac cpu (logior (vu-lane-mac r0 0) (vu-lane-mac r1 1) (vu-lane-mac r2 2)))))

;;; ---- lane-wise without flags (MAX MINI ABS MOVE MR32 FTOI ITOF) ---------------------------

;; DEST lanes of register TO <- FORM, with L bound to the lane number; all
;; lanes read before any is written
(defmacro vu-lanes (to form)
  (let ((rs (loop for l below 4 collect (intern (format nil "R~D" l)))))
    `(let ,(loop for l below 4 for r in rs collect `(,r ,(subst l 'l form)))
       ,@(loop for l below 4 for r in rs collect `(when (dest-p ,l) (set-vf ,to ,l ,r))))))

(defmacro vu-minmax-family (base fn docname)
  (flet ((name (suffix) (intern (format nil "~A~A" (symbol-name base) suffix) :isa.mips)))
    `(progn
       ,@(loop for (suffix src) in '(("" :ft) ("I" :i) ("X" 0) ("Y" 1) ("Z" 2) ("W" 3))
               collect `(defmips ,(name suffix)
                          (:asm ,(string-downcase (symbol-name (name suffix)))
                                dest fd fs ,@(if (eq src :i) nil '(ft)))
                          (:doc ,(format nil "VU0 ~A" docname))
                          (vu-lanes fd (,fn (vf fs l) ,(vu-src src 'l))))))))

;; MAX, MINI: compared as the FPU's max.s and min.s (sign and magnitude)
(vu-minmax-family vmax ee-fmax "Maximum")
(vu-minmax-family vmini ee-fmin "Minimum")

(defmips vabs (:asm "vabs" dest ft fs) (:doc "VU0 Absolute")
  (vu-lanes ft (logand (vf fs l) #x7FFFFFFF)))
(defmips vmove (:asm "vmove" dest ft fs) (:doc "VU0 Move Floating-Point Registers")
  (vu-lanes ft (vf fs l)))
;; MR32: "ft.x <- fs.y, ft.y <- fs.z, ft.z <- fs.w, ft.w <- fs.x"
(defmips vmr32 (:asm "vmr32" dest ft fs) (:doc "VU0 Move and Rotate per Word")
  (vu-lanes ft (vf fs (wrap 2 (+ l 1)))))

;; FTOIn, ITOFn: eefloat.lisp's EE-FTOI, EE-ITOF
(defmacro vu-cvt-family (base fn docname)
  `(progn
     ,@(loop for n in '(0 4 12 15)
             collect (let ((name (intern (format nil "~A~D" (symbol-name base) n) :isa.mips)))
                       `(defmips ,name (:asm ,(string-downcase (symbol-name name)) dest ft fs)
                          (:doc ,(format nil "VU0 ~A ~D" docname n))
                          (vu-lanes ft (,fn (vf fs l) ,n)))))))

(vu-cvt-family vftoi ee-ftoi "Float to Integer Fixed Point")
(vu-cvt-family vitof ee-itof "Integer to Float Fixed Point")

;;; ---- clipping ([VUUM] CLIP) --------------------------------------------------------
;;; "the clipping flag shifts left 6 bits and its low 6 bits judge fs.xyz
;;; against +-|ft.w|": +x, -x, +y, -y, +z, -z (bit 0 x > |w| ... bit 5 z <
;;; -|w|), 24 bits kept

(defmips vclipw.xyz (:asm "vclipw.xyz" fs ft) (:doc "VU0 Clipping Judgment")
  (let ((w (logand (vf ft 3) #x7FFFFFFF)) (x (vf fs 0)) (y (vf fs 1)) (z (vf fs 2)))
    (setf (vc2 +vu-clip+)
          (wrap 24 (logior (ash (vc2 +vu-clip+) 6)
                           (ee-flt w x) (ash (ee-flt x (ee-fneg w)) 1)
                           (ash (ee-flt w y) 2) (ash (ee-flt y (ee-fneg w)) 3)
                           (ash (ee-flt w z) 4) (ash (ee-flt z (ee-fneg w)) 5))))))

;;; ---- FDIV: DIV SQRT RSQRT WAITQ ------------------------------------------------------

;; DIV: "Q <- fs.fsf / ft.ftf"; x/0 is +-MAX with D, 0/0 +-MAX with I
(defmips vdiv (:asm "vdiv" fs bc ft fsf) (:doc "VU0 Divide")
  (let ((r (ee-fdiv (vf fs bc) (vf ft fsf))))
    (setf (vc2 +vu-q+) (wrap 32 r))
    (vu0-set-fdiv cpu (bit-field r 32 4))))

;; SQRT: "Q <- sqrt(ft.ftf)", of the magnitude with I when negative; +0
;; for a zero of either sign (eefloat.lisp, EE-FSQRT-POS)
;; VSQRT reads ft's lane only: the R5900 decodes COP2 macro instructions by
;; their low 11 bits (PCSX2's COP2 special2 table [PCSX2] (pcsx2/COP2.cpp,
;; VU0.cpp at commit 2d5faa6), as the VU's own lower table, pcsx2/VUops.cpp
;; LowerOP_T3_01); binutils' encoding requires bits 22-21 = 01 and fs = 0,
;; which compiled code does not always set (Vib-Ripple's has 00 there).
(defmipsenc vsqrt "0100101 fsf:2 .. ft:5 ..... 01110111101" :in (:r5900)
  :args "+q,+7+M" :pinfo (:cp))

(defmips vsqrt (:asm "vsqrt" ft fsf) (:doc "VU0 Square Root")
  (let ((r (ee-fsqrt-pos (vf ft fsf))))
    (setf (vc2 +vu-q+) (wrap 32 r))
    (vu0-set-fdiv cpu (bit-field r 32 4))))

;; RSQRT: "Q <- fs.fsf / sqrt(ft.ftf)"; ft = 0: +-MAX (the signs' xor) with
;; D, or 0 / 0 a zero of that sign with D and I (PCSX2 _vuRSQRT); ft < 0:
;; of its magnitude with I
(defmips vrsqrt (:asm "vrsqrt" fs bc ft fsf) (:doc "VU0 Reciprocal Square Root")
  (let* ((a (vf fs bc)) (b (vf ft fsf)) (s (logxor (ef-sign a) (ef-sign b)))
         (r (cond ((/= (ef-mant b) 0) (ee-frsqrt a b))
                  ((= (ef-mant a) 0) (logior (ash s 31) (ash (logior +ef-d+ +ef-i+) 32)))
                  (t (logior (ash s 31) +ee-max+ (ash +ef-d+ 32))))))
    (setf (vc2 +vu-q+) (wrap 32 r))
    (vu0-set-fdiv cpu (bit-field r 32 4))))

;; WAITQ: wait for Q; in macro mode Q is ready at once
(defmips vwaitq (:asm "vwaitq") (:doc "VU0 Wait Q Operation End")
  nil)
(defmips vnop (:asm "vnop") (:doc "VU0 No Operation")
  nil)

;;; ---- the integer unit ([VUUM] IADD ISUB IADDI IAND IOR MFIR MTIR) ----------------------

(defmips viadd (:asm "viadd" id is it) (:doc "VU0 Integer Add")
  (set-vi id (+ (vi is) (vi it))))
(defmips visub (:asm "visub" id is it) (:doc "VU0 Integer Subtract")
  (set-vi id (- (vi is) (vi it))))
;; IADDI: "it <- is + imm5", imm5 signed
(defmips viaddi (:asm "viaddi" it is sa) (:doc "VU0 Integer Add Immediate")
  (set-vi it (+ (vi is) (sext 5 sa))))
(defmips viand (:asm "viand" id is it) (:doc "VU0 Integer And")
  (set-vi id (logand (vi is) (vi it))))
(defmips vior (:asm "vior" id is it) (:doc "VU0 Integer Or")
  (set-vi id (logior (vi is) (vi it))))

;; MFIR: "ft <- sign_extend(is)" in the dest lanes, as integers
(defmips vmfir (:asm "vmfir" dest ft is) (:doc "VU0 Move from Integer Register")
  (vu-lanes ft (wrap 32 (sext 16 (vi is)))))
;; MTIR: "it <- fs.fsf15..0"
(defmips vmtir (:asm "vmtir" it fs bc) (:doc "VU0 Move to Integer Register")
  (set-vi it (vf fs bc)))

;;; ---- VU0 data memory ([VUUM] LQI LQD SQI SQD ILWR ISWR) -------------------------------

;; LQI: "ft <- VuMem(is); is <- is + 1" (vi0 not incremented)
(defmips vlqi (:asm "vlqi" dest ft is) (:doc "VU0 Load Quadword with Post-Increment")
  (let ((q (vi is)))
    (vu-lanes ft (mem 32 (vu0-addr q l)))
    (set-vi is (+ q 1))))
;; LQD: "is <- is - 1; ft <- VuMem(is)"
(defmips vlqd (:asm "vlqd" dest ft is) (:doc "VU0 Load Quadword with Pre-Decrement")
  (let ((q (if (= is 0) 0 (wrap 16 (- (vi is) 1)))))
    (set-vi is q)
    (vu-lanes ft (mem 32 (vu0-addr q l)))))

;; SQI: "VuMem(it) <- fs; it <- it + 1"; SQD: "it <- it - 1; VuMem(it) <- fs"
(defmacro vu-store-lanes (q)
  `(progn ,@(loop for l below 4
                  collect `(when (dest-p ,l) (set-mem 32 (vu0-addr ,q ,l) (vf fs ,l))))))
(defmips vsqi (:asm "vsqi" dest fs it) (:doc "VU0 Store Quadword with Post-Increment")
  (let ((q (vi it)))
    (vu-store-lanes q)
    (set-vi it (+ q 1))))
(defmips vsqd (:asm "vsqd" dest fs it) (:doc "VU0 Store Quadword with Pre-Decrement")
  (let ((q (if (= it 0) 0 (wrap 16 (- (vi it) 1)))))
    (set-vi it q)
    (vu-store-lanes q)))

;; ILWR.f: "it <- VuMem(is).f15..0"; ISWR.f: "VuMem(is).f <- 0^16 || it"
(defmacro vu-ilwr (l) `(set-vi it (mem 32 (vu0-addr (vi is) ,l))))
(defmacro vu-iswr (l) `(set-mem 32 (vu0-addr (vi is) ,l) (vi it)))
(defmips vilwr.x (:asm "vilwr.x" it is) (:doc "VU0 Integer Load Word Register x") (vu-ilwr 0))
(defmips vilwr.y (:asm "vilwr.y" it is) (:doc "VU0 Integer Load Word Register y") (vu-ilwr 1))
(defmips vilwr.z (:asm "vilwr.z" it is) (:doc "VU0 Integer Load Word Register z") (vu-ilwr 2))
(defmips vilwr.w (:asm "vilwr.w" it is) (:doc "VU0 Integer Load Word Register w") (vu-ilwr 3))
(defmips viswr.x (:asm "viswr.x" it is) (:doc "VU0 Integer Store Word Register x") (vu-iswr 0))
(defmips viswr.y (:asm "viswr.y" it is) (:doc "VU0 Integer Store Word Register y") (vu-iswr 1))
(defmips viswr.z (:asm "viswr.z" it is) (:doc "VU0 Integer Store Word Register z") (vu-iswr 2))
(defmips viswr.w (:asm "viswr.w" it is) (:doc "VU0 Integer Store Word Register w") (vu-iswr 3))

;;; ---- the random number unit ([VUUM] RINIT RGET RNEXT RXOR) -----------------------------
;;; R is 23 bits, kept as the single 1.R (#x3F800000 | R) that RGET reads.
;;; RNEXT steps R's 23-bit LFSR: shift left one, bit 0 <- bit 4 xor bit 22
;;; of the old R (PCSX2 AdvanceLFSR).

(defmips vrinit (:asm "vrinit" fs bc) (:doc "VU0 Random-Unit Init R Register")
  (setf (vc2 +vu-r+) (logior #x3F800000 (bit-field (vf fs bc) 0 23))))
(defmips vrxor (:asm "vrxor" fs bc) (:doc "VU0 Random-Unit XOR R Register")
  (setf (vc2 +vu-r+) (logior #x3F800000 (bit-field (logxor (vc2 +vu-r+) (vf fs bc)) 0 23))))
(defmips vrget (:asm "vrget" dest ft) (:doc "VU0 Random-Unit Get R Register")
  (vu-lanes ft (vc2 +vu-r+)))
(defmips vrnext (:asm "vrnext" dest ft) (:doc "VU0 Random-Unit Next M-Series")
  (let ((r (vc2 +vu-r+)))
    (setf (vc2 +vu-r+) (logior #x3F800000 (bit-field (logior (ash r 1) (logxor (bit-at r 4) (bit-at r 22))) 0 23)))
    (vu-lanes ft (vc2 +vu-r+))))

;;; ---- micro subroutines ([VUUM] VCALLMS VCALLMSR): recorded, not run (header) --------

(defmips vcallms (:asm "vcallms" imm15) (:doc "VU0 Start Micro Subroutine")
  (setf (vc2 +vu-tpc+) imm15
        (vc2 +vu-stat+) (logior (vc2 +vu-stat+) 1)))
(defmips vcallmsr (:asm "vcallmsr" is) (:doc "VU0 Start Micro Subroutine by Register")
  (setf (vc2 +vu-tpc+) (bit-field (vc2 +vu-cmsar0+) 0 16)
        (vc2 +vu-stat+) (logior (vc2 +vu-stat+) 1)))

;;; ---- moves between the EE and VU0 ([EECORE] QMFC2 QMTC2 CFC2 CTC2 LQC2 SQC2) ---------
;;; the .i forms interlock with a running micro program; with none running
;;; (this file runs none) they are the plain moves

;; vf R as a 128-bit value, lanes x y z w from the least significant (lane-le)
(defmacro vfq (r) `(vlanes-le 32 4 (l) (vf ,r l)))
(defmacro set-vfq (r v)
  `(let ((x ,v))
     ,@(loop for l below 4 collect `(set-vf ,r ,l (lane-le 32 x ,l)))))

(defmacro qmfc2-body () '(set-gprq rt (vfq fs)))
(defmacro qmtc2-body () '(set-vfq fs (gprq rt)))
(defmips qmfc2 (:asm "qmfc2" rt fs) (:doc "Move Quadword from VU0 Floating-Point Register") (qmfc2-body))
(defmips qmfc2.i (:asm "qmfc2.i" rt fs) (:doc "Move Quadword from VU0, Interlocked") (qmfc2-body))
(defmips qmtc2 (:asm "qmtc2" rt fs) (:doc "Move Quadword to VU0 Floating-Point Register") (qmtc2-body))
(defmips qmtc2.i (:asm "qmtc2.i" rt fs) (:doc "Move Quadword to VU0, Interlocked") (qmtc2-body))

;; CFC2: "rt <- sign_extend(the control register)"; R reads its 23 bits
;; (PCSX2 CFC2); vi registers their 16 bits zero-extended
(defmacro cfc2-body ()
  '(set-reg gpr rt (reg32 (cond ((= is 0) 0)
                            ((= is +vu-r+) (bit-field (vc2 +vu-r+) 0 23))
                            (t (vc2 is))))))
;; CTC2: vi0, MAC, TPC, VPU-STAT are read-only; vi1-15 16 bits; Status
;; keeps its flags and takes the sticky bits 11..6; Clipping 24 bits; R as
;; RINIT; FBRST keeps its bits 11, 10, 3, 2 (PCSX2 CTC2; the resets and
;; CMSAR1's VU1 start are the machine's)
(defmacro ctc2-body ()
  '(let ((v (wrap 32 (reg gpr rt))))
     (case is
       ((0 17 26 29) nil)
       (16 (setf (vc2 16) (logior (logand (vc2 16) #x3F) (logand v #xFC0))))
       (18 (setf (vc2 18) (wrap 24 v)))
       (20 (setf (vc2 20) (logior #x3F800000 (bit-field v 0 23))))
       (28 (setf (vc2 28) (logand v #x0C0C)))
       (t (setf (vc2 is) (if (< is 16) (wrap 16 v) v))))))
(defmips cfc2 (:only :r5900) (:asm "cfc2" rt is) (:doc "Move Control from VU0") (cfc2-body))
(defmips cfc2.i (:asm "cfc2.i" rt is) (:doc "Move Control from VU0, Interlocked") (cfc2-body))
(defmips ctc2 (:only :r5900) (:asm "ctc2" rt is) (:doc "Move Control to VU0") (ctc2-body))
(defmips ctc2.i (:asm "ctc2.i" rt is) (:doc "Move Control to VU0, Interlocked") (ctc2-body))

;; LQC2, SQC2: "vAddr <- sign_extend(offset) + GPR[base]", a quadword; the
;; low four address bits are ignored as for LQ (PCSX2's memRead128 aligns)
(defmips lqc2 (:asm "lqc2" ft (simm imm) rs) (:doc "Load Quadword to VU0")
  (set-vfq ft (mem 128 (logand (vaddr rs imm) #xFFFFFFF0))))
(defmips sqc2 (:asm "sqc2" ft (simm imm) rs) (:doc "Store Quadword from VU0")
  (set-mem 128 (logand (vaddr rs imm) #xFFFFFFF0) (vfq ft)))

;;; ---- BC2 ([EECORE] BC2F BC2T BC2FL BC2TL): CPCOND[2] = VPU-STAT bit 8 ----------------

(defmacro cpcond2 () `(bit-at (vc2 +vu-stat+) 8))
(defmips bc2f (:only :r5900) (:asm "bc2f" (b-rel offset)) (:doc "Branch on COP2 False")
  (when (= (cpcond2) 0) (branch-to (branch-target offset))))
(defmips bc2t (:only :r5900) (:asm "bc2t" (b-rel offset)) (:doc "Branch on COP2 True")
  (when (= (cpcond2) 1) (branch-to (branch-target offset))))
(defmips bc2fl (:only :r5900) (:asm "bc2fl" (b-rel offset)) (:doc "Branch on COP2 False Likely")
  (if (= (cpcond2) 0) (branch-to (branch-target offset)) (nullify)))
(defmips bc2tl (:only :r5900) (:asm "bc2tl" (b-rel offset)) (:doc "Branch on COP2 True Likely")
  (if (= (cpcond2) 1) (branch-to (branch-target offset)) (nullify)))
