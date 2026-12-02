;;;; int.lisp - A64 integer data processing: add, subtract, logical, variable shifts, written by hand from the stubs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each body is written from the Sail in gen/stubs.lisp (ScarletNX's
;;;; a64.sail: the decode and execute functions, sail-arm's translation of the
;;;; Arm ARM's pseudocode) in the normalized vocabulary (docs/norm.md). DEFA64W
;;;; writes the 32-bit and 64-bit encodings of one body, W its width. A
;;;; decode that throws Error_Undefined is (raise :illegal) with nothing else
;;;; written. The helpers with no core form are candidates in README.md.

(in-package :isa.a64)

;;; ---- the Sail's helpers, as macros over the core forms --------------------------

;; ShiftReg(m, type, amount): X[m] (31 the zero register) shifted (Arm ARM J1.1.3)
(defmacro shift-reg (w m type amount)
  (let ((v (gensym "V")) (k (gensym "K")))
    `(let ((,v (xreg ,m ,w)) (,k ,amount))
       (case ,type
         (0 (wrap ,w (ash ,v ,k)))
         (1 (ash ,v (- ,k)))
         (2 (wrap ,w (ash (sext ,w ,v) (- ,k))))
         (t (rotr ,w ,v ,k))))))

;; ExtendReg(m, option, shift): the low 8, 16, 32 or 64 bits of X[m] (option
;; 0-3 unsigned, 4-7 signed), at most W - shift of them, then shifted left
(defmacro extend-reg (w m option shift)
  (let ((v (gensym "V")) (len (gensym "LEN")) (x (gensym "X")))
    `(let* ((,v (xreg ,m ,w))
            (,len (min (case (wrap 2 ,option) (0 8) (1 16) (2 32) (t 64)) (- ,w ,shift)))
            (,x (bit-field ,v 0 ,len)))
       (wrap ,w (ash (if (= (bit-at ,option 2) 1) (- ,x (ash (bit-at ,x (- ,len 1)) ,len)) ,x) ,shift)))))

;; the bits of a field of WIDTH bits from the low one, repeated through W bits (a candidate)
(defmacro replicate (w x width)
  `(* ,x (floor (ones ,w) (ones ,width))))

;; DecodeBitMasks(N, imms, immr, immediate, W) (Arm ARM J1.1.3): the element
;; size is 2^len, len the highest set bit of N:NOT(imms); wmask is S + 1
;; ones rotated right by R in each element, tmask d + 1 ones, d = S - R
;; modulo the element size. The encodings it makes undefined are tested
;; before (LOGIC-IMM-UNDEFINED, the bitfields' own tests)
(defmacro bit-mask (w n imms immr which)
  (let ((len (gensym "LEN")) (levels (gensym "L")) (s (gensym "S")) (r (gensym "R")) (esize (gensym "E"))
        (elem (gensym "W")))
    `(let* ((,len (- (integer-length (logior (ash ,n 6) (logxor ,imms 63))) 1))
            (,levels (ones ,len))
            (,s (logand ,imms ,levels))
            (,r (logand ,immr ,levels))
            (,esize (ash 1 ,len))
            (,elem ,(if (eq which :w)
                        ;; ROR(Ones(S + 1), R) at esize bits: the bits from R up
                        ;; come down and the R low ones go to the top. Only
                        ;; those R bits are shifted left, so no value passes
                        ;; esize bits: all of Ones(64) shifted by 64 (S 63,
                        ;; R 0: LSL, LSR and ASR by 0) is past what lowered
                        ;; code computes in, and trapped there
                        `(let ((o (ones (+ ,s 1))))
                           (logior (ash o (- ,r)) (ash (logand o (ones ,r)) (- ,esize ,r))))
                        `(ones (+ (logand (- ,s ,r) (- ,esize 1)) 1)))))
       (replicate ,w ,elem ,esize))))
