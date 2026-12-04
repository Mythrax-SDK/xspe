;;;; vu.lisp - tests of the vector units' micro mode and of the VIF.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Self-checking (an error is a failure): the decoders against the
;;;; positions of PCSX2's micro tables ([PCSX2] pcsx2/VUops.cpp:
;;;; _UPPER_OPCODE, _UPPER_FD_xx, _LOWER_OPCODE, LowerOP, LowerOP_T3_xx);
;;;; a micro program (FMAC with broadcast, flags, integer ops, load/store,
;;;; a branch and its delay slot, the E bit's delay slot, the I bit, the
;;;; pair's read-before-write) on values worked by hand from [VUUM]; VIF
;;;; codes: STCYCL, STMASK, STROW, STCOL, MPG, UNPACK in several formats
;;;; (signed, unsigned, V4-5, masked, skipping and filling writes, MODE
;;;; 1 and 2), MSCAL running the program.

(in-package :isa.vu)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun up-name (w) (let ((i (vu-decode-upper w))) (and (>= i 0) (insn-name (nth i (core::isa-insn-list 'vu-upper))))))
(defun lo-name (w) (let ((i (vu-decode-lower w))) (and (>= i 0) (insn-name (nth i (core::isa-insn-list 'vu-lower))))))

;;; ---- decoding -------------------------------------------------------------------------------

;; upper: op in bits 5-0; ops 60-63 take bits 10-6 too
(defun up (op &optional (fd 0)) (logior (ash fd 6) op))
(dolist (c '((#x00 0 addbc) (#x07 0 subbc) (#x0A 0 maddbc) (#x0F 0 msubbc) (#x12 0 maxbc) (#x15 0 minibc)
             (#x19 0 mulbc) (#x1C 0 mulq) (#x1D 0 maxi) (#x1E 0 muli) (#x1F 0 minii) (#x20 0 addq) (#x21 0 maddq)
             (#x22 0 addi) (#x23 0 maddi) (#x24 0 subq) (#x25 0 msubq) (#x26 0 subi) (#x27 0 msubi)
             (#x28 0 add) (#x29 0 madd) (#x2A 0 mul) (#x2B 0 max) (#x2C 0 sub) (#x2D 0 msub) (#x2E 0 opmsub)
             (#x2F 0 mini) (#x3C 0 addabc) (#x3D 1 subabc) (#x3E 2 maddabc) (#x3F 3 msubabc) (#x3C 4 itof)
             (#x3F 5 ftoi) (#x3D 6 mulabc) (#x3C 7 mulaq) (#x3D 7 abs) (#x3E 7 mulai) (#x3F 7 clip)
             (#x3C 8 addaq) (#x3D 8 maddaq) (#x3E 8 addai) (#x3F 8 maddai) (#x3C 9 subaq) (#x3D 9 msubaq)
             (#x3E 9 subai) (#x3F 9 msubai) (#x3C 10 adda) (#x3D 10 madda) (#x3E 10 mula) (#x3C 11 suba)
             (#x3D 11 msuba) (#x3E 11 opmula) (#x3F 11 nop)))
  (check (format nil "upper ~(~A~)" (third c)) (symbol-name (up-name (up (first c) (second c)))) (symbol-name (third c))))
(check "upper op 48 illegal" (vu-decode-upper (up #x30)) -1)
(check "upper special 10/3 illegal" (vu-decode-upper (up #x3F 10)) -1)

;; lower: opcode in bits 31-25; #x40 then bits 5-0; bits 5-0 #x3C-#x3F then bits 10-6
(defun lo (op) (ash op 25))
(defun lo40 (fn &optional (sub 0)) (logior (ash #x40 25) (ash sub 6) fn))
(dolist (c `((,(lo 0) lq) (,(lo 1) sq) (,(lo 4) ilw) (,(lo 5) isw) (,(lo 8) iaddiu) (,(lo 9) isubiu)
             (,(lo #x10) fceq) (,(lo #x11) fcset) (,(lo #x12) fcand) (,(lo #x13) fcor) (,(lo #x14) fseq)
             (,(lo #x15) fsset) (,(lo #x16) fsand) (,(lo #x17) fsor) (,(lo #x18) fmeq) (,(lo #x1A) fmand)
             (,(lo #x1B) fmor) (,(lo #x1C) fcget) (,(lo #x20) b) (,(lo #x21) bal) (,(lo #x24) jr) (,(lo #x25) jalr)
             (,(lo #x28) ibeq) (,(lo #x29) ibne) (,(lo #x2C) ibltz) (,(lo #x2D) ibgtz) (,(lo #x2E) iblez)
             (,(lo #x2F) ibgez) (,(lo40 #x30) iadd) (,(lo40 #x31) isub) (,(lo40 #x32) iaddi) (,(lo40 #x34) iand)
             (,(lo40 #x35) ior) (,(lo40 #x3C 12) move) (,(lo40 #x3D 12) mr32) (,(lo40 #x3C 13) lqi)
             (,(lo40 #x3D 13) sqi) (,(lo40 #x3E 13) lqd) (,(lo40 #x3F 13) sqd) (,(lo40 #x3C 14) div)
             (,(lo40 #x3D 14) sqrt) (,(lo40 #x3E 14) rsqrt) (,(lo40 #x3F 14) waitq) (,(lo40 #x3C 15) mtir)
             (,(lo40 #x3D 15) mfir) (,(lo40 #x3E 15) ilwr) (,(lo40 #x3F 15) iswr) (,(lo40 #x3C 16) rnext)
             (,(lo40 #x3D 16) rget) (,(lo40 #x3E 16) rinit) (,(lo40 #x3F 16) rxor) (,(lo40 #x3C 25) mfp)
             (,(lo40 #x3C 26) xtop) (,(lo40 #x3D 26) xitop) (,(lo40 #x3C 27) xgkick) (,(lo40 #x3C 28) esadd)
             (,(lo40 #x3D 28) ersadd) (,(lo40 #x3E 28) eleng) (,(lo40 #x3F 28) erleng) (,(lo40 #x3C 29) eatanxy)
             (,(lo40 #x3D 29) eatanxz) (,(lo40 #x3E 29) esum) (,(lo40 #x3C 30) esqrt) (,(lo40 #x3D 30) ersqrt)
             (,(lo40 #x3E 30) ercpr) (,(lo40 #x3F 30) waitp) (,(lo40 #x3C 31) esin) (,(lo40 #x3D 31) eatan)
             (,(lo40 #x3E 31) eexp)))
  (check (format nil "lower ~(~A~)" (second c)) (symbol-name (lo-name (first c))) (symbol-name (second c))))
(check "lower op 2 illegal" (vu-decode-lower (lo 2)) -1)
(check "lower T3 17 illegal" (vu-decode-lower (lo40 #x3C 17)) -1)

;;; ---- a micro program ------------------------------------------------------------------------

(defconstant +micro+ #x11000000)
(defconstant +data+ #x11004000)
(defvar *u* (make-vu :id 0 :micro-base +micro+ :micro-mask #xFFF :data-base +data+ :data-mask #xFFF))

(defun f (x) (f32-bits (float x 1.0)))
(defun fv (u r l) (bits-f32 (aref (vu-vf u) (+ (* 4 r) l))))
(defun set-v (u r x y z w) (setf (aref (vu-vf u) (* 4 r)) (f x) (aref (vu-vf u) (+ 1 (* 4 r))) (f y)
                                 (aref (vu-vf u) (+ 2 (* 4 r))) (f z) (aref (vu-vf u) (+ 3 (* 4 r))) (f w)))
(defun dword (q l) (bswap 32 (mem-read 32 (+ +data+ (* 16 q) (* 4 l)))))

;; upper word: flags I E (31 30), dest, ft, fs, fd, op; lower words by field
(defun uw (&key (i 0) (e 0) (dest 15) (ft 0) (fs 0) (fd 0) (op #x2FF))
  (logior (ash i 31) (ash e 30) (ash dest 21) (ash ft 16) (ash fs 11) (ash fd 6) op))
(defun lw-iaddiu (it is imm) (logior (lo 8) (ash (ldb (byte 4 11) imm) 21) (ash it 16) (ash is 11) (ldb (byte 11 0) imm)))
(defun lw-iaddi (it is imm) (logior (lo40 #x32) (ash it 16) (ash is 11) (ash (ldb (byte 5 0) imm) 6)))
(defun lw-sq (dest fs it imm) (logior (lo 1) (ash dest 21) (ash it 16) (ash fs 11) (ldb (byte 11 0) imm)))
(defun lw-lq (dest ft is imm) (logior (lo 0) (ash dest 21) (ash ft 16) (ash is 11) (ldb (byte 11 0) imm)))
(defun lw-ibne (it is imm) (logior (lo #x29) (ash it 16) (ash is 11) (ldb (byte 11 0) imm)))
(defun lw-move (dest ft fs) (logior (lo40 #x3C 12) (ash dest 21) (ash ft 16) (ash fs 11)))
(defun lw-div (fs fsf ft ftf) (logior (lo40 #x3C 14) (ash ftf 23) (ash fsf 21) (ash ft 16) (ash fs 11)))
(defconstant +lnop+ #x8000033C)        ; move vf0, vf0

(defun put-program (pairs)
  (loop for (lower upper) in pairs for a from +micro+ by 8 do
    (mem-write 32 a (bswap 32 lower)) (mem-write 32 (+ a 4) (bswap 32 upper))))

(set-v *u* 1 1 2 3 4)
(set-v *u* 2 0.5 0.5 0.5 2)
(put-program
 (list
  ;; 0: vf3 = vf1 + vf2.w (bc w)                     vi1 = 3 (the loop counter)
  (list (lw-iaddiu 1 0 3) (uw :ft 2 :fs 1 :fd 3 :op #x03))
  ;; 1: vf4 = vf4 + vf3 (accumulate)                 vi1 = vi1 - 1
  (list (lw-iaddi 1 1 -1) (uw :ft 3 :fs 4 :fd 4 :op #x28))
  ;; 2: nop                                           loop to 1 while vi1 /= 0
  (list (lw-ibne 1 0 -2) (uw))
  ;; 3: (the branch's delay slot) nop                 vi2 += 1 (counts the slot's runs)
  (list (lw-iaddi 2 2 1) (uw))
  ;; 4: vf5 = vf5 + vf5, the lower reads the old vf5  vf6 = vf5
  (list (lw-move 15 6 5) (uw :ft 5 :fs 5 :fd 5 :op #x28))
  ;; 5: vf7.x = vf1.x * I (I is 5.0 still: the pair's upper reads I before the I bit's
  ;;    value lands, as PCSX2's interpreter orders them), then I = 10.0
  (list (f 10) (uw :i 1 :dest 8 :fs 1 :fd 7 :op #x1E))
  ;; 6: Q = vf1.w / vf2.x; store vf4 at quadword 2; E: the next pair is the last
  (list (lw-sq 15 4 0 2) (uw :e 1))
  ;; 7: the E bit's delay slot: Q = 4 / 0.5          vf8 = vf1 * Q in the next program
  (list (lw-div 1 3 2 0) (uw))
  ;; 8: not run
  (list (lw-iaddiu 3 0 99) (uw))))
(set-v *u* 5 1.5 0 0 0)
(setf (vu-i *u*) (f 5))
(vu-run *u* 0)
(check "vf3 = vf1 + vf2.w" (list (fv *u* 3 0) (fv *u* 3 1) (fv *u* 3 2) (fv *u* 3 3)) (list 3.0 4.0 5.0 6.0))
(check "loop: vf4 = 3 vf3" (list (fv *u* 4 0) (fv *u* 4 3)) (list 9.0 18.0))
(check "loop counter, delay slots" (list (aref (vu-vi *u*) 1) (aref (vu-vi *u*) 2)) (list 0 3))
(check "pair: lower reads the old vf5" (list (fv *u* 5 0) (fv *u* 6 0)) (list 3.0 1.5))
(check "I and MULi.x" (list (bits-f32 (vu-i *u*)) (fv *u* 7 0) (fv *u* 7 1)) (list 10.0 5.0 0.0))
(check "sq" (list (bits-f32 (dword 2 0)) (bits-f32 (dword 2 3))) (list 9.0 18.0))
(check "E delay slot ran: Q" (bits-f32 (vu-q *u*)) 8.0)
(check "after E: not run" (aref (vu-vi *u*) 3) 0)
(check "MAC flags of the last FMAC (MULi.x: x positive, nonzero)" (vu-mac *u*) 0)
(check "steps" (vu-steps *u*) 14)

;; flags: SUB giving zero and negative lanes: MAC Z x, S y; status Z S and sticky
(set-v *u* 10 1 1 0 0)
(set-v *u* 11 1 2 0 0)
(put-program (list (list +lnop+ (uw :e 1 :dest 12 :ft 11 :fs 10 :fd 12 :op #x2C)) (list +lnop+ (uw))))
(setf (vu-status *u*) 0)
(vu-run *u* 0)
(check "MAC Z.x S.y" (vu-mac *u*) #x0048)
(check "status Z S sticky" (vu-status *u*) #xC3)

;; the adder (src/isa/mips/eefloat.lisp, EE-ALIGN): the smaller operand
;; aligned with one guard bit. ADDi's x is the result PCSX2 names [PCSX2]
;; (pcsx2/VUops.cpp, vuADD_TriAceHack); the others are worked by hand with
;; exact fractions (the exact sums truncated: 42546665; 3F3FFFFF C117FFFF;
;; 3F3FFFFF). SQRT of -0 is +0 (PCSX2's _vuSQRT), DIV truncates.
(defun set-bits (u r x y z w) (setf (aref (vu-vf u) (* 4 r)) x (aref (vu-vf u) (+ 1 (* 4 r))) y
                                    (aref (vu-vf u) (+ 2 (* 4 r))) z (aref (vu-vf u) (+ 3 (* 4 r))) w))
(defun bits (u r l) (aref (vu-vf u) (+ (* 4 r) l)))
(defun lw-sqrt (ft ftf) (logior (lo40 #x3D 14) (ash ftf 23) (ash ft 16)))
(set-bits *u* 20 #xB3E2A619 0 0 0)
(set-bits *u* 23 #x3F800000 #xC1200000 0 0)
(set-bits *u* 24 #x3E800001 #xBF000007 0 0)
(set-bits *u* 25 #xBE800001 0 0 0)
(set-bits *u* 26 #x80000000 #x40400000 0 0)
(setf (vu-i *u*) #x42546666 (aref (vu-acc *u*) 0) #x3F800000 (vu-q *u*) #x12345678 (vu-status *u*) 0)
(put-program
 (list
  ;; 0: vf22.x = vf20.x + I                           Q = sqrt(vf26.x), -0
  (list (lw-sqrt 26 0) (uw :dest 8 :fs 20 :fd 22 :op #x22))
  ;; 1: vf27.xy = vf23 - vf24
  (list +lnop+ (uw :dest 12 :ft 24 :fs 23 :fd 27 :op #x2C))
  ;; 2: vf28.x = ACC.x + vf25.x * vf0.w; E
  (list +lnop+ (uw :e 1 :dest 8 :ft 0 :fs 25 :fd 28 :op #x0B))
  (list +lnop+ (uw))))
(vu-run *u* 0)
(check "ADDi by the adder" (bits *u* 22 0) #x42546666)
(check "SUB by the adder" (list (bits *u* 27 0) (bits *u* 27 1)) '(#x3F400000 #xC1180000))
(check "MADDw: the sum by the adder" (bits *u* 28 0) #x3F400000)
(check "SQRT -0 = +0, no I" (list (vu-q *u*) (logand (vu-status *u*) #x30)) '(0 0))
(put-program (list (list (lw-div 0 3 26 1) (uw :e 1)) (list +lnop+ (uw))))
(vu-run *u* 0)
(check "DIV 1 / 3 truncated" (vu-q *u*) #x3EAAAAAA)

;;; ---- the VIF -------------------------------------------------------------------------------

(defvar *v* (make-vif :id 1))
(defvar *u1* (make-vu :id 1 :micro-base #x11008000 :micro-mask #x3FFF :data-base #x1100C000 :data-mask #x3FFF))
(defun vw (&rest words) (dolist (w words) (vif-word *v* *u1* w)))
(defun code (cmd &key (num 0) (imm 0)) (logior (ash cmd 24) (ash num 16) imm))
(defun q1 (q l) (bswap 32 (mem-read 32 (+ #x1100C000 (* 16 q) (* 4 l)))))
(defun qv (q) (list (q1 q 0) (q1 q 1) (q1 q 2) (q1 q 3)))

;; UNPACK V4-32: two quadwords at 0
(vw (code 1 :imm #x0404) (code #x6C :num 2 :imm 0) 1 2 3 4 5 6 7 8)
(check "unpack v4-32" (list (qv 0) (qv 1)) '((1 2 3 4) (5 6 7 8)))
;; V2-16 signed: v0 v1 v0 v1
(vw (code #x65 :num 2 :imm 10) #xFFFE0003 #x00050004)
(check "unpack v2-16 signed" (list (qv 10) (qv 11)) '((3 #xFFFFFFFE 3 #xFFFFFFFE) (4 5 4 5)))
;; S-8 unsigned (USN): one value in x y z w
(vw (code #x62 :num 4 :imm (logior 20 #x4000)) #xFF800102)
(check "unpack s-8 unsigned" (list (qv 20) (qv 23)) '((2 2 2 2) (#xFF #xFF #xFF #xFF)))
;; V4-5: 5-5-5-1 colours
(vw (code #x6F :num 2 :imm 30) (logior #x801F (ash #x03E0 16)))
(check "unpack v4-5" (list (qv 30) (qv 31)) '((#xF8 0 0 #x80) (0 #xF8 0 0)))
;; skipping writes: CL 4 WL 2 writes 2 of every 4 quadwords
(vw (code 1 :imm #x0204) (code #x6C :num 4 :imm 40) 1 1 1 1 2 2 2 2 3 3 3 3 4 4 4 4)
(check "skipping" (list (q1 40 0) (q1 41 0) (q1 42 0) (q1 44 0) (q1 45 0)) '(1 2 0 3 4))
;; filling writes with the mask: CL 1 WL 2: the second of each pair from ROW (mask 1 in cycle row 1)
(vw (code #x30) 100 101 102 103                ; STROW
    (code #x20) #x5500                         ; STMASK: cycle row 1 all ROW
    (code 1 :imm #x0201) (code #x7C :num 4 :imm 50) 7 7 7 7 8 8 8 8)
(check "filling masked" (list (qv 50) (qv 51) (qv 52) (qv 53)) '((7 7 7 7) (100 101 102 103) (8 8 8 8) (100 101 102 103)))
;; MODE 1 (offset: + ROW) and 2 (difference: ROW accumulates)
(vw (code 1 :imm #x0101) (code 5 :imm 1) (code #x6C :num 1 :imm 60) 1 1 1 1)
(check "mode offset" (qv 60) '(101 102 103 104))
(vw (code 5 :imm 2) (code #x6C :num 2 :imm 61) 1 1 1 1 1 1 1 1)
(check "mode difference" (list (qv 61) (qv 62)) '((101 102 103 104) (102 103 104 105)))
(vw (code 5 :imm 0))
;; MPG and MSCAL: a program that stores vf0 (0 0 0 1.0) at quadword 70, then ends
(vw (code #x4A :num 2 :imm 0)
    (lw-sq 15 0 0 70) (uw :e 1) +lnop+ (uw)
    (code #x14 :imm 0))
(check "mpg + mscal" (qv 70) (list 0 0 0 #x3F800000))
(check "vu1 programs" (vu-programs *u1*) 1)
(check "vif unpacks" (vif-unpacks *v*) 8)
;; VIF1's double buffer: BASE, OFFSET, then MSCAL flips TOPS; UNPACK with FLG adds TOPS
(vw (code 3 :imm 100) (code 2 :imm 50) (code #x14 :imm 0))
(check "top, tops after mscal" (list (aref (vif-regs *v*) 14) (aref (vif-regs *v*) 12)) '(100 150))
(vw (code 1 :imm #x0101) (code #x6C :num 1 :imm (logior 5 #x8000)) 9 9 9 9)
(check "unpack flg + tops" (q1 155 0) 9)
(format t "vu steps ~D vif codes ~D~%" (vu-steps *u1*) (vif-codes *v*))
