;;;; spu2.lisp - tests of the SPU2 on the IOP: its registers on the bus, its DMA channels 4 and 7, its line 9, its clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SPU2 through the IOP's bus and DMA registers, the IOP's clock moved
;;;; by the test:
;;;;  - a program of the test's does libsd's manual transfer ([PS2SDK]
;;;;    iop/sound/libsd/src/voice.c): halfwords to the port at BF9001ACh,
;;;;    ATTR's mode to 1, the wait on STATX.10, the mode back to 0;
;;;;  - the registers by 16, 32 and 8 bits; none counts as not modelled;
;;;;  - channel 4 as libsd starts it (its BCR in blocks of 16 words, CHCR
;;;;    01000201h to the SPU2, 01000200h back): the halfwords moved, CHCR's
;;;;    start bit clear, its flag in DICR and the DMA line 3 ([PS2TEK] "IOP
;;;;    DMA"); channel 7 for core 1, its flag in DICR2;
;;;;  - line 9 when a transfer meets IRQA ([PS2TEK] "IOP Interrupts");
;;;;  - a DMA waiting on AutoDMA's halves: it stays started until the half
;;;;    playing frees, 256 samples of 768 IOP cycles on, the cycle the IOP's
;;;;    next event is set at.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun later (n) (setq *iop-cycles* (+ *iop-cycles* n)) (icnt-due))
(defun rd (a) (iop-io-read32 a))
(defun wr (a v) (iop-io-write32 a v))
(defun rd16 (a) (iop-bus-read 16 a))
(defun wr16 (a v) (iop-bus-write 16 a v))
(defun sram (a n) (loop for k below n collect (aref (spu2-ram *spu2*) (+ a k))))
(defun put-iop (words org)
  (loop for w in words for a from org by 4 do (ram-write32 (+ +iop-flat+ a) w)))
