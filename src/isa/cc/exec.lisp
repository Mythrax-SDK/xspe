;;;; exec.lisp - the C bitcode as a guest: the executor, decoder, step and run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after every file with instructions. RV64's shape
;;;; (src/isa/rv64/exec.lisp): one step fetches the 64-bit little-endian
;;;; word at pc, sets npc to pc + 8, runs the instruction (a taken branch
;;;; overwrites npc) and moves npc to pc. An exception is left in cc-exc
;;;; with pc at the instruction.

(in-package :isa.cc)

(defun cc-illegal (cpu insn)
  (declare (type cc cpu) (type (unsigned-byte 64) insn) (ignore insn))
  (with-isa (cc) (raise :illegal)))

(define-executor cc-execute cc :illegal cc-illegal)
(define-decoder cc-decode cc)

(defun cc-fetch (addr)
  "the instruction word at ADDR: 64 bits, little-endian"
  (declare (type (unsigned-byte 64) addr))
  (cc-load 64 addr))

(defun cc-step (cpu)
  (declare (type cc cpu))
  (with-isa (cc)
    (let ((insn (cc-fetch (insn-pc))))
      (step-begin)
      (cc-execute cpu insn)
      (when (= (cc-exc cpu) 0)
        (step-end)))))

;; step until an exception is pending (halt is one) or MAX steps ran; -> the number of steps
(defun cc-run (cpu max)
  (declare (type cc cpu) (type (unsigned-byte 32) max))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (or (/= (cc-exc cpu) 0) (>= n max)) (return n))
      (cc-step cpu)
      (setq n (+ n 1)))))
