;;;; spu2.lisp - the SPU2's registers, its 2 MiB of sound RAM, its transfers and its interrupt: two cores, as the PS2's IOP has them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PS2TEK] "SPU2 AutoDMA"; [PCSX2] pcsx2/SPU2 (regs.h, defs.h, spu2sys.cpp,
;;;; Dma.cpp, spu2.cpp: read, not copied); [PS2SDK] iop/sound/libsd (voice.c,
;;;; freesd.c, block.c, spu2regs.h) and common/include/libsd-common.h for how
;;;; the IOP drives it.
;;;;
;;;; - The registers: 2 KiB of 16-bit registers, core 0's at 000h-3FFh and
;;;;   core 1's at 400h-75Fh, the common ones (master volumes, S/PDIF, its
;;;;   interrupt flags) at 760h-7FFh. Each core: ATTR at 19Ah (bit 6 the
;;;;   interrupt's enable, bits 4-5 the transfer mode: 1 by hand, 2 a DMA
;;;;   write, 3 a DMA read), IRQA at 19Ch/19Eh and TSA at 1A8h/1AAh (high and
;;;;   low halves of a 20-bit address in halfwords), STD at 1ACh (the
;;;;   transfer port), ADMAS at 1B0h, STATX at 344h. A register keeps what is
;;;;   written; the ones below act on it.
;;;; - The sound RAM: 2 MiB, 2^20 halfwords. A halfword written to STD goes
;;;;   to TSA, which steps (the manual transfer libsd waits on with STATX.10,
;;;;   which it finds clear: here the port takes each halfword at once).
;;;; - DMA, the IOP's channel 4 for core 0 and 7 for core 1: a write takes the
;;;;   halfwords from IOP memory to TSA on, a read gives them back; TSA steps.
;;;;   STATX.10 is set while a DMA runs; at its end STATX.7, DMA ready, is set
;;;;   again when ATTR asks for DMA. A write of ATTR that turns DMA off clears
;;;;   STATX.7 unless a DMA runs; one that turns it on sets it ([PCSX2]
;;;;   spu2sys.cpp's ATTR, Dma.cpp, spu2.cpp's interruptDMA4/7). A plain DMA
;;;;   moves its data at once here.
;;;; - AutoDMA (ADMAS bit 0 for core 0, bit 1 for core 1): DMA writes go to the
;;;;   core's input double buffer (MEMIN) in blocks of 512 halfwords, the first
;;;;   256 to the left buffer, the rest to the right one (2000h + 400h core +
;;;;   100h half, the right ones 200h above), one block a free half ([PS2TEK]
;;;;   "SPU2 AutoDMA"). The half being played frees after 256 samples (48 kHz)
;;;;   and the other plays next, so a DMA of more blocks than free halves ends
;;;;   as they free: the pace is this description's own reading of "double-
;;;;   buffered" *(unverified: no source at hand gives when a half frees)*.
;;;;   Writing ADMAS without the core's bit stops it: its halves free, a DMA
;;;;   waiting on them ends.
;;;; - The interrupt: a transfer's halfword at a core's IRQA, with its ATTR.6,
;;;;   sets the core's bit in IRQINFO (7C2h: 4 for core 0, 8 for core 1) and
;;;;   raises the SPU2's line, once until ATTR.6 is cleared, which clears the bit
;;;;   ([PCSX2] spu2sys.cpp's SetIrqCall and ATTR; [PS2SDK] freesd.c's
;;;;   Spu2Interrupt reads IRQINFO and clears ATTR.6 so). [PCSX2]'s DMA meets
;;;;   an IRQA strictly inside its span only, and raises the line at the next
;;;;   sample; here every halfword moved counts, the first too, and the line
;;;;   rises at once *(unverified which the hardware does)*.
;;;; Not described yet: the voices, the effects and the mixer, so KON and KOFF
;;;; start nothing, ENDX reads 0 after the reset ([PCSX2] gives FFFFFFh, the
;;;; voices' state) and MEMIN is played only as a clock for AutoDMA.
;;;;
;;;; The machine maps the registers, gives each channel's DMA to SPU2-DMA-START,
;;;; moves the SPU2's time in samples (SPU2-ADVANCE, SPU2-TO-EVENT), and takes
;;;; the DMA ends and the interrupts (SPU2-TAKE-DMA-ENDS, SPU2-TAKE-IRQ).

(in-package :dev.spu2)

(defconstant +spu2-never+ #xFFFFFFFF)
(defconstant +spu2-ram-words+ #x100000)

(defstruct (spu2 (:conc-name spu2-))
  (ram (make-array #x100000 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (1048576)))
  (regs (make-array #x400 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (1024)))
  (tsa (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  ;; AutoDMA, a core each: the halves holding a block (a bit each), the half playing and the samples it has
  ;; left (0: none plays), the half the next block fills, and a DMA waiting for a free half (its flat source and
  ;; the halfwords left)
  (filled (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (play (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (left (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (fill (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (src (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (pending (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (irq 0 :type (unsigned-byte 32))         ; the cores whose interrupt came, a bit each
  (dma-ends 0 :type (unsigned-byte 32)))   ; the cores whose waiting DMA ended, a bit each

;; registers, by their halfword index: a core's at its base (0 or 200h) + these
(defconstant +r-attr+ #xCD)
(defconstant +r-irqa-hi+ #xCE)
(defconstant +r-irqa-lo+ #xCF)
(defconstant +r-tsa-hi+ #xD4)
(defconstant +r-tsa-lo+ #xD5)
(defconstant +r-std+ #xD6)
(defconstant +r-admas+ #xD8)
(defconstant +r-endx-hi+ #x1A0)
(defconstant +r-endx-lo+ #x1A1)
(defconstant +r-statx+ #x1A2)
(defconstant +r-irqinfo+ #x3E1)          ; 7C2h, common

(defmacro spu2-reg (s i) `(aref (spu2-regs ,s) ,i))

(defun spu2-statx (s core)
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (spu2-reg s (+ (* core #x200) +r-statx+)))

(defun set-statx (s core v)
  (declare (type spu2 s) (type (unsigned-byte 32) core v))
  (setf (spu2-reg s (+ (* core #x200) +r-statx+)) (logand v #xFFFF))
  nil)

(defun dma-mode (s core)
  "the core's transfer mode, ATTR bits 4-5"
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (ldb (byte 2 4) (spu2-reg s (+ (* core #x200) +r-attr+))))

(defun spu2-reset (s)
  "the SPU2 at the IOP's reset: registers 0 but STATX's DMA ready, no transfer, no AutoDMA"
  (declare (type spu2 s))
  (dotimes (i #x400) (setf (spu2-reg s i) 0))
  (dotimes (c 2)
    (set-statx s c #x80)
    (setf (aref (spu2-tsa s) c) 0 (aref (spu2-filled s) c) 0 (aref (spu2-play s) c) 0 (aref (spu2-left s) c) 0
          (aref (spu2-fill s) c) 0 (aref (spu2-src s) c) 0 (aref (spu2-pending s) c) 0))
  (setf (spu2-irq s) 0 (spu2-dma-ends s) 0)
  nil)

(defun irqa (s core)
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (let ((b (* core #x200)))
    (logand (logior (ash (spu2-reg s (+ b +r-irqa-hi+)) 16) (spu2-reg s (+ b +r-irqa-lo+))) #xFFFFF)))

(defun touch (s a)
  "a transfer reached halfword A: the interrupt of a core whose IRQA it is, enabled and not already flagged"
  (declare (type spu2 s) (type (unsigned-byte 32) a))
  (dotimes (c 2)
    (when (and (logbitp 6 (spu2-reg s (+ (* c #x200) +r-attr+))) (= (irqa s c) a)
               (not (logbitp (+ c 2) (spu2-reg s +r-irqinfo+))))
      (setf (spu2-reg s +r-irqinfo+) (logior (spu2-reg s +r-irqinfo+) (ash 4 c))
            (spu2-irq s) (logior (spu2-irq s) (ash 1 c)))))
  nil)

(defun put (s core h)
  "halfword H to the core's TSA, which steps"
  (declare (type spu2 s) (type (unsigned-byte 32) core h))
  (let ((a (aref (spu2-tsa s) core)))
    (setf (aref (spu2-ram s) a) (logand h #xFFFF))
    (touch s a)
    (setf (aref (spu2-tsa s) core) (logand (+ a 1) #xFFFFF)))
  nil)

(defun spu2-read16 (s off)
  "the register at byte offset OFF (even, 0-7FEh)"
  (declare (type spu2 s) (type (unsigned-byte 32) off))
  (let* ((i (ash (logand off #x7FE) -1)) (core (if (and (>= i #x200) (< i #x3B0)) 1 0)) (o (- i (* core #x200))))
    (declare (type (unsigned-byte 32) i core o))
    (cond ((and (< i #x3B0) (= o +r-tsa-hi+)) (ash (aref (spu2-tsa s) core) -16))
          ((and (< i #x3B0) (= o +r-tsa-lo+)) (logand (aref (spu2-tsa s) core) #xFFFF))
          (t (spu2-reg s i)))))

(defun attr-write (s core v)
  (declare (type spu2 s) (type (unsigned-byte 32) core v))
  (let* ((a (+ (* core #x200) +r-attr+)) (old (ldb (byte 2 4) (spu2-reg s a))) (new (ldb (byte 2 4) v))
         (st (spu2-statx s core)))
    (declare (type (unsigned-byte 32) a old new st))
    (setf (spu2-reg s a) (logand v #xFFFF))
    (unless (logbitp 6 v)
      (setf (spu2-reg s +r-irqinfo+) (logand (spu2-reg s +r-irqinfo+) (lognot (ash 4 core)) #xFFFF)))
    (cond ((and (= new 0) (not (logbitp 10 st))) (set-statx s core (logand st (lognot #x80))))
          ((and (= old 0) (/= new 0)) (set-statx s core (logior st #x80)))))
  nil)

(defun adma-on-p (s core)
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (logbitp core (spu2-reg s (+ (* core #x200) +r-admas+))))

(defun dma-end (s core)
  "a DMA of the core ended: STATX.10 clear, STATX.7 set when ATTR asks for DMA"
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (let ((st (logand (spu2-statx s core) (lognot #x400))))
    (set-statx s core (if (/= (dma-mode s core) 0) (logior st #x80) st)))
  nil)

(defun adma-stop (s core)
  "AutoDMA off: the halves free, nothing plays, a DMA waiting on them ends"
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (setf (aref (spu2-filled s) core) 0 (aref (spu2-left s) core) 0 (aref (spu2-fill s) core) 0)
  (unless (= (aref (spu2-pending s) core) 0)
    (setf (aref (spu2-pending s) core) 0 (spu2-dma-ends s) (logior (spu2-dma-ends s) (ash 1 core)))
    (dma-end s core))
  nil)

(defun spu2-write16 (s off v)
  "a write of V to the register at byte offset OFF (even, 0-7FEh)"
  (declare (type spu2 s) (type (unsigned-byte 32) off v))
  (let* ((i (ash (logand off #x7FE) -1)) (core (if (and (>= i #x200) (< i #x3B0)) 1 0)) (o (- i (* core #x200)))
         (h (logand v #xFFFF)))
    (declare (type (unsigned-byte 32) i core o h))
    (cond ((>= i #x3B0) (setf (spu2-reg s i) h))
          ((= o +r-attr+) (attr-write s core h))
          ((= o +r-tsa-hi+)
           (setf (aref (spu2-tsa s) core) (logior (ash (logand h #xF) 16) (logand (aref (spu2-tsa s) core) #xFFFF))))
          ((= o +r-tsa-lo+)
           (setf (aref (spu2-tsa s) core) (logior (logand (aref (spu2-tsa s) core) #xF0000) h)))
          ((= o +r-std+) (put s core h))
          ((= o +r-admas+)
           (setf (spu2-reg s i) h)
           (unless (logbitp core h) (adma-stop s core)))
          ((or (= o +r-endx-hi+) (= o +r-endx-lo+)) (setf (spu2-reg s i) 0))   ; written: the flags clear
          ((= o +r-statx+))                                               ; read-only here
          (t (setf (spu2-reg s i) h))))
  nil)

(defun adma-fill (s core)
  "blocks of the DMA waiting on the core's AutoDMA into its free halves; the DMA ends with its last halfword"
  (declare (type spu2 s) (type (unsigned-byte 32) core))
  (loop
    (let ((half (aref (spu2-fill s) core)) (n (aref (spu2-pending s) core)))
      (declare (type (unsigned-byte 32) half n))
      (when (or (= n 0) (logbitp half (aref (spu2-filled s) core))) (return))
      (let ((src (aref (spu2-src s) core)) (k (min n 512))
            (lbase (+ #x2000 (* core #x400) (* half #x100))))
        (declare (type (unsigned-byte 32) src k lbase))
        (dotimes (j k)
          (let ((a (if (< j 256) (+ lbase j) (+ lbase #x200 (- j 256)))))
            (setf (aref (spu2-ram s) a) (mem-read 16 (+ src (* 2 j)) :le))
            (touch s a)))
        (setf (aref (spu2-src s) core) (+ src (* 2 k)) (aref (spu2-pending s) core) (- n k)
              (aref (spu2-filled s) core) (logior (aref (spu2-filled s) core) (ash 1 half))
              (aref (spu2-fill s) core) (logxor half 1))
        ;; nothing playing: this half starts
        (when (= (aref (spu2-left s) core) 0)
          (setf (aref (spu2-play s) core) half (aref (spu2-left s) core) 256))
        (when (= (aref (spu2-pending s) core) 0)
          (setf (spu2-dma-ends s) (logior (spu2-dma-ends s) (ash 1 core)))
          (dma-end s core)))))
  nil)

(defun spu2-dma-start (s core write src n)
  "the core's DMA (channel 4 or 7) of N halfwords: WRITE 1 from the flat address SRC to the SPU2, 0 back to it
   -> 1 when it ended at once, 0 when it waits for AutoDMA's halves (SPU2-TAKE-DMA-ENDS says when it ends)"
  (declare (type spu2 s) (type (unsigned-byte 32) core write src n))
  (set-statx s core (logior (logand (spu2-statx s core) (lognot #x80)) #x400))
  (cond ((and (= write 1) (adma-on-p s core))
         (setf (aref (spu2-src s) core) src (aref (spu2-pending s) core) n)
         (adma-fill s core)
         (if (= (aref (spu2-pending s) core) 0)
             (progn (setf (spu2-dma-ends s) (logand (spu2-dma-ends s) (lognot (ash 1 core)))) 1)
             0))
        ((= write 1)
         (dotimes (j n) (put s core (mem-read 16 (+ src (* 2 j)) :le)))
         (dma-end s core)
         1)
        (t
         (dotimes (j n)
           (let ((a (aref (spu2-tsa s) core)))
             (mem-write 16 (+ src (* 2 j)) (aref (spu2-ram s) a) :le)
             (touch s a)
             (setf (aref (spu2-tsa s) core) (logand (+ a 1) #xFFFFF))))
         (dma-end s core)
         1)))

(defun spu2-advance (s samples)
  "SAMPLES of the SPU2's time (48 kHz): AutoDMA's halves played, freed, and filled from a waiting DMA"
  (declare (type spu2 s) (type (unsigned-byte 32) samples))
  (dotimes (c 2)
    (let ((n samples))
      (declare (type (unsigned-byte 32) n))
      (loop while (and (> n 0) (> (aref (spu2-left s) c) 0)) do
        (let ((k (min n (aref (spu2-left s) c))))
          (declare (type (unsigned-byte 32) k))
          (setf (aref (spu2-left s) c) (- (aref (spu2-left s) c) k))
          (setq n (- n k))
          (when (= (aref (spu2-left s) c) 0)
            ;; the half played frees; the other plays if it holds a block
            (let ((h (aref (spu2-play s) c)))
              (setf (aref (spu2-filled s) c) (logand (aref (spu2-filled s) c) (lognot (ash 1 h))))
              (when (logbitp (logxor h 1) (aref (spu2-filled s) c))
                (setf (aref (spu2-play s) c) (logxor h 1) (aref (spu2-left s) c) 256)))
            (adma-fill s c))))))
  nil)

(defun spu2-to-event (s)
  "the samples until a waiting DMA can go on (a half frees), or +SPU2-NEVER+"
  (declare (type spu2 s))
  (let ((w +spu2-never+))
    (declare (type (unsigned-byte 32) w))
    (dotimes (c 2)
      (when (and (> (aref (spu2-pending s) c) 0) (> (aref (spu2-left s) c) 0))
        (setq w (min w (aref (spu2-left s) c)))))
    w))

(defun spu2-take-irq (s)
  "the cores whose interrupt came since the last call, a bit each"
  (declare (type spu2 s))
  (let ((v (spu2-irq s))) (setf (spu2-irq s) 0) v))

(defun spu2-take-dma-ends (s)
  "the cores whose waiting DMA ended since the last call, a bit each"
  (declare (type spu2 s))
  (let ((v (spu2-dma-ends s))) (setf (spu2-dma-ends s) 0) v))
