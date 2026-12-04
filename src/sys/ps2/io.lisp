;;;; io.lisp - the EE's registers at #x10000000: INTC, timers, GIF, VIF and DMAC registers, FIFOs, SIF, the debug console.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EEUM] "Register Map", ps2tek [PS2TEK] "EE Registers". The registers
;;;; are words in *IO* (the 64 KiB from #x10000000), read and written as
;;;; stored except where a device gives them meaning:
;;;;
;;;;   #x10000000 + #x800 n  timer n: COUNT +0, MODE +#x10, COMP +#x20, HOLD +#x30
;;;;   #x10003000            GIF: CTRL, MODE, STAT (+#x20) ...
;;;;   #x10003800 / 3C00     VIF0 / VIF1 registers (vif.lisp)
;;;;   #x10004000 / 5000     VIF0 / VIF1 FIFO, #x10006000 the GIF FIFO (PATH3):
;;;;                         128-bit writes
;;;;   #x10008000 ...        DMA channels (dmac.lisp), #x1000E000 the DMAC's
;;;;                         D_CTRL D_STAT D_PCR D_SQWC D_RBSR D_RBOR D_STADR
;;;;   #x1000F000 I_STAT     INTC: write 1 clears; #x1000F010 I_MASK: write 1 toggles
;;;;   #x1000F180            KPUTCHAR: a character to the debug console
;;;;   #x1000F200 ...        SIF: MSCOM SMCOM MSFLG SMFLG CTRL
;;;;   #x1000F520 D_ENABLER, #x1000F590 D_ENABLEW (its write side)
;;;;
;;;; INTC [EEUM] "INTC": the lines 0 GS, 1 SBUS, 2 VBLANK start, 3 VBLANK
;;;; end, 4 VIF0, 5 VIF1, 6 VU0, 7 VU1, 8 IPU, 9-12 timers 0-3, 13 SFIFO,
;;;; 14 VU0 watchdog; the EE's INT0 (Cause.IP2) is I_STAT & I_MASK /= 0.
;;;;
;;;; Timers [EEUM] "Timer": COUNT counts BUSCLK (the EE's clock / 2), /16,
;;;; /256 or H-blanks (MODE.CLKS) while MODE.CUE; COMP with MODE.CMPE
;;;; interrupts (EQUF) and with ZRET clears the count; the overflow past
;;;; #xFFFF with OVFE interrupts (OVFF); writing 1 to EQUF/OVFF clears
;;;; them. The count is computed from the cycle it was last set at, so a
;;;; timer costs nothing between its events. Gates (GATE/GATS/GATM) are not
;;;; modelled.

(in-package :sys.ps2)

(declaim (type (simple-array (unsigned-byte 32) (16384)) *io*)
         (type (unsigned-byte 32) *intc-stat* *intc-mask*)
         (type (unsigned-byte 64) *ee-cycles*)
         (type gsm *gsm*))
(defparameter *io* (make-array 16384 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *intc-stat* 0)
(defparameter *intc-mask* 0)
(defparameter *ee-cycles* 0)            ; the virtual clock: EE cycles since the reset
(defvar *gsm* (make-gsm))

(defconstant +ee-hz+ 294912000)
(defconstant +hsync-cycles+ 18743)       ; an NTSC line: 294.912 MHz / 15734.26 Hz

(defmacro io-reg (p) `(aref *io* (ldb (byte 14 2) ,p)))

;; INTC's interrupt (INT0) and a program polling I_STAT. A program may poll I_STAT for a line whose handler
;; is installed and enabled (libgraph's sceGsSyncV without a callback waits so for VBLANK start, interrupts
;; on), and the kernel's handler clears the line's bit. On the console the loop spends its time in the
;; uncached read of I_STAT: the line rises while the read is on the bus, the read returns it set, and the
;; core takes the interrupt once the load is done, so the handler runs and the loop then sees the bit. Here
;; time moves between instructions, so the core takes INT0 after the first instruction that reads I_STAT
;; with the line set and enabled, or +INTC-LATENCY+ cycles after the line rose, whichever comes first (the
;; EE single-steps meanwhile, run.lisp): a polling loop of up to 32 instructions sees every rise. PCSX2's
;; R5900.cpp too takes INT0 later, 4 cycles after, at the end of the running block. The DMAC's INT1 is
;; taken at once.
(defconstant +intc-latency+ 64)
(declaim (type (unsigned-byte 64) *intc-due*))
(defparameter *intc-due* 0)             ; the cycle from which INT0 is taken (kern.lisp's KERN-INTERRUPTS)

(defun intc-waiting-p ()
  "is an enabled INTC line set whose interrupt is not due yet"
  (and (/= (logand *intc-stat* *intc-mask*) 0) (> *intc-due* *ee-cycles*)))

(defun intc-raise (line)
  "INTC line LINE is asserted: its I_STAT bit; when it rises, INT0 waits (+INTC-LATENCY+)"
  (declare (type (unsigned-byte 8) line))
  (unless (logbitp line *intc-stat*)
    (setq *intc-due* (+ *ee-cycles* +intc-latency+)))
  (setq *intc-stat* (logior *intc-stat* (ash 1 line)))
  nil)

;;; ---- timers -------------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 64) (4)) *tm-base-cycle*)
         (type (simple-array (unsigned-byte 32) (4)) *tm-base-count* *tm-mode* *tm-comp* *tm-hold*))
(defparameter *tm-base-cycle* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *tm-base-count* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *tm-mode* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *tm-comp* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *tm-hold* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

(defun tm-div (n)
  "EE cycles per count of timer N"
  (declare (type (unsigned-byte 8) n))
  (case (logand (aref *tm-mode* n) 3) (0 2) (1 32) (2 512) (t +hsync-cycles+)))

(defun tm-count (n)
  "timer N's count now (unwrapped: past #xFFFF until its event is handled)"
  (declare (type (unsigned-byte 8) n))
  (if (logbitp 7 (aref *tm-mode* n))
      (+ (aref *tm-base-count* n) (floor (- *ee-cycles* (aref *tm-base-cycle* n)) (tm-div n)))
      (aref *tm-base-count* n)))

(defun tm-rebase (n count)
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 32) count))
  (setf (aref *tm-base-count* n) (logand count #xFFFF) (aref *tm-base-cycle* n) *ee-cycles*)
  nil)

(defun tm-next-event (n)
  "the cycle of timer N's next compare or overflow event, or #xFFFFFFFFFFFFFFFF"
  (declare (type (unsigned-byte 8) n))
  (let ((mode (aref *tm-mode* n)) (best #xFFFFFFFFFFFFFFFF))
    (declare (type (unsigned-byte 64) best))
    (when (logbitp 7 mode)
      (let ((c (tm-count n)) (div (tm-div n)) (base (aref *tm-base-count* n)) (bc (aref *tm-base-cycle* n)))
        (when (and (logbitp 8 mode) (< c (aref *tm-comp* n)))
          (setq best (min best (+ bc (* div (- (aref *tm-comp* n) base))))))
        (when (logbitp 9 mode)
          (setq best (min best (+ bc (* div (- #x10000 base))))))))
    best))

(defun timers-update ()
  "the timer events due by now: flags, interrupts, ZRET and wrap"
  (dotimes (n 4)
    (let ((mode (aref *tm-mode* n)))
      (when (logbitp 7 mode)
        (let ((c (tm-count n)) (comp (aref *tm-comp* n)))
          (when (and (logbitp 8 mode) (>= c comp)
                     (< (aref *tm-base-count* n) comp))
            (setf (aref *tm-mode* n) (logior (aref *tm-mode* n) #x400))
            (intc-raise (+ 9 n))
            (when (logbitp 6 mode)              ; ZRET: the count restarts at each COMP (PCSX2's counter -= target)
              (tm-rebase n (mod (- c comp) (max 1 comp)))
              (setq c (tm-count n))))
          (when (> c #xFFFF)
            (when (logbitp 9 mode)
              (setf (aref *tm-mode* n) (logior (aref *tm-mode* n) #x800))
              (intc-raise (+ 9 n)))
            (tm-rebase n (logand c #xFFFF)))))))
  nil)

(defun timers-next-event ()
  (min (tm-next-event 0) (tm-next-event 1) (tm-next-event 2) (tm-next-event 3)))

(defun timer-read (p)
  (declare (type (unsigned-byte 32) p))
  (let ((n (ldb (byte 2 11) p)))
    (case (logand p #x7F0)
      (#x000 (logand (tm-count n) #xFFFF))
      (#x010 (aref *tm-mode* n))
      (#x020 (aref *tm-comp* n))
      (#x030 (aref *tm-hold* n))
      (t 0))))

(defun timer-write (p v)
  (declare (type (unsigned-byte 32) p v))
  (let ((n (ldb (byte 2 11) p)))
    (case (logand p #x7F0)
      (#x000 (tm-rebase n v))
      (#x010 (tm-rebase n (logand (tm-count n) #xFFFF))
             (setf (aref *tm-mode* n) (logand (logior (logand v #x3FF) (logand (aref *tm-mode* n) #xC00))
                                              (lognot (logand v #xC00)))))
      (#x020 (setf (aref *tm-comp* n) (logand v #xFFFF)))
      (#x030 (setf (aref *tm-hold* n) (logand v #xFFFF)))))
  nil)

;;; ---- the debug console ----------------------------------------------------------------------

(declaim (type (unsigned-byte 32) *kputchar-n* *kputchar-buf*))
(defparameter *kputchar-n* 0)          ; characters of the line so far
(defparameter *kputchar-buf* 0)        ; the line, in staging

(defun kputchar (c)
  "a character of the debug console: the line is said when it ends"
  (declare (type (unsigned-byte 8) c))
  (when (= *kputchar-buf* 0) (setq *kputchar-buf* (stage-alloc 256)))
  (cond ((or (= c 10) (>= *kputchar-n* 255))
         (say 1 "tty: " (text *kputchar-buf* *kputchar-n*))
         (setq *kputchar-n* 0))
        ((and (>= c 32) (< c 127))
         (mem-write 8 (+ *kputchar-buf* *kputchar-n*) c)
         (setq *kputchar-n* (+ *kputchar-n* 1))))
  nil)

;;; ---- reads and writes ------------------------------------------------------------------------

;; SMFLAG once the IOP is up: SIF_STAT_SIFINIT, which the IOP's sifman sets, CMDINIT, which its sifcmd sets
;; and the EE's sceSifInitCmd waits for, and BOOTEND ([PS2SDK] sifman.c, sifcmd.c; [PLAY]'s reset value has the
;; last two). The EE's writes that clear them before an IOP reset are not kept: the IOP here is up again at once.
(defconstant +sif-smflg+ #x70000)

(defun io-read32 (p)
  "a 32-bit read of the EE register at physical P"
  (declare (type (unsigned-byte 32) p))
  (cond ((< p #x10002000) (timer-read p))
        ((= p #x10003020) (gif-stat))
        ((and (>= p #x10003800) (< p #x10004000)) (vif-reg-read p))
        ((and (>= p #x10008000) (< p #x1000E000)) (dmac-reg-read p))
        ((= p #x1000F000)
         (when (intc-waiting-p) (setq *intc-due* *ee-cycles*))   ; the read saw the line: INT0 follows it
         *intc-stat*)
        ((= p #x1000F010) *intc-mask*)
        ((= p #x1000F230) +sif-smflg+)
        ((= p #x1000F520) (io-reg #x1000F590))
        ((< p #x10010000) (io-reg p))
        (t 0)))

(defun io-read64 (p)
  (declare (type (unsigned-byte 32) p))
  (if (or (= (logand p #xFFFFF000) #x10005000))
      (vif1-fifo-read64)
      (logior (io-read32 p) (ash (io-read32 (+ p 4)) 32))))

(defun io-write32 (p v)
  "a 32-bit write of V to the EE register at physical P"
  (declare (type (unsigned-byte 32) p v))
  (cond ((< p #x10002000) (timer-write p v))
        ((and (>= p #x10003000) (< p #x10003800)) (gif-reg-write p v))
        ((and (>= p #x10003800) (< p #x10004000)) (vif-reg-write p v))
        ((and (>= p #x10008000) (< p #x1000F000)) (dmac-reg-write p v))
        ((= p #x1000F000) (setq *intc-stat* (logand *intc-stat* (lognot v))))
        ((= p #x1000F010) (setq *intc-mask* (logand (logxor *intc-mask* v) #x7FFF)))
        ((= p #x1000F180) (kputchar (ldb (byte 8 0) v)))
        ((= p #x1000F590) (setf (io-reg p) v) (dmac-kick-all))
        ((< p #x10010000) (setf (io-reg p) v))
        (t nil))
  nil)

(defun io-write128 (p lo hi)
  "a 128-bit write: the FIFOs take a quadword; elsewhere four words"
  (declare (type (unsigned-byte 32) p) (type (unsigned-byte 64) lo hi))
  (case (logand p #xFFFFF000)
    (#x10004000 (vif-fifo-qword 0 lo hi))
    (#x10005000 (vif-fifo-qword 1 lo hi) (path3-unmasked))
    (#x10006000 (gif-path-qword 3 lo hi))
    (t (io-write32 p (ldb (byte 32 0) lo)) (io-write32 (+ p 4) (ldb (byte 32 32) lo))
       (io-write32 (+ p 8) (ldb (byte 32 0) hi)) (io-write32 (+ p 12) (ldb (byte 32 32) hi))))
  nil)
