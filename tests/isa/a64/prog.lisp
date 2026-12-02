;; A64 as a guest: a program of words llvm-mc encoded (LLVM 23.1.5), run by
;; the interpreter (a64-run). The same file is evaluated (a64_prog: ctil
;; --eval, with run.lisp calling main) and lowered to C (lower_a64): both
;; must print the same.
(in-package :isa.a64)

(defconstant +org+ #x10000)
(defparameter *prog*
  (coerce
   (list #x91048C41    ; add x1, x2, #291
         #x11400441    ; add w1, w2, #1, lsl #12
         #xAB050C83    ; adds x3, x4, x5, lsl #3
         #x6B887CE6    ; subs w6, w7, w8, asr #31
         #x910043FF    ; add sp, sp, #16
         #x8B2A8BE9    ; add x9, sp, w10, sxtb #2
         #xEB2D418B    ; subs x11, x12, w13, uxtw
         #x92089DEE    ; and x14, x15, #0xff00ff00ff00ff00
         #x32007A30    ; orr w16, w17, #0x7fffffff
         #xD200F272    ; eor x18, x19, #0x5555555555555555
         #x720002B4    ; ands w20, w21, #0x1
         #x8AF81EF6    ; bic x22, x23, x24, ror #7
         #x2A3B0759    ; orn w25, w26, w27, lsl #1
         #x9AC32041    ; lsl x1, x2, x3
         #x1AC62CA4    ; ror w4, w5, w6
         #x9AC92907    ; asr x7, x8, x9
         #x1ACC256A    ; lsr w10, w11, w12
         #xD297DDE1    ; movz x1, #0xbeef
         #xD2FBD5A2    ; movz x2, #0xdead, lsl #48
         #x52A24683    ; movz w3, #0x1234, lsl #16
         #x92800004    ; movn x4, #0
         #x12A00025    ; movn w5, #1, lsl #16
         #xF2D95FC6    ; movk x6, #0xcafe, lsl #32
         #x729FFFE7    ; movk w7, #0xffff
         #xD341016A    ; lsl x10, x11, #63
         #x937FFDAC    ; asr x12, x13, #63
         #xD3442E30    ; ubfx x16, x17, #4, #8
         #x131C7E72    ; asr w18, w19, #28
         #xB3783EB4    ; bfi x20, x21, #8, #16
         #x33007EF6    ; bfxil w22, w23, #0, #32
         #x93401F38    ; sxtb x24, w25
         #x53003F7A    ; uxth w26, w27
         #x93C6FCA4    ; extr x4, x5, x6, #63
         #x13897D07    ; extr w7, w8, w9, #31
         #xFA420025    ; ccmp x1, x2, #5, eq
         #x9A830041    ; csel x1, x2, x3, eq
         #x9A89B507    ; csinc x7, x8, x9, lt
         #xDA8FA5CD    ; csneg x13, x14, x15, ge
         #xBA45C080    ; ccmn x4, x5, #0, gt
         #x1A9F97F0    ; cset w16, hi
         #x9B031041    ; madd x1, x2, x3, x4
         #x1B07A0C5    ; msub w5, w6, w7, w8
         #x9B2E3DAC    ; smaddl x12, w13, w14, x15
         #x9BB24E30    ; umaddl x16, w17, w18, x19
         #x9B567EB4    ; smulh x20, x21, x22
         #x9BD97F17    ; umulh x23, x24, x25
         #x9AC30C41    ; sdiv x1, x2, x3
         #x1AC60CA4    ; sdiv w4, w5, w6
         #x9AC90907    ; udiv x7, x8, x9
         #x1ACC096A    ; udiv w10, w11, w12
         ;; values that lowered code computes in fixed widths: the quotient
         ;; 2^63 of INT_MIN / -1, and a bitfield whose mask is all 64 ones
         #xD2F0001B    ; movz x27, #0x8000, lsl #48
         #x9280001C    ; movn x28, #0
         #x9ADC0F7D    ; sdiv x29, x27, x28
         #xD340FDE0    ; lsl x0, x15, #0
         #x9340FE28    ; asr x8, x17, #0
         #xB340FEB3    ; bfxil x19, x21, #0, #64
         #xD28000A1    ; movz x1, #5
         #xD2800002    ; movz x2, #0
         #x8B010042    ; add x2, x2, x1
         #xD1000421    ; sub x1, x1, #1
         #xB5FFFFC1    ; cbnz x1, #-8
         #x94000002    ; bl #8
         #x14000002    ; b #8
         #xD65F03C0    ; ret
         #x10000003)   ; adr x3, #0
   'vector))
(declaim (type (simple-array (unsigned-byte 32) (65)) *prog*))
(defvar *cpu* (make-a64))
(declaim (type a64 *cpu*))

(defun show (r)
  (declare (type (unsigned-byte 8) r))
  (host-write-string "x")
  (host-write-dec r)
  (host-write-string " ")
  (host-write-hex (aref (a64-x *cpu*) r) 16)
  (host-newline))

(define-entry main "main" ()
  (let ((cpu *cpu*))
    (dotimes (i (length *prog*))
      (with-isa (a64) (set-mem 32 (+ +org+ (* 4 i)) (aref *prog* i))))
    (dotimes (r 32)
      (setf (aref (a64-x cpu) r) (wrap 64 (* (+ r 1) #x0123456789ABCDEF))))
    (setf (a64-pc cpu) +org+)
    (let ((n (a64-run cpu (+ +org+ (* 4 (length *prog*))) 100)))
      (host-write-string "ran ")
      (host-write-dec n)
      (host-write-string " exc ")
      (host-write-dec (a64-exc cpu))
      (host-write-string " nzcv ")
      (host-write-dec (a64-nzcv cpu))
      (host-newline))
    (dotimes (r 32) (show r))))

#-ctil (main)
