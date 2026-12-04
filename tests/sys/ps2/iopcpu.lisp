;;;; iopcpu.lisp - tests of the IOP's R3000A in the machine: its memory map, its interrupt controller, the kernel's traps and exceptions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A small IOP program, assembled here for the r3000a model, called by the
;;;; kernel as a guest function and run by IOP-RUN on the machine's bus:
;;;;  - it stores a word in RAM and reads it back through kseg1 and through
;;;;    the RAM's mirror at 2 MiB, and a word through the scratchpad;
;;;;  - it reads a register that is not modelled, and writes and reads the
;;;;    CDVD drive's, outside the registers described (each reads 0, counted);
;;;;  - it unmasks line 3, sets I_CTRL and SR's IEc and Im2, and spins until
;;;;    the handler of line 3 has run: the test raises the line while it
;;;;    spins; the kernel clears the line in I_STAT and calls its handler (a
;;;;    guest function, on the kernel's stack), which counts, keeps its
;;;;    argument and clears the line too, and the program goes on with its
;;;;    registers as they were;
;;;;  - a syscall comes back after itself with its code noted;
;;;;  - it returns 77 to the kernel.
;;;; Then: a function returning with a load in its delay slot gives the
;;;; loaded word; I_CTRL reads once and then 0, and without it a pending
;;;; line does not reach the CPU; a line with no handler is acknowledged,
;;;; nothing called; a handler's 0 leaves its line masked, 1 puts it back;
;;;; the DMA controller's registers keep what is written.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun iop-ram (a) (ram-read32 (+ +iop-flat+ a)))

(defun put-iop (words org)
  (loop for w in words for a from org by 4 do (ram-write32 (+ +iop-flat+ a) w)))

(defparameter *prog*
  (isa.mips:mips-assemble
   :r3000a
   '((lui 8 #x8003)                                   ; t0 = #x80030000, the data
     (sw 4 0 8)
     (lui 9 #xA003) (lw 10 0 9) (sll 0 0 0) (sw 10 4 8)   ; through kseg1
     (lui 9 #x0023) (lw 10 0 9) (sll 0 0 0) (sw 10 8 8)   ; through the mirror at 2 MiB
     (lui 9 #x1F80) (sw 5 #x10 9) (lw 10 #x10 9) (sll 0 0 0) (sw 10 12 8)   ; the scratchpad
     (lui 11 #x1F40) (sb 10 #x2004 11) (lbu 10 #x2005 11) (sll 0 0 0)   ; the CDVD drive's, outside the registers described
     (lui 9 #x1F80) (lw 10 #x1450 9) (sll 0 0 0)      ; a register not modelled
     (ori 9 9 #x1070)                                 ; t1 = I_STAT
     (addiu 10 0 8) (sw 10 4 9)                       ; I_MASK: line 3
     (addiu 10 0 1) (sw 10 8 9)                       ; I_CTRL
     (addiu 10 0 #x401) (mtc0 10 12)                  ; SR: IEc, Im2
     spin (lw 10 #x20 8) (sll 0 0 0) (beq 10 0 spin) (sll 0 0 0)
     (addiu 11 0 #x55) (sw 11 #x18 8)                 ; t0 kept across the interrupt
     (syscall #x123)
     (addiu 11 0 #x66) (sw 11 #x1C 8)                 ; after the syscall
     (jr 31) (addiu 2 0 77))
   #x80020000))

(defparameter *handler*
  (isa.mips:mips-assemble
   :r3000a
   '((lui 8 #x8003) (lw 9 #x20 8) (sll 0 0 0) (addiu 9 9 1) (sw 9 #x20 8)   ; count
     (sw 4 #x24 8)                                                           ; its argument
     (lui 9 #x1F80) (ori 9 9 #x1070) (addiu 10 0 -9) (sw 10 0 9)             ; line 3 cleared
     (addiu 8 0 0)                                                           ; t0 changed
     (jr 31) (addiu 2 0 1))                                                  ; its line back on
   #x80021000))

(defun iopcpu-main ()
  (stage-reset)
  (iop-cpu-reset)
  (put-iop *prog* #x20000)
  (put-iop *handler* #x21000)
  (setf (aref *iop-intr-func* 3) #x80021000 (aref *iop-intr-arg* 3) #xABCD)
  (setq *iop-halt* 0 *iop-io-unknown* 0)
  (iop-call-guest #x80020000 #x12345678 #x9ABCDEF0 #x80040000 +iop-cont-test+)
  (iop-run 200)
  (check "spinning, not stopped" *iop-halt* 0)
  (iop-intc-raise 3)
  (iop-run 1000)
  (check "back to the kernel with 77" (list *iop-halt* *iop-result*) '(1 77))
  (check "RAM, through kseg1, through the mirror"
         (list (iop-ram #x30000) (iop-ram #x30004) (iop-ram #x30008)) '(#x12345678 #x12345678 #x12345678))
  (check "the scratchpad" (list (iop-ram #x3000C) (ram-read32 (+ +iop-spr-flat+ #x10))) '(#x9ABCDEF0 #x9ABCDEF0))
  (check "a register not modelled, and a write and a read of the CDVD drive's: counted" *iop-io-unknown* 3)
  (check "the handler ran once with its argument" (list (iop-ram #x30020) (iop-ram #x30024)) '(1 #xABCD))
  (check "interrupts taken, line 3 cleared" (list *iop-intrs* *iop-istat*) '(1 0))
  (check "the program's registers kept across the interrupt" (iop-ram #x30018) #x55)
  (check "the syscall: noted, and after it" (list *iop-syscalls* *iop-last-syscall* (iop-ram #x3001C))
         '(1 #x123 #x66))
  (check "SR: IEc and Im2 again after the exceptions" (aref (mips-cop0 *iop*) 12) #x401)
  (check "the EE's bus back" *iop-bus* 0)
  ;; a load in the return's delay slot lands before the kernel reads v0
  (setq *iop-halt* 0)
  (put-iop (isa.mips:mips-assemble :r3000a '((lui 8 #x8003) (jr 31) (lw 2 0 8)) #x80023000) #x23000)
  (check "a load in the delay slot of the return: the loaded word" (iop-call #x80023000 0 0 #x80040000 10)
         #x12345678)
  ;; I_CTRL
  (check "I_CTRL: read once, then 0" (list (iop-io-read32 #x1F801078) (iop-io-read32 #x1F801078)) '(1 0))
  (iop-intc-raise 3)
  (check "I_CTRL off: a pending line does not reach Cause.IP2" (ldb (byte 1 10) (aref (mips-cop0 *iop*) 13)) 0)
  (iop-io-write32 #x1F801078 1)
  (check "I_CTRL on: it does" (ldb (byte 1 10) (aref (mips-cop0 *iop*) 13)) 1)
  (iop-io-write32 #x1F801070 (lognot 8))
  ;; a line with no handler: acknowledged, said
  (setq *iop-halt* 0)
  (put-iop (isa.mips:mips-assemble :r3000a '(spin (beq 0 0 spin) (sll 0 0 0)) #x80022000) #x22000)
  (iop-call-guest #x80022000 0 0 #x80040000 +iop-cont-test+)
  (setq *iop-imask* #x28)
  (iop-intc-raise 5)
  (iop-run 50)
  (check "a line with no handler: acknowledged, the mask kept, counted" (list *iop-istat* *iop-imask* *iop-intr-nohandler*)
         '(0 #x28 1))
  ;; a handler's result: 0 leaves its line masked, as intrman's dispatcher does; non-zero puts it back
  (put-iop (isa.mips:mips-assemble :r3000a '((jr 31) (addiu 2 0 0)) #x80024000) #x24000)
  (setf (aref *iop-intr-func* 3) #x80024000)
  (iop-intc-raise 3)
  (iop-run 50)
  (check "a handler returning 0: its line masked after it" (list *iop-istat* *iop-imask*) '(0 #x20))
  (setf (aref *iop-intr-func* 3) #x80021000)
  (setq *iop-imask* #x28)
  (iop-intc-raise 3)
  (iop-run 50)
  (check "a handler returning 1: its line on again" (list *iop-istat* *iop-imask*) '(0 #x28))
  ;; the DMA controller's registers, kept as written ([PS2TEK] "IOP DMA")
  (iop-io-write32 #x1F801540 #x12345) (iop-io-write32 #x1F801544 #x40010) (iop-io-write32 #x1F801570 #x8000)
  (iop-io-write32 #x1F8010A0 7)
  (check "channel 11's MADR and BCR, DPCR2, channel 2's MADR: kept"
         (list (iop-io-read32 #x1F801540) (iop-io-read32 #x1F801544) (iop-io-read32 #x1F801570) (iop-io-read32 #x1F8010A0))
         '(#x12345 #x40010 #x8000 7))
  (iop-io-write32 #x1F801518 #x01000201)
  (check "channel 8 (DEV9) started with no device to take it: it stays started, said" (iop-io-read32 #x1F801518)
         #x01000201)
  nil)

(iopcpu-main)
