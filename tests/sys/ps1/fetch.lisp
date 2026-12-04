;;;; fetch.lisp - the PS1's instruction fetches: RAM, the scratchpad, an I/O port, an address with nothing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program of two instructions, "jr ra" and "nop", is put at an address
;;;; and called there from a caller in the RAM, as the cpu/code-in-io program
;;;; of [PS1TESTS] does. The values are those of [PSXSPX]: the scratchpad "is
;;;; NOT executable. Attempts to jump to this region will cause a bus error
;;;; on the first instruction fetch" ("Memory Map"), the exception code of
;;;; "Bus error on Instruction fetch" is 06h, and a bus error leaves
;;;; BadVaddr as it was ("COP0 - Exception Handling"). The log of a console
;;;; for that program has the exception for the scratchpad, and none for the
;;;; RAM and for channel 0's block and control ports.

(in-package :sys.ps1)

(defvar *fails* 0)

(defun want (what got expected)
  (format t "~52A ~8,'0X~:[  WRONG, want ~8,'0X~;~]~%" what got (= got expected) expected)
  (unless (= got expected) (incf *fails*)))

(defun call-at (target)
  "put the callee at TARGET and call it from 1000h; run 4 steps: the jalr, its slot, and the callee's jr and slot
   (or the entry of the exception and the vector's first two instructions)"
  (let ((cpu *cpu*))
    (dolist (w (mips-assemble :r3000a '((jr 31) (sll 0 0 0)) target))
      (mips-bus-write32 target w)
      (setq target (+ target 4)))
    (mips-load-program :r3000a '((jalr 31 8) (sll 0 0 0) (sll 0 0 0)) #x1000)
    (mips-load-program :r3000a '((sll 0 0 0) (sll 0 0 0) (sll 0 0 0)) #x80)
    (mips-reset cpu #x80001000)
    (setf (aref (mips-cop0 cpu) 12) 0 (aref (mips-cop0 cpu) 13) 0 (aref (mips-cop0 cpu) 14) 0
          (aref (mips-cop0 cpu) 8) #x12345678
          (aref (mips-gpr cpu) 8) (- target 8))
    (dotimes (k 4) (r3000a-sys-step cpu))))

(defun fetch-main ()
  (let ((cpu *cpu*))
    (ps1-reset)
    ;; the RAM: the callee returns
    (call-at #x00002000)
    (want "RAM 00002000h: Cause" (aref (mips-cop0 cpu) 13) 0)
    (want "RAM 00002000h: back at the caller" (mips-pc cpu) #x80001008)
    ;; the scratchpad holds the two words, and its fetch is a bus error
    (dolist (a '(#x1F800000 #x9F800000 #x1F8003F8))
      (call-at a)
      (want (format nil "scratchpad ~8,'0Xh: the word reads back" a) (mips-bus-read32 a) #x03E00008)
      (want (format nil "scratchpad ~8,'0Xh: Cause, ExcCode 6 (IBE)" a) (aref (mips-cop0 cpu) 13) (ash 6 2))
      (want (format nil "scratchpad ~8,'0Xh: EPC" a) (aref (mips-cop0 cpu) 14) a)
      (want (format nil "scratchpad ~8,'0Xh: BadVaddr kept" a) (aref (mips-cop0 cpu) 8) #x12345678)
      (want (format nil "scratchpad ~8,'0Xh: pc in the handler" a) (mips-pc cpu) #x80000084))
    ;; DMA channel 0's block and control ports read the two words back: they run
    (mips-bus-write32 #x1F8010F0 0)
    (call-at #x1F801084)
    (want "DMA0 BCR 1F801084h: the word reads back" (mips-bus-read32 #x1F801084) #x03E00008)
    (want "DMA0 BCR 1F801084h: Cause" (aref (mips-cop0 cpu) 13) 0)
    (want "DMA0 BCR 1F801084h: back at the caller" (mips-pc cpu) #x80001008)
    (mips-bus-write32 #x1F801084 0)
    ;; an address with nothing: a bus error of the fetch (IBE), and of a load (DBE)
    (setf (aref (mips-gpr cpu) 8) #x00800000)
    (mips-load-program :r3000a '((jr 8) (sll 0 0 0)) #x1000)
    (mips-reset cpu #x80001000)
    (setf (aref (mips-cop0 cpu) 13) 0)
    (dotimes (k 3) (r3000a-sys-step cpu))
    (want "fetch at 00800000h: Cause, ExcCode 6 (IBE)" (aref (mips-cop0 cpu) 13) (ash 6 2))
    (want "fetch at 00800000h: EPC" (aref (mips-cop0 cpu) 14) #x00800000)
    (mips-load-program :r3000a '((lw 9 0 8) (sll 0 0 0)) #x1000)
    (mips-reset cpu #x80001000)
    (setf (aref (mips-cop0 cpu) 13) 0)
    (r3000a-sys-step cpu)
    (want "load at 00800000h: Cause, ExcCode 7 (DBE)" (aref (mips-cop0 cpu) 13) (ash 7 2))
    (want "load at 00800000h: EPC" (aref (mips-cop0 cpu) 14) #x80001000))
  (format t "~D wrong~%" *fails*)
  (unless (= *fails* 0) (error "the PS1's instruction fetches differ from the specification")))

(fetch-main)
