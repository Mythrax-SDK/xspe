;;;; exec.lisp - the C bitcode as a guest: the executor, decoder, step and run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after every file with instructions. RV64's shape
;;;; (src/isa/rv64/exec.lisp): one step fetches the 64-bit little-endian
;;;; word at pc, sets npc to pc + 8, runs the instruction (a taken branch
;;;; overwrites npc) and moves npc to pc. An exception is left in cbc-exc
;;;; with pc at the instruction.

(in-package :isa.cbc)

(defun cbc-illegal (cpu insn)
  (declare (type cbc cpu) (type (unsigned-byte 64) insn) (ignore insn))
  (with-isa (cbc) (raise :illegal)))

(define-executor cbc-execute cbc :illegal cbc-illegal)
(define-decoder cbc-decode cbc)

(defun cbc-fetch (addr)
  "the instruction word at ADDR: 64 bits, little-endian"
  (declare (type (unsigned-byte 64) addr))
  (cbc-load 64 addr))

(defun cbc-step (cpu)
  (declare (type cbc cpu))
  (with-isa (cbc)
    (let ((insn (cbc-fetch (insn-pc))))
      (step-begin)
      (cbc-execute cpu insn)
      (when (= (cbc-exc cpu) 0)
        (step-end)))))

;; step until an exception is pending (halt is one) or MAX steps ran; -> the number of steps
(defun cbc-run (cpu max)
  (declare (type cbc cpu) (type (unsigned-byte 32) max))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (or (/= (cbc-exc cpu) 0) (>= n max)) (return n))
      (cbc-step cpu)
      (setq n (+ n 1)))))
