;;;; dmawait.lisp - the PS1's CPU and a DMA burst: the instruction after the start sees the transfer complete.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program starts an OTC transfer (channel 6) of 8000h words and loads
;;;; CHCR in its next instruction, as testOtcControlBitsAfterTransfer of the
;;;; dma/otc-test program of [PS1TESTS] does: a console reads 00000002h. A
;;;; burst has no period in which the CPU runs ([PSXSPX] "CPU Operation
;;;; during DMA"), and takes 1 clock for each word ("DMA Transfer Rates",
;;;; without the cycles of the DRAM rows, which the machine does not count).
;;;; A transfer in SyncMode 1 is not a burst: its CHCR.24 stays until its
;;;; event.

(in-package :sys.ps1)

(defvar *fails* 0)

(defun want (what got expected)
  (format t "~56A ~8,'0X~:[  WRONG, want ~8,'0X~;~]~%" what got (= got expected) expected)
  (unless (= got expected) (incf *fails*)))

(defun start-and-load (port madr bcr chcr)
  "the program: store MADR, BCR and CHCR to the channel at PORT, load CHCR in the next instruction; -> the clock
   cycles that the store of CHCR took"
  (let ((cpu *cpu*) (before 0))
    (mips-load-program :r3000a `((sw 4 ,port 8) (sw 5 ,(+ port 4) 8) (sw 6 ,(+ port 8) 8)
                                 (lw 2 ,(+ port 8) 8) (sll 0 0 0))
                       #x1000)
    (mips-reset cpu #x80001000)
    (setf (aref (mips-cop0 cpu) 12) 0
          (aref (mips-gpr cpu) 8) #x1F800000 (aref (mips-gpr cpu) 4) madr (aref (mips-gpr cpu) 5) bcr
          (aref (mips-gpr cpu) 6) chcr (aref (mips-gpr cpu) 2) #xDEAD)
    (r3000a-sys-step cpu) (r3000a-sys-step cpu)
    (setq before *now*)
    (r3000a-sys-step cpu)
    (setq before (- *now* before))
    (r3000a-sys-step cpu) (r3000a-sys-step cpu)
    before))

(defun dmawait-main ()
  (let ((cpu *cpu*))
    (ps1-reset)
    (mips-bus-write32 #x1F8010F0 #x08000800)     ; DPCR: channels 6 and 2
    (mips-bus-write32 #x1F8010F4 #x00C00000)     ; DICR: channel 6's interrupt, the master enable
    ;; OTC, 8000h words that end at 0011FFFCh
    (ram-write32 #x100000 #x11111111)
    (ram-write32 #x11FFFC #x22222222)
    (let ((cycles (start-and-load #x10E0 #x0011FFFC #x8000 #x11000002)))
      (want "OTC 8000h words: CHCR in the next instruction" (aref (mips-gpr cpu) 2) #x00000002)
      (want "OTC 8000h words: the clock during the store" cycles #x8000)
      (want "OTC 8000h words: the first entry" (ram-read32 #x11FFFC) #x11FFF8)
      (want "OTC 8000h words: the last entry" (ram-read32 #x100000) #xFFFFFF)
      (want "OTC 8000h words: DICR's flag 30 and bit 31" (bit-field *dicr* 30 2) 3)
      (want "OTC 8000h words: IRQ3" (bit-at *i-stat* 3) 1))
    ;; channel 2 in SyncMode 1 (1 block of 2 words to GP0, two GP0(00h)): not a burst
    (ram-write32 #x2000 0) (ram-write32 #x2004 0)
    (let ((cycles (start-and-load #x10A0 #x00002000 #x00010002 #x01000201)))
      (want "SyncMode 1: CHCR in the next instruction" (aref (mips-gpr cpu) 2) #x01000201)
      (want "SyncMode 1: the clock during the store" cycles 0))
    (setq *now* (+ *now* 100))
    (run-events)
    (want "SyncMode 1: CHCR after its event" (mips-bus-read32 #x1F8010A8) #x00000201))
  (format t "~D wrong~%" *fails*)
  (unless (= *fails* 0) (error "the PS1's DMA bursts differ from the specification")))

(dmawait-main)
