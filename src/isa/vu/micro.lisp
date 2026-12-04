;;;; micro.lisp - the vector units' micro mode: upper (FMAC) and lower (integer, load/store, FDIV, EFU, branch) instructions as two ISAs, and the pair's execution.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [VUUM] ch. 4-9; decode tables as PCSX2's [PCSX2] (pcsx2/VUops.cpp,
;;;; v2.2.0: _UPPER_OPCODE, the FD_00..FD_11 tables, _LOWER_OPCODE,
;;;; LowerOP and the T3_00..T3_11 tables), checked in tests/isa/vu.
;;;;
;;;; A micro instruction is 64 bits: the lower word at the lower address,
;;;; the upper word above it. The upper word's bits 31-27 are I (the lower
;;;; word is a float for the I register, not an instruction), E (the program
;;;; ends after the next pair), M, D, T; the rest an FMAC instruction:
;;;; dest 24-21 (x y z w from bit 24 down), ft 20-16, fs 15-11, fd 10-6, op
;;;; 5-0 (bc 1-0 for the broadcast forms; ops 60-63 take bits 10-6 as a
;;;; second opcode). The lower word is a 7-bit opcode and its fields.
;;;; ISA VU-UPPER and VU-LOWER, 32 bits each, state VU.
;;;;
;;;; Arithmetic is the EE's single precision (src/isa/mips/eefloat.lisp,
;;;; shared with the R5900's FPU and VU0 macro mode: ISA.MIPS's EE-SUM,
;;;; EE-FMUL ...; this ISA needs ISA.MIPS loaded), flags as VU0's macro
;;;; mode sets them. Sums and differences are the adder's (one guard bit:
;;;; EE-SUM, EE-DIFF), the square root of a zero is +0 (EE-FSQRT-POS);
;;;; DIV, SQRT and RSQRT truncate (src/isa/mips/vu0.lisp's header says
;;;; which of the FPU's rules the VUs have and on which source). The pair: both read their operands before either
;;;; writes; when both write the same register the upper's result stays
;;;; [VUUM] "Micro Instruction Execution". Not modelled yet: the pipeline's
;;;; latencies (an FMAC result, the MAC/status/clip flags, Q and P are
;;;; seen at once here; on the hardware 4, 4, 7 and up to 54 cycles later),
;;;; and the EFU's own approximations (host floats, then the EE's rules).

(in-package :isa.vu)

(defisa vu-upper :width 32 :endian :little :state vu
  :doc "the PS2 vector units' upper (FMAC) instructions [VUUM]")
(defisa vu-lower :width 32 :endian :little :state vu
  :doc "the PS2 vector units' lower instructions [VUUM]")

;;; ---- registers, memory, flags ---------------------------------------------------------------

(defmacro vf (r l)
  `(if (= ,r 0) (if (= ,l 3) #x3F800000 0) (reg vf (+ (* 4 ,r) ,l))))
(defmacro set-vf (r l v)
  `(unless (= ,r 0) (set-reg vf (+ (* 4 ,r) ,l) (wrap 32 ,v))))
(defmacro vacc (l) `(reg acc ,l))
(defmacro set-vacc (l v) `(set-reg acc ,l (wrap 32 ,v)))
(defmacro vi (n) `(reg vi ,n))
(defmacro set-vi (n v) `(set-reg vi ,n (wrap 16 ,v)))
(defmacro dest-p (l) `(= (ldb (byte 1 ,(- 3 l)) dest) 1))
(defmacro lane-of (sel) `(ldb (byte 2 0) ,sel))

;; data memory: word L of quadword Q
(defmacro dmem-addr (q l) `(+ (vu-data-base cpu) (logand (+ (* 16 ,q) (* 4 ,l)) (vu-data-mask cpu))))
(defmacro dmem (q l) `(mem 32 (dmem-addr ,q ,l)))
(defmacro set-dmem (q l v) `(set-mem 32 (dmem-addr ,q ,l) (wrap 32 ,v)))

(defmacro lane-mac (r l)
  (let ((sh (- 3 l)))
    `(logior (ash (b2i (= (ldb (byte 31 0) ,r) 0)) ,sh) (ash (ldb (byte 1 31) ,r) ,(+ 4 sh))
             (ash (ldb (byte 1 33) ,r) ,(+ 8 sh)) (ash (ldb (byte 1 32) ,r) ,(+ 12 sh)))))

