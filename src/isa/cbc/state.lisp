;;;; state.lisp - the C bitcode's state, its encodings' shapes and DEFCC.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The bitcode is ours: this file and README.md are its specification.
;;;; It is what tools/xcc lowers C to, after C's types are gone: a value is
;;;; an integer of 8, 16, 32 or 64 bits (a pointer is the target's
;;;; integer), a struct is offsets, a bit-field is shifts and masks.
;;;;
;;;; State: 256 registers of 64 bits, the pc, and a pending exception. A
;;;; register that holds a W-bit value holds it zero-extended: every
;;;; instruction of width W reads the low W bits of its sources and writes
;;;; a result below 2^W. Three registers have a use the instructions know
;;;; (flow.lisp): r254 takes the return address of a call. The stack and
;;;; frame pointers (r255, r253) are tools/xcc's convention only.
;;;;
;;;; An instruction is one 64-bit little-endian word, MSB first:
;;;;
;;;;   op:8 w:4 0:4 d:16 a:16 b:16
;;;;
;;;; w is the width (0 8 bits, 1 16, 2 32, 3 64; 0 where the instruction
;;;; has none). d, a and b each hold a register number in their low 8 bits
;;;; with the high 8 zero, or an immediate: b a signed 16-bit one (addi,
;;;; loads), d a signed 16-bit one (stores), a and b together a signed
;;;; 32-bit one (li, lih, branches, calls). A word that is no instruction
;;;; raises :illegal.

(in-package :isa.cbc)

(defisa cbc :width 64 :endian :little :state cbc
  :doc "the C bitcode: what tools/xcc lowers C to (src/isa/cbc/README.md)")

(defstruct (cbc (:conc-name cbc-))
  (r (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (256)))
  (pc 0 :type (unsigned-byte 64))       ; the instruction being executed
  (npc 0 :type (unsigned-byte 64))      ; the next one (a taken branch writes it)
  (exc 0 :type (unsigned-byte 8)))      ; a pending exception, polled by the run loop

;;; pending exceptions (cbc-exc)
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)           ; no instruction has this encoding
(defconstant +exc-divide+ 2)            ; a division by zero, which C leaves undefined
(defconstant +exc-halt+ 3)              ; the halt instruction: the program is done

;;; the registers with a use
(defconstant +reg-fp+ 253)
(defconstant +reg-lr+ 254)
(defconstant +reg-sp+ 255)

(defexceptions cbc :place (cbc-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:divide-error +exc-divide+) (:breakpoint +exc-halt+)))
(defregs cbc (gpr :count 256 :width 64 :role :gpr :slot cbc-r))
(defcontrol cbc :pc (cbc-pc cpu) :npc (cbc-npc cpu) :addr-width 64 :insn-bytes 8 :rel-base :pc)
(defmem cbc :order :le :addr-width 64)

;; an N-bit access at address A for code outside an instruction (loaders, tests)
(defmacro cbc-load (n a) `(with-isa (cbc) (mem ,n ,a)))
(defmacro cbc-store (n a v) `(with-isa (cbc) (set-mem ,n ,a ,v)))

;;; ---- the shapes of an encoding -------------------------------------------------------
;;; Each takes the opcode and the width code as bit strings.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun cbc-bits (value n)
    "VALUE as N binary digits"
    (format nil "~v,'0B" n value))
  (defun cbc-shape (shape op w)
    "the encoding string of SHAPE for opcode OP and width code W"
    (let ((head (format nil "~A ~A 0000 " (cbc-bits op 8) (cbc-bits w 4))))
      (concatenate 'string head
        (ecase shape
          (:dab "00000000 rd:8 00000000 ra:8 00000000 rb:8")     ; rd <- ra op rb
          (:da  "00000000 rd:8 00000000 ra:8 0000000000000000")  ; rd <- op ra
          (:dai "00000000 rd:8 00000000 ra:8 imm:16")            ; rd <- ra op imm, a load
          (:iab "imm:16 00000000 ra:8 00000000 rb:8")            ; a store
          (:di  "00000000 rd:8 imm:32")                          ; rd <- imm
          (:ai  "00000000 ra:8 imm:32")                          ; a branch on ra
          (:i   "0000000000000000 imm:32")                       ; a branch, a call
          (:a   "0000000000000000 00000000 ra:8 0000000000000000") ; a jump through ra
          (:none "0000000000000000 0000000000000000 0000000000000000")))))
  (defun cbc-width-name (name bits)
    (intern (format nil "~A~D" (symbol-name name) bits) :isa.cbc)))

;; (defcbc name op shape (:asm ...) (:doc ...) body...): one instruction with no width
(defmacro defcbc (name op shape &rest options-and-body)
  `(definsn cbc ,name ,(cbc-shape shape op 0) ,@options-and-body))

;; (defcbcw name op shape (:asm "name" ...) (:doc ...) body...): the instruction at each
;; width, NAME8 NAME16 NAME32 NAME64, with W bound to the width in bits in the body and
;; the mnemonic followed by the width; W is replaced in the body as the macro expands
(defmacro defcbcw (name op shape (asm-key mnemonic &rest operands) doc &body body)
  (declare (ignore asm-key))
  `(progn
     ,@(loop for bits in '(8 16 32 64) for code from 0
             collect `(definsn cbc ,(cbc-width-name name bits) ,(cbc-shape shape op code)
                        (:asm ,(format nil "~A~D" mnemonic bits) ,@operands)
                        ,doc
                        ,@(subst bits 'w body)))))

;; a source register's W-bit value, and its value as a signed integer
(defmacro src (w r) `(wrap ,w (reg gpr ,r)))
(defmacro ssrc (w r) `(sext ,w (reg gpr ,r)))
;; a W-bit result into rd, zero-extended
(defmacro dst (w v) `(set-reg gpr rd (wrap ,w ,v)))
