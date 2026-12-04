;;;; spu2io.lisp - the SPU2 on the IOP: its registers at 1F900000h, its DMA channels 4 and 7, its line 9, its clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SPU2 is src/dev/spu2's description; the IOP ([PS2TEK] "Memory Map",
;;;; "IOP DMA", "IOP Interrupts") maps its 2 KiB of registers ([PS2TEK] says 1
;;;; KB; libsd's and [PCSX2]'s reach 7FFh, IRQINFO at 7C2h for one) at
;;;; 1F900000h (16-bit; a 32-bit access is two, a byte one half of one), gives
;;;; it DMA channel 4 (core 0) and 7 (core 1), whose BCR counts words in blocks
;;;; and whose CHCR bit 0 says to the SPU2, and takes its interrupt on line 9.
;;;; Its time runs at 48 kHz, 768 of the IOP's cycles a sample: it is brought
;;;; up to the IOP's clock at each access, and at the event a DMA waiting on
;;;; AutoDMA's halves is due (the counters' event, iopcnt.lisp).

(in-package :sys.ps2)

(defvar *spu2* (make-spu2))
(defconstant +spu2-cycles+ 768)           ; the IOP's cycles a sample: 36.864 MHz / 48 kHz
(defconstant +iop-spu2-line+ 9)
(declaim (type (unsigned-byte 64) *spu2-last* *spu2-event*))
(defparameter *spu2-last* 0)              ; the IOP cycle the SPU2's time was brought to, a whole sample
(defparameter *spu2-event* #xFFFFFFFFFFFFFFFF) ; the IOP cycle a waiting DMA may go on

(defun iop-spu2-reset ()
  (spu2-reset *spu2*)
  (setq *spu2-last* *iop-cycles* *spu2-event* #xFFFFFFFFFFFFFFFF)
  nil)

(defun iop-spu2-sync ()
  "the SPU2 brought up to the IOP's clock in whole samples; the DMAs that ended done, its interrupt raised, its next
   event set"
  ;; the IOP's clock starts again at its kernel's reset
  (when (< *iop-cycles* *spu2-last*) (setq *spu2-last* *iop-cycles*))
  (let ((n (floor (- *iop-cycles* *spu2-last*) +spu2-cycles+)))
    (declare (type (unsigned-byte 64) n))
    (unless (= n 0)
      (spu2-advance *spu2* (min n #xFFFFFFFF))
      (setq *spu2-last* (+ *spu2-last* (* n +spu2-cycles+)))))
  (let ((e (spu2-take-dma-ends *spu2*)) (i (spu2-take-irq *spu2*)) (w (spu2-to-event *spu2*)))
    (declare (type (unsigned-byte 32) e i w))
    (when (logbitp 0 e) (iop-dma-done 4))
    (when (logbitp 1 e) (iop-dma-done 7))
    (unless (= i 0) (iop-intc-raise +iop-spu2-line+))
    (setq *spu2-event* (if (= w +spu2-never+) #xFFFFFFFFFFFFFFFF (+ *spu2-last* (* w +spu2-cycles+)))))
  (icnt-next-update)
  nil)

(defun iop-spu2-read16 (off)
  (declare (type (unsigned-byte 32) off))
  (iop-spu2-sync)
  (spu2-read16 *spu2* off))

(defun iop-spu2-write16 (off v)
  (declare (type (unsigned-byte 32) off v))
  (iop-spu2-sync)
  (spu2-write16 *spu2* off v)
  (iop-spu2-sync)
  nil)

(defun iop-spu2-dma (core)
  "channel 4 (CORE 0) or 7 (1) started: its BCR's words from MADR to the SPU2 (CHCR bit 0) or back; done at once,
   or when AutoDMA's halves take its last block"
  (declare (type (unsigned-byte 32) core))
  (let* ((ch (if (= core 0) 4 7)) (bcr (aref *iop-dma* (iop-dma-ch-reg ch 1)))
         (words (* (logand bcr #xFFFF) (max 1 (ash bcr -16)))))
    (declare (type (unsigned-byte 32) ch bcr words))
    (iop-spu2-sync)
    (when (= (spu2-dma-start *spu2* core (logand (aref *iop-dma* (iop-dma-ch-reg ch 2)) 1)
                             (iop-flat (logand (aref *iop-dma* (iop-dma-ch-reg ch 0)) #xFFFFFF)) (* 2 words))
             1)
      (iop-dma-done ch))
    (iop-spu2-sync))
  nil)