(defun put-halves (a n first)
  (dotimes (k n) (ram-write16 (+ +iop-flat+ a (* 2 k)) (logand (+ first k) #xFFFF))))
(defun halves (a n) (loop for k below n collect (ram-read16 (+ +iop-flat+ a (* 2 k)))))
(defun due-in () (if (= *icnt-next* +rcnt-never+) :never (- *icnt-next* *iop-cycles*)))

(defparameter *manual*
  (isa.mips:mips-assemble
   :r3000a
   '((lui 8 #xBF90)
     (sh 0 #x1A8 8) (ori 9 0 #x2800) (sh 9 #x1AA 8)           ; TSA = 2800h
     (ori 9 0 #x1111) (sh 9 #x1AC 8) (ori 9 0 #x2222) (sh 9 #x1AC 8)
     (ori 9 0 #x3333) (sh 9 #x1AC 8) (ori 9 0 #x4444) (sh 9 #x1AC 8)
     (lhu 9 #x19A 8) (sll 0 0 0) (andi 9 9 #xFFCF) (ori 9 9 #x10) (sh 9 #x19A 8)   ; the mode: by hand
     (lhu 10 #x344 8) (sll 0 0 0) (sw 10 0 4)                 ; STATX then, kept for the test
     wait (lhu 9 #x344 8) (sll 0 0 0) (andi 9 9 #x400) (bne 9 0 wait) (sll 0 0 0)
     (lhu 9 #x19A 8) (sll 0 0 0) (andi 9 9 #xFFCF) (sh 9 #x19A 8)                  ; the mode: none
     (lhu 2 #x344 8) (jr 31) (sll 0 0 0))
   #x80020000))

(defun spu2-test-main ()
  (stage-reset)
  (setq *kern-log* 0)
  (iop-cpu-reset)
  (setq *iop-io-unknown* 0)
  ;; ---- libsd's manual transfer, by a program
  (wr16 #xBF90019A #x8000)
  (put-iop *manual* #x20000)
  (check "the program returns STATX after it: 0" (iop-call #x80020000 #x80030000 0 #x80040000 200) 0)
  (check "its four halfwords are in the sound RAM at 2800h" (sram #x2800 5) '(#x1111 #x2222 #x3333 #x4444 0))
  (check "STATX in the manual mode: bit 7 set, bit 10 clear" (ram-read32 (+ +iop-flat+ #x30000)) #x80)
  (check "ATTR as left, TSA stepped" (list (rd16 #xBF90019A) (rd16 #xBF9001A8) (rd16 #xBF9001AA)) '(#x8000 0 #x2804))
  ;; ---- the widths
  (iop-bus-write 32 #x1F9001A8 #x30000002)
  (check "a 32-bit write is two registers: TSA 23000h" (list (rd16 #x1F9001A8) (rd16 #x1F9001AA) (iop-bus-read 32 #x1F9001A8))
         '(2 #x3000 #x30000002))
  (wr16 #x1F900180 #x1234)
  (iop-bus-write 8 #x1F900181 #xAB)
  (check "a byte is half of one" (list (rd16 #x1F900180) (iop-bus-read 8 #x1F900180) (iop-bus-read 8 #x1F900181))
         '(#xAB34 #x34 #xAB))
  (wr16 #x1F9007C0 #x55)
  (check "the common registers, and core 1's at 400h" (list (rd16 #x1F9007C0) (rd16 #x1F900744)) '(#x55 #x80))
  (check "none of these counted as not modelled" *iop-io-unknown* 0)
  ;; ---- channel 4, as libsd starts it: 100 bytes are 2 blocks of 16 words
  (put-halves #x40000 64 #x100)
  (wr16 #x1F9001A8 0) (wr16 #x1F9001AA #x4000)
  (wr16 #x1F90019A #x8020)
  (wr #x1F8010F4 #x00900000)                                 ; DICR: the master enable, channel 4's
  (setq *iop-istat* 0)
  (wr #x1F8010C0 #x40000) (wr #x1F8010C4 #x00020010)
  (wr #x1F8010C8 #x01000201)
  (check "channel 4 to the SPU2: 64 halfwords at TSA 4000h" (list (sram #x4000 2) (sram #x403F 2)) '((#x100 #x101) (#x13F 0)))
  (check "done: CHCR's start bit clear, DICR's flag 28 and master flag, line 3"
         (list (rd #x1F8010C8) (rd #x1F8010F4) *iop-istat*) '(#x201 #x90900000 8))
  (check "STATX: DMA ready, not running; TSA 4040h" (list (rd16 #x1F900344) (rd16 #x1F9001AA)) '(#x80 #x4040))
  (wr #x1F8010F4 #x10900000)
  (setq *iop-istat* 0)
  (wr16 #x1F90019A #x8000)
  ;; back to the IOP
  (wr16 #x1F9001A8 0) (wr16 #x1F9001AA #x4002)
  (wr16 #x1F90019A #x8030)
  (wr #x1F8010C0 #x50000) (wr #x1F8010C4 #x00010010)
  (wr #x1F8010C8 #x01000200)
  (check "channel 4 from the SPU2: 32 halfwords from 4002h in the IOP's RAM" (list (halves #x50000 2) (halves #x5003E 2))
         '((#x102 #x103) (#x121 0)))
  (check "done the same way" (list (rd #x1F8010C8) (logbitp 28 (rd #x1F8010F4)) *iop-istat*) '(#x200 t 8))
  (wr #x1F8010F4 #x10900000)
  (wr16 #x1F90019A #x8000)
  ;; with its interrupt not enabled in DICR
  (wr #x1F8010F4 #x00800000)
  (setq *iop-istat* 0)
  (wr #x1F8010C8 #x01000201)
  (check "channel 4 not enabled in DICR: done, no flag, no line" (list (rd #x1F8010C8) (rd #x1F8010F4) *iop-istat*)
         '(#x201 #x00800000 0))
  ;; ---- channel 7, core 1: its flag is DICR2's bit 24
  (put-halves #x40000 32 #x700)
  (wr16 #x1F9005A8 1) (wr16 #x1F9005AA 0)
  (wr16 #x1F90059A #x8020)
  (wr #x1F801574 #x00010000)
  (wr #x1F801500 #x40000) (wr #x1F801504 #x00010010)
  (wr #x1F801508 #x01000201)
  (check "channel 7 to core 1's TSA 10000h" (list (sram #x10000 2) (sram #x1001F 2)) '((#x700 #x701) (#x71F 0)))
  (check "done: CHCR's start bit clear, DICR2's flag 24, DICR's master flag, line 3"
         (list (rd #x1F801508) (rd #x1F801574) (rd #x1F8010F4) *iop-istat*) '(#x201 #x01010000 #x80800000 8))
  (wr #x1F801574 #x01010000)
  (wr16 #x1F90059A #x8000)
  (setq *iop-istat* 0)
  ;; ---- line 9 at IRQA
  (wr16 #x1F90019C 0) (wr16 #x1F90019E #x6001)
  (wr16 #x1F90019A #x8040)
  (wr16 #x1F9001A8 0) (wr16 #x1F9001AA #x6000)
  (wr16 #x1F9001AC 1)
  (check "the port below IRQA: no line" *iop-istat* 0)
  (wr16 #x1F9001AC 2)
  (check "the port at IRQA: line 9, IRQINFO 4" (list *iop-istat* (rd16 #x1F9007C2)) '(#x200 4))
  (setq *iop-istat* 0)
  (wr16 #x1F9001AA #x6001) (wr16 #x1F9001AC 3)
  (check "again before ATTR.6 clears it: no line" *iop-istat* 0)
  (wr16 #x1F90019A #x8000)
  (check "ATTR.6 clear: IRQINFO 0" (rd16 #x1F9007C2) 0)
  (wr16 #x1F90019A #x8060)
  (wr16 #x1F9001AA #x6000)
  (wr #x1F8010F4 #x00900000)
  (wr #x1F8010C0 #x40000) (wr #x1F8010C4 #x00010010)
  (wr #x1F8010C8 #x01000201)
  (check "a DMA over IRQA: line 9 beside the DMA line" *iop-istat* #x208)
  (wr #x1F8010F4 #x10900000)
  (wr16 #x1F90019A #x8000)
  (setq *iop-istat* 0)
  ;; ---- AutoDMA: a DMA waits for the half playing, 256 samples of 768 cycles
  (put-halves #x40000 512 #x1000)
  (wr16 #x1F9001B0 1)
  (wr16 #x1F90019A #x8020)
  (wr #x1F8010C0 #x40000) (wr #x1F8010C4 #x00100010)           ; 16 blocks of 16 words: 512 halfwords
  (wr #x1F8010C8 #x01000201)
  (check "a block with both halves free: done at once" (list (rd #x1F8010C8) *iop-istat* (sram #x2000 1) (sram #x2200 1))
         '(#x201 8 (#x1000) (#x1100)))
  (wr #x1F8010F4 #x10900000) (setq *iop-istat* 0)
  (wr #x1F8010C8 #x01000201)
  (check "a second: done at once, in the other half" (list (rd #x1F8010C8) *iop-istat* (sram #x2100 1)) '(#x201 8 (#x1000)))
  (wr #x1F8010F4 #x10900000) (setq *iop-istat* 0)
  (put-halves #x40000 512 #x2000)
  (let ((t0 *spu2-last*))
    (wr #x1F8010C8 #x01000201)
    (check "a third: it stays started, no line, STATX.10 set" (list (rd #x1F8010C8) *iop-istat* (rd16 #x1F900344))
           '(#x01000201 0 #x400))
    (check "the IOP's next event: the cycle the half playing frees, 256 samples on"
           (list (- *spu2-event* t0) (<= *icnt-next* *spu2-event*)) (list (* 256 768) t))
    (later (- *spu2-event* *iop-cycles* 1))
    (check "a cycle before: still started" (list (rd #x1F8010C8) *iop-istat*) '(#x01000201 0))
    (later 1)
    (check "at it: done, its flag and line 3, the block in half 0"
           (list (rd #x1F8010C8) (logbitp 28 (rd #x1F8010F4)) *iop-istat* (sram #x2000 1) (rd16 #x1F900344))
           '(#x201 t 8 (#x2000) #x80)))
  (check "no event of the SPU2 left" *spu2-event* #xFFFFFFFFFFFFFFFF)
  (wr #x1F8010F4 #x10900000) (setq *iop-istat* 0)
  ;; AutoDMA turned off under a waiting DMA: it ends then
  (wr #x1F8010C8 #x01000201)
  (check "a block with both halves filled: it waits" (rd #x1F8010C8) #x01000201)
  (wr16 #x1F9001B0 0)
  (check "ADMAS written 0: it ends, with its flag and line" (list (rd #x1F8010C8) (logbitp 28 (rd #x1F8010F4)) *iop-istat*)
         '(#x201 t 8))
  (check "still none counted as not modelled" *iop-io-unknown* 0)
  ;; ---- the IOP's reset resets it
  (iop-cpu-reset)
  (check "after the IOP's reset: ATTR 0, STATX 80h, no event" (list (rd16 #x1F90019A) (rd16 #x1F900344) *spu2-event*)
         '(0 #x80 #xFFFFFFFFFFFFFFFF))
  nil)

(spu2-test-main)
