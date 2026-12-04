;;;; asm.lisp - a compile-time assembler of the C bitcode, built from its instructions' records.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; RV64's (src/isa/rv64/asm.lisp). A program is a list: a symbol is a
;;;; label, an integer a raw word, and a list (mnemonic operand...) an
;;;; instruction, its operands in the order of its :asm spec:
;;;;   ((li 1 10) top (addi 1 1 -1) (bnz 1 top) (halt))
;;;; :asm spec items: a field name takes the operand as the field's value
;;;; (a register by number); (simm f) a signed immediate in field f; (rel
;;;; f) a branch target, a label or a byte offset from the instruction.
;;;; Each value must fit its field. All of this is compile-time code.

(in-package :isa.cc)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun cc-asm-insn (mnemonic)
    (or (find-if (lambda (i) (and (insn-asm i) (string-equal (car (insn-asm i)) mnemonic)))
                 (isa-insn-list 'cc))
        (error "cc-assemble: no instruction ~A" mnemonic)))

  (defun cc-signed (v bits what)
    "V as a BITS-bit two's complement field, or an error"
    (unless (and (integerp v) (<= (- (ash 1 (1- bits))) v (1- (ash 1 (1- bits)))))
      (error "cc-assemble: ~A ~S does not fit ~D signed bits" what v bits))
    (ldb (byte bits 0) v))

  (defun cc-asm-fields (insn operands pc labels)
    "the field plist of INSN with OPERANDS at address PC"
    (let ((spec (cdr (insn-asm insn))) (fields nil))
      (unless (= (length spec) (length operands))
        (error "cc-assemble: ~A takes ~D operands" (car (insn-asm insn)) (length spec)))
      (loop for s in spec for v in operands
            do (flet ((put (f x) (setq fields (list* (intern (symbol-name f) :keyword) x fields)))
                      (width (f) (third (find f (insn-fields insn) :key #'first))))
                 (cond
                   ((symbolp s)
                    (unless (and (integerp v) (<= 0 v (1- (ash 1 (width s)))))
                      (error "cc-assemble: ~A ~S does not fit ~D bits" s v (width s)))
                    (put s v))
                   ((eq (car s) 'simm)
                    (put (second s) (cc-signed v (width (second s)) "immediate")))
                   ((eq (car s) 'rel)
                    (let ((target (if (symbolp v)
                                      (or (cdr (assoc v labels)) (error "cc-assemble: no label ~S" v))
                                      (+ pc v))))
                      (unless (zerop (mod (- target pc) 8))
                        (error "cc-assemble: the target ~S is not at an instruction" v))
                      (put (second s) (cc-signed (- target pc) (width (second s)) "branch offset"))))
                   (t (error "cc-assemble: bad :asm item ~S" s)))))
      fields))

  (defun cc-assemble (program origin)
    "the 64-bit words of PROGRAM placed at ORIGIN"
    (let ((labels nil) (pc origin) (words nil))
      (dolist (x program)
        (if (and x (symbolp x)) (push (cons x pc) labels) (incf pc 8)))
      (setq pc origin)
      (dolist (x program (nreverse words))
        (cond ((and x (symbolp x)))
              ((integerp x) (push x words) (incf pc 8))
              (t (let ((insn (cc-asm-insn (symbol-name (car x)))))
                   (push (apply #'isa-encode 'cc (insn-name insn)
                                (cc-asm-fields insn (cdr x) pc labels))
                         words)
                   (incf pc 8)))))))

  (defun cc-load-program (program origin)
    "assemble PROGRAM at ORIGIN into guest memory (little-endian words); -> the address after it"
    (let ((at origin))
      (dolist (w (cc-assemble program origin) at)
        (cc-store 64 at w)
        (setq at (+ at 8))))))