;; MAC <- MAC (16 bits); status Z S U O from it, and their sticky copies
(defmacro vu-set-mac (mac)
  (let ((m (gensym "MAC")) (z (gensym "Z")) (s (gensym "S")) (u (gensym "U")) (o (gensym "O")))
    `(let* ((,m ,mac)
            (,z (b2i (/= (ldb (byte 4 0) ,m) 0))) (,s (b2i (/= (ldb (byte 4 4) ,m) 0)))
            (,u (b2i (/= (ldb (byte 4 8) ,m) 0))) (,o (b2i (/= (ldb (byte 4 12) ,m) 0))))
       (set-reg mac ,m)
       (set-reg-fields status z ,z s ,s u ,u o ,o
                       zs (logior (reg-field status zs) ,z) ss (logior (reg-field status ss) ,s)
                       us (logior (reg-field status us) ,u) os (logior (reg-field status os) ,o)))))

;; status I and D from eefloat FLAGS (its bits 3 and 2), and their sticky copies
(defmacro vu-set-fdiv (flags)
  (let ((f (gensym "FLAGS")) (i (gensym "I")) (d (gensym "D")))
    `(let* ((,f ,flags) (,i (ldb (byte 1 3) ,f)) (,d (ldb (byte 1 2) ,f)))
       (set-reg-fields status i ,i d ,d is (logior (reg-field status is) ,i) ds (logior (reg-field status ds) ,d)))))

;; ACC +- a * b, the product truncated first, the sum by the adder
(defmacro vu-madd (acc a b sub)
  `(let* ((p (isa.mips::ee-fmul ,a ,b))
          (r (isa.mips::ee-sum ,acc (wrap 32 ,(if sub '(isa.mips::ee-fneg (wrap 32 p)) 'p)))))
     (logior r (logand p #xF00000000))))

;;; ---- upper: the FMAC families -------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vu-src (src l)
    (case src
      (:ft `(vf ft ,l))
      (:i '(reg i))
      (:q '(reg q))
      (:bc '(vf ft (lane-of bc)))
      (t (error "vu-src ~S" src))))
  (defun vu-op-form (op a b l)
    (ecase op
      (add `(isa.mips::ee-sum ,a ,b))
      (sub `(isa.mips::ee-diff ,a ,b))
      (mul `(isa.mips::ee-fmul ,a ,b))
      (madd `(vu-madd (vacc ,l) ,a ,b nil))
      (msub `(vu-madd (vacc ,l) ,a ,b t)))))

(defmacro vu-fmac (kind op src)
  (let ((rs (loop for l below 4 collect (intern (format nil "R~D" l) :isa.vu))))
    `(let ,(loop for l below 4 for r in rs collect `(,r ,(vu-op-form op `(vf fs ,l) (vu-src src l) l)))
       ,@(loop for l below 4 for r in rs
               collect `(when (dest-p ,l)
                          ,(if (eq kind :acc) `(set-vacc ,l ,r) `(set-vf fd ,l ,r))))
       (vu-set-mac (logior ,@(loop for l below 4 for r in rs
                                       collect `(if (dest-p ,l) (lane-mac ,r ,l) 0)))))))