(defmacro logic-imm (w n imms immr) `(bit-mask ,w ,n ,imms ,immr :w))

;; the encodings DecodeBitMasks makes undefined: no element size (len < 1),
;; an element of all ones; and N = 1 in the 32-bit form
(defmacro logic-imm-undefined (w n imms)
  (let ((len (gensym "LEN")) (levels (gensym "L")))
    `(let* ((,len (- (integer-length (logior (ash ,n 6) (logxor ,imms 63))) 1))
            (,levels (if (< ,len 1) 0 (ones ,len))))
       (or (< ,len 1) (= (logand ,imms ,levels) ,levels) ,(if (= w 32) `(= ,n 1) nil)))))

;;; ---- ADD, SUB, ADDS, SUBS (immediate) ------------------------------------------
;; [a64.sail] execute_aarch64_instrs_integer_arithmetic_add_sub_immediate:
;; operand 1 is the SP for Rn 31; the sum is AddWithCarry(op1, imm or NOT
;; imm, 0 or 1); ADDS and SUBS set NZCV; Rd 31 is the SP unless S, else ZR
(defmacro addsub-imm (w sub setflags)
  `(let* ((a (xreg-sp rn ,w))
          (imm (ash imm12 (* 12 sh)))
          (b ,(if sub `(wrap ,w (lognot imm)) 'imm))
          (cin ,(if sub 1 0))
          (r (wrap ,w (+ a b cin))))
     ,@(when setflags `((set-nzcv-add ,w r a b cin)))
     ,(if setflags `(set-x rd ,w r) `(set-x-sp rd ,w r))))

(defa64w add-addsub-imm (w) (addsub-imm w nil nil))
(defa64w adds-addsub-imm (w) (addsub-imm w nil t))
(defa64w sub-addsub-imm (w) (addsub-imm w t nil))
(defa64w subs-addsub-imm (w) (addsub-imm w t t))

;;; ---- ADD, SUB, ADDS, SUBS (shifted register) -----------------------------------
;; decode: shift 3 (ROR) is undefined, and imm6 >= 32 in the 32-bit form;
;; operands X[n], ShiftReg(m), register 31 the zero register for all three
(defmacro addsub-shift (w sub setflags)
  `(if (or (= shift 3) ,(if (= w 32) `(= (bit-at imm6 5) 1) nil))
       (raise :illegal)
       (let* ((a (xreg rn ,w))
              (m (shift-reg ,w rm shift imm6))
              (b ,(if sub `(wrap ,w (lognot m)) 'm))
              (cin ,(if sub 1 0))
              (r (wrap ,w (+ a b cin))))
         ,@(when setflags `((set-nzcv-add ,w r a b cin)))
         (set-x rd ,w r))))

(defa64w add-addsub-shift (w) (addsub-shift w nil nil))
(defa64w adds-addsub-shift (w) (addsub-shift w nil t))
(defa64w sub-addsub-shift (w) (addsub-shift w t nil))
(defa64w subs-addsub-shift (w) (addsub-shift w t t))

;;; ---- ADD, SUB, ADDS, SUBS (extended register) ----------------------------------
;; decode: imm3 > 4 is undefined; operand 1 the SP for Rn 31, operand 2
;; ExtendReg(m, option, imm3); Rd 31 the SP unless S
(defmacro addsub-ext (w sub setflags)
  `(if (> imm3 4)
       (raise :illegal)
       (let* ((a (xreg-sp rn ,w))
              (m (extend-reg ,w rm option imm3))
              (b ,(if sub `(wrap ,w (lognot m)) 'm))
              (cin ,(if sub 1 0))
              (r (wrap ,w (+ a b cin))))
         ,@(when setflags `((set-nzcv-add ,w r a b cin)))
         ,(if setflags `(set-x rd ,w r) `(set-x-sp rd ,w r)))))

(defa64w add-addsub-ext (w) (addsub-ext w nil nil))
(defa64w adds-addsub-ext (w) (addsub-ext w nil t))
(defa64w sub-addsub-ext (w) (addsub-ext w t nil))
(defa64w subs-addsub-ext (w) (addsub-ext w t t))

;;; ---- AND, ORR, EOR, ANDS (immediate) -------------------------------------------
;; operand 1 X[n] (31 ZR); the immediate DecodeBitMasks' wmask; Rd 31 the SP
;; unless ANDS; ANDS sets N and Z and clears C and V
(defmacro logic-imm-body (w op setflags)
  `(if (logic-imm-undefined ,w n imms)
       (raise :illegal)
       (let ((r (,op (xreg rn ,w) (logic-imm ,w n imms immr))))
         ,@(when setflags `((set-nzcv-logic ,w r)))
         ,(if setflags `(set-x rd ,w r) `(set-x-sp rd ,w r)))))

(defa64w and-log-imm (w) (logic-imm-body w logand nil))
(defa64w ands-log-imm (w) (logic-imm-body w logand t))
(defa64w orr-log-imm (w) (logic-imm-body w logior nil))
(defa64w eor-log-imm (w) (logic-imm-body w logxor nil))

;;; ---- AND, ORR, EOR, ANDS, BIC, ORN (shifted register) ---------------------------
;; imm6 >= 32 is undefined in the 32-bit form; operand 2 ShiftReg(m) (ROR
;; allowed), inverted for BIC and ORN; Rd 31 the zero register
(defmacro logic-shift-body (w op invert setflags)
  `(if ,(if (= w 32) `(= (bit-at imm6 5) 1) nil)
       (raise :illegal)
       (let* ((m (shift-reg ,w rm shift imm6))
              (r (,op (xreg rn ,w) ,(if invert `(wrap ,w (lognot m)) 'm))))
         ,@(when setflags `((set-nzcv-logic ,w r)))
         (set-x rd ,w r))))

(defa64w and-log-shift (w) (logic-shift-body w logand nil nil))
(defa64w ands-log-shift (w) (logic-shift-body w logand nil t))
(defa64w orr-log-shift (w) (logic-shift-body w logior nil nil))
(defa64w eor-log-shift (w) (logic-shift-body w logxor nil nil))
(defa64w bic-log-shift (w) (logic-shift-body w logand t nil))
(defa64w orn-log-shift (w) (logic-shift-body w logior t nil))

;;; ---- LSLV, LSRV, ASRV, RORV ----------------------------------------------------
;; X[n] shifted by X[m] modulo W (both 31 the zero register)
(defa64w lslv (w) (set-x rd w (shift-reg w rn 0 (mod (xreg rm w) w))))
(defa64w lsrv (w) (set-x rd w (shift-reg w rn 1 (mod (xreg rm w) w))))
(defa64w asrv (w) (set-x rd w (shift-reg w rn 2 (mod (xreg rm w) w))))
(defa64w rorv (w) (set-x rd w (shift-reg w rn 3 (mod (xreg rm w) w))))