(defmacro vu-lanes (to form)
  (let ((rs (loop for l below 4 collect (intern (format nil "R~D" l) :isa.vu))))
    `(let ,(loop for l below 4 for r in rs collect `(,r ,(subst l 'l form)))
       ,@(loop for l below 4 for r in rs collect `(when (dest-p ,l) (set-vf ,to ,l ,r))))))

;; (defupper name "op bits" kind op src): fd forms "..... dest ft fs fd op", ACC forms with fd 0-7 + 1111
(defmacro defupper (name enc &rest body)
  `(definsn vu-upper ,name ,(concatenate 'string "....... dest:4 ft:5 fs:5 " enc) ,@body))

(defupper addbc "fd:5 0000 bc:2" (:asm "add" dest fd fs ft bc) (vu-fmac :fd add :bc))
(defupper subbc "fd:5 0001 bc:2" (:asm "sub" dest fd fs ft bc) (vu-fmac :fd sub :bc))
(defupper maddbc "fd:5 0010 bc:2" (:asm "madd" dest fd fs ft bc) (vu-fmac :fd madd :bc))
(defupper msubbc "fd:5 0011 bc:2" (:asm "msub" dest fd fs ft bc) (vu-fmac :fd msub :bc))
(defupper maxbc "fd:5 0100 bc:2" (:asm "max" dest fd fs ft bc)
  (vu-lanes fd (isa.mips::ee-fmax (vf fs l) (vf ft (lane-of bc)))))
(defupper minibc "fd:5 0101 bc:2" (:asm "mini" dest fd fs ft bc)
  (vu-lanes fd (isa.mips::ee-fmin (vf fs l) (vf ft (lane-of bc)))))
(defupper mulbc "fd:5 0110 bc:2" (:asm "mul" dest fd fs ft bc) (vu-fmac :fd mul :bc))
(defupper mulq "fd:5 011100" (:asm "mulq" dest fd fs) (vu-fmac :fd mul :q))
(defupper maxi "fd:5 011101" (:asm "maxi" dest fd fs) (vu-lanes fd (isa.mips::ee-fmax (vf fs l) (reg i))))
(defupper muli "fd:5 011110" (:asm "muli" dest fd fs) (vu-fmac :fd mul :i))
(defupper minii "fd:5 011111" (:asm "minii" dest fd fs) (vu-lanes fd (isa.mips::ee-fmin (vf fs l) (reg i))))
(defupper addq "fd:5 100000" (:asm "addq" dest fd fs) (vu-fmac :fd add :q))
(defupper maddq "fd:5 100001" (:asm "maddq" dest fd fs) (vu-fmac :fd madd :q))
(defupper addi "fd:5 100010" (:asm "addi" dest fd fs) (vu-fmac :fd add :i))
(defupper maddi "fd:5 100011" (:asm "maddi" dest fd fs) (vu-fmac :fd madd :i))
(defupper subq "fd:5 100100" (:asm "subq" dest fd fs) (vu-fmac :fd sub :q))
(defupper msubq "fd:5 100101" (:asm "msubq" dest fd fs) (vu-fmac :fd msub :q))
(defupper subi "fd:5 100110" (:asm "subi" dest fd fs) (vu-fmac :fd sub :i))
(defupper msubi "fd:5 100111" (:asm "msubi" dest fd fs) (vu-fmac :fd msub :i))
(defupper add "fd:5 101000" (:asm "add" dest fd fs ft) (vu-fmac :fd add :ft))
(defupper madd "fd:5 101001" (:asm "madd" dest fd fs ft) (vu-fmac :fd madd :ft))
(defupper mul "fd:5 101010" (:asm "mul" dest fd fs ft) (vu-fmac :fd mul :ft))
(defupper max "fd:5 101011" (:asm "max" dest fd fs ft) (vu-lanes fd (isa.mips::ee-fmax (vf fs l) (vf ft l))))
(defupper sub "fd:5 101100" (:asm "sub" dest fd fs ft) (vu-fmac :fd sub :ft))
(defupper msub "fd:5 101101" (:asm "msub" dest fd fs ft) (vu-fmac :fd msub :ft))
(defupper opmsub "fd:5 101110" (:asm "opmsub" fd fs ft)
  ;; fd.x <- ACC.x - fs.y ft.z, fd.y <- ACC.y - fs.z ft.x, fd.z <- ACC.z - fs.x ft.y
  (let ((r0 (vu-madd (vacc 0) (vf fs 1) (vf ft 2) t)) (r1 (vu-madd (vacc 1) (vf fs 2) (vf ft 0) t))
        (r2 (vu-madd (vacc 2) (vf fs 0) (vf ft 1) t)))
    (set-vf fd 0 r0) (set-vf fd 1 r1) (set-vf fd 2 r2)
    (vu-set-mac (logior (lane-mac r0 0) (lane-mac r1 1) (lane-mac r2 2)))))
(defupper mini "fd:5 101111" (:asm "mini" dest fd fs ft) (vu-lanes fd (isa.mips::ee-fmin (vf fs l) (vf ft l))))

;; the second table (op 1111xx, bits 10-6)
(defupper addabc "00000 1111 bc:2" (:asm "adda" dest fs ft bc) (vu-fmac :acc add :bc))
(defupper subabc "00001 1111 bc:2" (:asm "suba" dest fs ft bc) (vu-fmac :acc sub :bc))
(defupper maddabc "00010 1111 bc:2" (:asm "madda" dest fs ft bc) (vu-fmac :acc madd :bc))
(defupper msubabc "00011 1111 bc:2" (:asm "msuba" dest fs ft bc) (vu-fmac :acc msub :bc))
;; ITOF: fixed point with 0, 4, 12 or 15 fraction bits to float; FTOI: back, truncated, saturated
(defupper itof "00100 1111 n:2" (:asm "itof" dest ft fs n)
  (vu-lanes ft (isa.mips::ee-itof (vf fs l) (case n (0 0) (1 4) (2 12) (t 15)))))
(defupper ftoi "00101 1111 n:2" (:asm "ftoi" dest ft fs n)
  (vu-lanes ft (isa.mips::ee-ftoi (vf fs l) (case n (0 0) (1 4) (2 12) (t 15)))))
(defupper mulabc "00110 1111 bc:2" (:asm "mula" dest fs ft bc) (vu-fmac :acc mul :bc))
(defupper mulaq "00111 111100" (:asm "mulaq" dest fs) (vu-fmac :acc mul :q))
(defupper abs "00111 111101" (:asm "abs" dest ft fs) (vu-lanes ft (logand (vf fs l) #x7FFFFFFF)))
(defupper mulai "00111 111110" (:asm "mulai" dest fs) (vu-fmac :acc mul :i))
;; CLIP: the clip flags shift up 6; +x > |w.ft| bit 0, -x < -|w| bit 1, y 2-3, z 4-5
(defupper clip "00111 111111" (:asm "clip" fs ft)
  (let* ((w (logand (vf ft 3) #x7FFFFFFF)) (nw (isa.mips::ee-fneg w))
         (flags (logior (isa.mips::ee-flt w (vf fs 0)) (ash (isa.mips::ee-flt (vf fs 0) nw) 1)
                        (ash (isa.mips::ee-flt w (vf fs 1)) 2) (ash (isa.mips::ee-flt (vf fs 1) nw) 3)
                        (ash (isa.mips::ee-flt w (vf fs 2)) 4) (ash (isa.mips::ee-flt (vf fs 2) nw) 5))))
    (set-reg clip (logand (logior (ash (reg clip) 6) flags) #xFFFFFF))))
(defupper addaq "01000 111100" (:asm "addaq" dest fs) (vu-fmac :acc add :q))
(defupper maddaq "01000 111101" (:asm "maddaq" dest fs) (vu-fmac :acc madd :q))
(defupper addai "01000 111110" (:asm "addai" dest fs) (vu-fmac :acc add :i))
(defupper maddai "01000 111111" (:asm "maddai" dest fs) (vu-fmac :acc madd :i))
(defupper subaq "01001 111100" (:asm "subaq" dest fs) (vu-fmac :acc sub :q))
(defupper msubaq "01001 111101" (:asm "msubaq" dest fs) (vu-fmac :acc msub :q))
(defupper subai "01001 111110" (:asm "subai" dest fs) (vu-fmac :acc sub :i))
(defupper msubai "01001 111111" (:asm "msubai" dest fs) (vu-fmac :acc msub :i))
(defupper adda "01010 111100" (:asm "adda" dest fs ft) (vu-fmac :acc add :ft))
(defupper madda "01010 111101" (:asm "madda" dest fs ft) (vu-fmac :acc madd :ft))
(defupper mula "01010 111110" (:asm "mula" dest fs ft) (vu-fmac :acc mul :ft))
(defupper suba "01011 111100" (:asm "suba" dest fs ft) (vu-fmac :acc sub :ft))
(defupper msuba "01011 111101" (:asm "msuba" dest fs ft) (vu-fmac :acc msub :ft))
;; OPMULA: ACC.x <- fs.y ft.z, ACC.y <- fs.z ft.x, ACC.z <- fs.x ft.y
(defupper opmula "01011 111110" (:asm "opmula" fs ft)
  (let ((r0 (isa.mips::ee-fmul (vf fs 1) (vf ft 2))) (r1 (isa.mips::ee-fmul (vf fs 2) (vf ft 0)))
        (r2 (isa.mips::ee-fmul (vf fs 0) (vf ft 1))))
    (set-vacc 0 r0) (set-vacc 1 r1) (set-vacc 2 r2)
    (vu-set-mac (logior (lane-mac r0 0) (lane-mac r1 1) (lane-mac r2 2)))))
(defupper nop "01011 111111" (:asm "nop"))

(defun vu-upper-illegal (cpu insn)
  (declare (type vu cpu) (type (unsigned-byte 32) insn) (ignore cpu insn))
  nil)
(define-executor vu-upper-execute vu-upper :illegal vu-upper-illegal)
(define-decoder vu-decode-upper vu-upper)

;;; ---- lower ----------------------------------------------------------------------------------

(defmacro deflower (name enc &rest body)
  `(definsn vu-lower ,name ,enc ,@body))

(defmacro imm11 () '(sext 11 imm))
(defmacro branch-rel () '(pc-rel (* 8 (imm11))))

(deflower lq "0000000 dest:4 ft:5 is:5 imm:11" (:asm "lq" dest ft imm is)
  (let ((q (wrap 16 (+ (vi is) (imm11))))) (vu-lanes ft (dmem q l))))
(deflower sq "0000001 dest:4 it:5 fs:5 imm:11" (:asm "sq" dest fs imm it)
  (let ((q (wrap 16 (+ (vi it) (imm11)))))
    (dotimes (l 4) (when (= (ldb (byte 1 (- 3 l)) dest) 1) (set-dmem q l (vf fs l))))))
(deflower ilw "0000100 dest:4 it:5 is:5 imm:11" (:asm "ilw" dest it imm is)
  (let ((q (wrap 16 (+ (vi is) (imm11)))))
    (set-vi it (ldb (byte 16 0) (dmem q (cond ((dest-p 0) 0) ((dest-p 1) 1) ((dest-p 2) 2) (t 3)))))))
(deflower isw "0000101 dest:4 it:5 is:5 imm:11" (:asm "isw" dest it imm is)
  (let ((q (wrap 16 (+ (vi is) (imm11)))))
    (dotimes (l 4) (when (= (ldb (byte 1 (- 3 l)) dest) 1) (set-dmem q l (vi it))))))
(deflower iaddiu "0001000 ih:4 it:5 is:5 il:11" (:asm "iaddiu" it is il)
  (set-vi it (+ (vi is) (logior (ash ih 11) il))))
(deflower isubiu "0001001 ih:4 it:5 is:5 il:11" (:asm "isubiu" it is il)
  (set-vi it (- (vi is) (logior (ash ih 11) il))))
;; clip flags: vi1 <- CF = imm24, CF & imm24 /= 0, (CF | imm24) all ones; CF <- imm24
(deflower fceq "0010000 . imm:24" (:asm "fceq" imm) (set-vi 1 (b2i (= (logand (reg clip) #xFFFFFF) imm))))
(deflower fcset "0010001 . imm:24" (:asm "fcset" imm) (set-reg clip imm))
(deflower fcand "0010010 . imm:24" (:asm "fcand" imm) (set-vi 1 (b2i (/= (logand (reg clip) imm) 0))))
(deflower fcor "0010011 . imm:24" (:asm "fcor" imm)
  (set-vi 1 (b2i (= (logand (logior (reg clip) imm) #xFFFFFF) #xFFFFFF))))
;; status flags: imm12 is bit 21 above bits 10-0
(deflower fseq "0010100 ... i1:1 it:5 ..... i0:11" (:asm "fseq" it i0)
  (set-vi it (b2i (= (logand (reg status) #xFFF) (logior (ash i1 11) i0)))))
(deflower fsset "0010101 ... i1:1 ..... ..... i0:11" (:asm "fsset" i0)
  (set-reg status (logior (logand (reg status) #x3F) (logand (logior (ash i1 11) i0) #xFC0))))
(deflower fsand "0010110 ... i1:1 it:5 ..... i0:11" (:asm "fsand" it i0)
  (set-vi it (logand (reg status) (logior (ash i1 11) i0))))
(deflower fsor "0010111 ... i1:1 it:5 ..... i0:11" (:asm "fsor" it i0)
  (set-vi it (logior (logand (reg status) #xFFF) (logior (ash i1 11) i0))))
(deflower fmeq "0011000 .... it:5 is:5 ..........." (:asm "fmeq" it is)
  (set-vi it (b2i (= (logand (reg mac) #xFFFF) (vi is)))))
(deflower fmand "0011010 .... it:5 is:5 ..........." (:asm "fmand" it is) (set-vi it (logand (reg mac) (vi is))))
(deflower fmor "0011011 .... it:5 is:5 ..........." (:asm "fmor" it is) (set-vi it (logior (reg mac) (vi is))))
(deflower fcget "0011100 .... it:5 ..... ..........." (:asm "fcget" it) (set-vi it (logand (reg clip) #xFFF)))
;; branches: the target is the next pair + imm11 pairs; BAL/JALR link the pair after the delay slot
(deflower b "0100000 .... ..... ..... imm:11" (:asm "b" imm) (branch-to (branch-rel)))
(deflower bal "0100001 .... it:5 ..... imm:11" (:asm "bal" it imm)
  (set-vi it (ash (link-address) -3)) (branch-to (branch-rel)))
(deflower jr "0100100 .... ..... is:5 ..........." (:asm "jr" is) (branch-to (* 8 (vi is))))
(deflower jalr "0100101 .... it:5 is:5 ..........." (:asm "jalr" it is)
  (let ((target (* 8 (vi is)))) (set-vi it (ash (link-address) -3)) (branch-to target)))
(deflower ibeq "0101000 .... it:5 is:5 imm:11" (:asm "ibeq" it is imm) (when (= (vi it) (vi is)) (branch-to (branch-rel))))
(deflower ibne "0101001 .... it:5 is:5 imm:11" (:asm "ibne" it is imm) (when (/= (vi it) (vi is)) (branch-to (branch-rel))))
(deflower ibltz "0101100 .... ..... is:5 imm:11" (:asm "ibltz" is imm) (when (< (sext 16 (vi is)) 0) (branch-to (branch-rel))))
(deflower ibgtz "0101101 .... ..... is:5 imm:11" (:asm "ibgtz" is imm) (when (> (sext 16 (vi is)) 0) (branch-to (branch-rel))))
(deflower iblez "0101110 .... ..... is:5 imm:11" (:asm "iblez" is imm) (when (<= (sext 16 (vi is)) 0) (branch-to (branch-rel))))
(deflower ibgez "0101111 .... ..... is:5 imm:11" (:asm "ibgez" is imm) (when (>= (sext 16 (vi is)) 0) (branch-to (branch-rel))))
;; integer ALU (opcode #x40)
(deflower iadd "1000000 .... it:5 is:5 id:5 110000" (:asm "iadd" id is it) (set-vi id (+ (vi is) (vi it))))
(deflower isub "1000000 .... it:5 is:5 id:5 110001" (:asm "isub" id is it) (set-vi id (- (vi is) (vi it))))
(deflower iaddi "1000000 .... it:5 is:5 imm:5 110010" (:asm "iaddi" it is imm) (set-vi it (+ (vi is) (sext 5 imm))))
(deflower iand "1000000 .... it:5 is:5 id:5 110100" (:asm "iand" id is it) (set-vi id (logand (vi is) (vi it))))
(deflower ior "1000000 .... it:5 is:5 id:5 110101" (:asm "ior" id is it) (set-vi id (logior (vi is) (vi it))))
;; type 3 (bits 10-6 and 1-0)
(deflower move "1000000 dest:4 ft:5 fs:5 01100 111100" (:asm "move" dest ft fs) (vu-lanes ft (vf fs l)))
(deflower mr32 "1000000 dest:4 ft:5 fs:5 01100 111101" (:asm "mr32" dest ft fs)
  (vu-lanes ft (vf fs (logand (+ l 1) 3))))
(deflower lqi "1000000 dest:4 ft:5 is:5 01101 111100" (:asm "lqi" dest ft is)
  (let ((q (vi is))) (vu-lanes ft (dmem q l)) (set-vi is (+ q 1))))
(deflower sqi "1000000 dest:4 it:5 fs:5 01101 111101" (:asm "sqi" dest fs it)
  (let ((q (vi it)))
    (dotimes (l 4) (when (= (ldb (byte 1 (- 3 l)) dest) 1) (set-dmem q l (vf fs l))))
    (set-vi it (+ q 1))))
(deflower lqd "1000000 dest:4 ft:5 is:5 01101 111110" (:asm "lqd" dest ft is)
  (let ((q (wrap 16 (- (vi is) 1)))) (set-vi is q) (vu-lanes ft (dmem q l))))
(deflower sqd "1000000 dest:4 it:5 fs:5 01101 111111" (:asm "sqd" dest fs it)
  (let ((q (wrap 16 (- (vi it) 1))))
    (set-vi it q)
    (dotimes (l 4) (when (= (ldb (byte 1 (- 3 l)) dest) 1) (set-dmem q l (vf fs l))))))
;; FDIV: Q <- fs.fsf / ft.ftf, sqrt ft.ftf, fs.fsf / sqrt ft.ftf
(deflower div "1000000 ftf:2 fsf:2 ft:5 fs:5 01110 111100" (:asm "div" fs fsf ft ftf)
  (let ((r (isa.mips::ee-fdiv (vf fs fsf) (vf ft ftf))))
    (set-reg q (wrap 32 r)) (vu-set-fdiv (ldb (byte 4 32) r))))
(deflower sqrt "1000000 ftf:2 fsf:2 ft:5 fs:5 01110 111101" (:asm "sqrt" ft ftf)
  (let ((r (isa.mips::ee-fsqrt-pos (vf ft ftf))))
    (set-reg q (wrap 32 r)) (vu-set-fdiv (ldb (byte 4 32) r))))
(deflower rsqrt "1000000 ftf:2 fsf:2 ft:5 fs:5 01110 111110" (:asm "rsqrt" fs fsf ft ftf)
  (let ((r (isa.mips::ee-frsqrt (vf fs fsf) (vf ft ftf))))
    (set-reg q (wrap 32 r)) (vu-set-fdiv (ldb (byte 4 32) r))))
(deflower waitq "1000000 .... ..... ..... 01110 111111" (:asm "waitq"))
(deflower mtir "1000000 . fsf:2 . it:5 fs:5 01111 111100" (:asm "mtir" it fs fsf)
  (set-vi it (ldb (byte 16 0) (vf fs fsf))))
(deflower mfir "1000000 dest:4 ft:5 is:5 01111 111101" (:asm "mfir" dest ft is)
  (vu-lanes ft (wrap 32 (sext 16 (vi is)))))
(deflower ilwr "1000000 dest:4 it:5 is:5 01111 111110" (:asm "ilwr" dest it is)
  (set-vi it (ldb (byte 16 0) (dmem (vi is) (cond ((dest-p 0) 0) ((dest-p 1) 1) ((dest-p 2) 2) (t 3))))))
(deflower iswr "1000000 dest:4 it:5 is:5 01111 111111" (:asm "iswr" dest it is)
  (dotimes (l 4) (when (= (ldb (byte 1 (- 3 l)) dest) 1) (set-dmem (vi is) l (vi it)))))
;; R: RNEXT steps the generator (PCSX2's AdvanceLFSR: x = R bit 4 xor bit 22), RINIT/RXOR seed it
(defmacro vu-rnext ()
  '(let* ((v (reg r)) (x (logxor (ldb (byte 1 4) v) (ldb (byte 1 22) v))))
     (set-reg r (logior #x3F800000 (logand (logior (ash v 1) x) #x7FFFFF)))))
(deflower rnext "1000000 dest:4 ft:5 ..... 10000 111100" (:asm "rnext" dest ft)
  (vu-rnext) (vu-lanes ft (reg r)))
(deflower rget "1000000 dest:4 ft:5 ..... 10000 111101" (:asm "rget" dest ft) (vu-lanes ft (reg r)))
(deflower rinit "1000000 . fsf:2 . ..... fs:5 10000 111110" (:asm "rinit" fs fsf)
  (set-reg r (logior #x3F800000 (logand (vf fs fsf) #x7FFFFF))))
(deflower rxor "1000000 . fsf:2 . ..... fs:5 10000 111111" (:asm "rxor" fs fsf)
  (set-reg r (logior #x3F800000 (logand (logxor (reg r) (vf fs fsf)) #x7FFFFF))))
(deflower mfp "1000000 dest:4 ft:5 ..... 11001 111100" (:asm "mfp" dest ft) (vu-lanes ft (reg p)))
(deflower xtop "1000000 .... it:5 ..... 11010 111100" (:asm "xtop" it) (set-vi it (vu-xtop cpu 0)))
(deflower xitop "1000000 .... it:5 ..... 11010 111101" (:asm "xitop" it) (set-vi it (vu-xtop cpu 1)))
(deflower xgkick "1000000 .... ..... is:5 11011 111100" (:asm "xgkick" is) (vu-xgkick cpu (vi is)))
;; EFU (VU1): P <- a function of fs, in IEEE single (the primitives, to nearest
;; even) on the registers' bits: the EFU's own approximations and its EE
;; rules (no infinities, truncation) are not modelled yet [VUUM] "EFU"
(defmacro f+ (a b) `(fadd :f32 :rne ,a ,b))
(defmacro f* (a b) `(fmul :f32 :rne ,a ,b))
(defmacro f/ (a b) `(fdiv :f32 :rne ,a ,b))
(defun vu-atan (x)
  "arctangent: x / (1 + 0.28 x^2) within [-1, 1], pi/2 - atan(1/x) outside (the EFU's own
   series [VUUM] \"EATAN\" is an approximation too)"
  (declare (type (unsigned-byte 32) x))
  (if (= (fle :f32 (fabs :f32 x) (fconst :f32 1.0)) 1)
      (f/ x (f+ (fconst :f32 1.0) (f* (f* (fconst :f32 0.28) x) x)))
      (let ((r (f/ (fconst :f32 1.0) x)))
        (fsub :f32 :rne (if (= (flt :f32 0 x) 1) (fconst :f32 1.5707964) (fconst :f32 -1.5707964))
              (f/ r (f+ (fconst :f32 1.0) (f* (f* (fconst :f32 0.28) r) r)))))))
;; x y z w: fs's lanes, e: its lane fsf
(defmacro efu (form)
  `(set-reg p (let ((x (vf fs 0)) (y (vf fs 1)) (z (vf fs 2)) (w (vf fs 3)) (e (vf fs fsf)))
                         (declare (ignorable x y z w e))
                         ,form)))
;; x*x + y*y + z*z, in that order
(defmacro efu-sq3 () '(f+ (f+ (f* x x) (f* y y)) (f* z z)))
(deflower esadd "1000000 . fsf:2 . ..... fs:5 11100 111100" (:asm "esadd" fs) (efu (efu-sq3)))
(deflower ersadd "1000000 . fsf:2 . ..... fs:5 11100 111101" (:asm "ersadd" fs)
  (efu (let ((s (efu-sq3))) (if (fzero-p :f32 s) 0 (f/ (fconst :f32 1.0) s)))))
(deflower eleng "1000000 . fsf:2 . ..... fs:5 11100 111110" (:asm "eleng" fs)
  (efu (fsqrt :f32 :rne (fabs :f32 (efu-sq3)))))
(deflower erleng "1000000 . fsf:2 . ..... fs:5 11100 111111" (:asm "erleng" fs)
  (efu (let ((s (fsqrt :f32 :rne (fabs :f32 (efu-sq3))))) (if (fzero-p :f32 s) 0 (f/ (fconst :f32 1.0) s)))))
(deflower eatanxy "1000000 . fsf:2 . ..... fs:5 11101 111100" (:asm "eatanxy" fs)
  (efu (if (fzero-p :f32 x) 0 (vu-atan (f/ y x)))))
(deflower eatanxz "1000000 . fsf:2 . ..... fs:5 11101 111101" (:asm "eatanxz" fs)
  (efu (if (fzero-p :f32 x) 0 (vu-atan (f/ z x)))))
(deflower esum "1000000 . fsf:2 . ..... fs:5 11101 111110" (:asm "esum" fs) (efu (f+ (f+ (f+ x y) z) w)))
(deflower esqrt "1000000 . fsf:2 . ..... fs:5 11110 111100" (:asm "esqrt" fs fsf) (efu (fsqrt :f32 :rne (fabs :f32 e))))
(deflower ersqrt "1000000 . fsf:2 . ..... fs:5 11110 111101" (:asm "ersqrt" fs fsf)
  (efu (if (fzero-p :f32 e) 0 (f/ (fconst :f32 1.0) (fsqrt :f32 :rne (fabs :f32 e))))))
(deflower ercpr "1000000 . fsf:2 . ..... fs:5 11110 111110" (:asm "ercpr" fs fsf)
  (efu (if (fzero-p :f32 e) 0 (f/ (fconst :f32 1.0) e))))
(deflower waitp "1000000 .... ..... ..... 11110 111111" (:asm "waitp"))
(deflower esin "1000000 . fsf:2 . ..... fs:5 11111 111100" (:asm "esin" fs fsf) (efu (fsin :f32 e)))
(deflower eatan "1000000 . fsf:2 . ..... fs:5 11111 111101" (:asm "eatan" fs fsf) (efu (vu-atan e)))
(deflower eexp "1000000 . fsf:2 . ..... fs:5 11111 111110" (:asm "eexp" fs fsf) (efu (fexp :f32 (fneg :f32 e))))

(defun vu-lower-illegal (cpu insn)
  (declare (type vu cpu) (type (unsigned-byte 32) insn) (ignore cpu insn))
  nil)
(define-executor vu-lower-execute vu-lower :illegal vu-lower-illegal)
(define-decoder vu-decode-lower vu-lower)

;;; ---- the machine's hooks ----------------------------------------------------------------------

(declaim (notinline vu-xgkick vu-xtop))
(defun vu-xgkick (cpu addr)
  "XGKICK: the GIF packet at data memory quadword ADDR to PATH1 (the machine's)"
  (declare (type vu cpu) (type (unsigned-byte 16) addr) (ignore cpu addr))
  nil)
(defun vu-xtop (cpu which)
  "XTOP (WHICH 0) / XITOP (1): VIF1's TOP / ITOP (the machine's)"
  (declare (type vu cpu) (type (unsigned-byte 8) which) (ignore cpu which))
  0)

;;; ---- the pair, the program --------------------------------------------------------------------

(defun vu-step (cpu)
  "the pair at TPC -> 1 when the program has ended (the pair after one with E has run)"
  (declare (type vu cpu))
  (let* ((pc (vu-tpc cpu))
         (a (+ (vu-micro-base cpu) (logand pc (vu-micro-mask cpu))))
         (lower (with-isa (vu) (mem 32 a)))
         (upper (with-isa (vu) (mem 32 (+ a 4))))
         (end 0))
    (with-isa (vu) (step-begin))
    ;; the upper's destination keeps its old value for the lower, and wins over it
    (let* ((special (= (ldb (byte 4 2) upper) 15))
           (d (if special (ldb (byte 5 16) upper) (ldb (byte 5 6) upper)))
           (o0 (aref (vu-vf cpu) (* 4 d))) (o1 (aref (vu-vf cpu) (+ 1 (* 4 d))))
           (o2 (aref (vu-vf cpu) (+ 2 (* 4 d)))) (o3 (aref (vu-vf cpu) (+ 3 (* 4 d)))))
      (vu-upper-execute cpu upper)
      (if (logbitp 31 upper)
          (setf (vu-i cpu) lower)
          (let ((n0 (aref (vu-vf cpu) (* 4 d))) (n1 (aref (vu-vf cpu) (+ 1 (* 4 d))))
                (n2 (aref (vu-vf cpu) (+ 2 (* 4 d)))) (n3 (aref (vu-vf cpu) (+ 3 (* 4 d)))))
            (setf (aref (vu-vf cpu) (* 4 d)) o0 (aref (vu-vf cpu) (+ 1 (* 4 d))) o1
                  (aref (vu-vf cpu) (+ 2 (* 4 d))) o2 (aref (vu-vf cpu) (+ 3 (* 4 d))) o3)
            (vu-lower-execute cpu lower)
            (setf (aref (vu-vf cpu) (* 4 d)) n0 (aref (vu-vf cpu) (+ 1 (* 4 d))) n1
                  (aref (vu-vf cpu) (+ 2 (* 4 d))) n2 (aref (vu-vf cpu) (+ 3 (* 4 d))) n3))))
    (setf (vu-steps cpu) (wrap 64 (+ (vu-steps cpu) 1)))
    ;; E: the next pair is the last; a branch taken here jumps after the next pair
    (when (= (vu-running cpu) 2) (setq end 1))
    (when (logbitp 30 upper) (setf (vu-running cpu) 2))
    (with-isa (vu) (step-end))
    (setf (vu-tpc cpu) (logand (vu-tpc cpu) (vu-micro-mask cpu)))
    (when (= end 1) (setf (vu-running cpu) 0))
    end))

(defun vu-run (cpu pc)
  "run the micro program at PC (bytes) to its end (at most 16M pairs)"
  (declare (type vu cpu) (type (unsigned-byte 32) pc))
  (setf (vu-tpc cpu) (logand pc (vu-micro-mask cpu)) (vu-running cpu) 1
        (vu-npc cpu) (wrap 32 (+ (vu-tpc cpu) 8)) (vu-programs cpu) (wrap 64 (+ (vu-programs cpu) 1)))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (or (= (vu-step cpu) 1) (>= n #xFFFFFF)) (return))
      (setq n (+ n 1))))
  (setf (vu-running cpu) 0)
  nil)
