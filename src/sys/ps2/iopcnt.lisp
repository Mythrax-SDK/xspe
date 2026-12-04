;;;; iopcnt.lisp - the IOP's six root counters at 1F801100h and 1F801480h.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PS2TEK] "IOP Timers": the PS1's three 16-bit counters at 1F801100h +
;;;; 10h*N and three 32-bit ones at 1F801480h + 10h*(N-3), a bank of
;;;; src/dev/rcnt (the counting, the interrupts, the registers and the gates
;;;; are described there, shared with the PS1). What is the IOP's, from
;;;; [PS2SDK] timrman.c's table and timrman.h: the interrupt lines 4, 5, 6,
;;;; 14, 15 and 16; the gates, counter 0's the hblank, 1's and 3's the
;;;; vblank, the others none; the clocks, with MODE.8 counter 0 the pixel
;;;; clock (13.5 MHz) and counters 1 and 3 the hblanks, else the system
;;;; clock (36.864 MHz), divided by 8 for counter 2 with MODE.9 and by 8, 16
;;;; or 256 for counters 4 and 5 with MODE.13-14, the bits a write of their
;;;; MODE keeps besides the PS1's. An hblank is 858 pixel clocks (NTSC, the
;;;; machine's mode), so the pixel clock makes 375 counts in 1024 IOP cycles
;;;; and the hblank 375 in 878592; the hblanks count at that mean rate, not
;;;; at the GS's hblank.
;;;;
;;;; Each counter is brought up to the IOP's clock when read, written or due:
;;;; each has the IOP cycle of its next interrupt, and the run loop raises the
;;;; lines at the first one (IOP-RUN).

(in-package :sys.ps2)

(defvar *icnt* (make-rcnt))

(declaim (type (simple-array (unsigned-byte 64) (6)) *icnt-event*)
         (type (unsigned-byte 64) *icnt-next*))
(defparameter *icnt-event* (make-array 6 :element-type '(unsigned-byte 64) :initial-element +rcnt-never+))
(defparameter *icnt-next* +rcnt-never+)  ; the first counter's event

(defun icnt-line (i)
  "counter I's interrupt line"
  (declare (type (unsigned-byte 32) i))
  (case i (0 4) (1 5) (2 6) (3 14) (4 15) (t 16)))

(defun icnt-addr (i)
  "counter I's COUNT register"
  (declare (type (unsigned-byte 32) i))
  (if (< i 3) (+ #x1F801100 (* 16 i)) (+ #x1F801480 (* 16 (- i 3)))))

(defun icnt-ext-p (i)
  "counter I counts the pixel clock or the hblanks"
  (declare (type (unsigned-byte 32) i))
  (and (logbitp 8 (aref (rcnt-mode *icnt*) i)) (or (= i 0) (= i 1) (= i 3))))

(defun icnt-num (i)
  "the counts counter I makes in ICNT-DEN IOP cycles"
  (declare (type (unsigned-byte 32) i))
  (if (icnt-ext-p i) 375 1))

(defun icnt-den (i)
  (declare (type (unsigned-byte 32) i))
  (let ((m (aref (rcnt-mode *icnt*) i)))
    (cond ((icnt-ext-p i) (if (= i 0) 1024 878592))
          ((= i 2) (if (logbitp 9 m) 8 1))
          ((>= i 4) (case (ldb (byte 2 13) m) (0 1) (1 8) (2 16) (t 256)))
          (t 1))))

(defun icnt-next-update ()
  (let ((w +rcnt-never+))
    (declare (type (unsigned-byte 64) w))
    (dotimes (i 6) (setq w (min w (aref *icnt-event* i))))
    (setq *icnt-next* (min w *spu2-event*)))
  nil)

(defun icnt-sync (i)
  "counter I brought up to the IOP's clock, its interrupt raised if it came"
  (declare (type (unsigned-byte 32) i))
  (rcnt-sync *icnt* i *iop-cycles* (icnt-num i) (icnt-den i))
  (let ((f (rcnt-take-fired *icnt*)))
    (dotimes (k 6) (when (logbitp k f) (iop-intc-raise (icnt-line k)))))
  nil)

(defun icnt-schedule (i)
  "counter I's event: the IOP cycle its next interrupt comes, from its state just brought up to the clock"
  (declare (type (unsigned-byte 32) i))
  (let ((n (rcnt-to-event *icnt* i)))
    (declare (type (unsigned-byte 64) n))
    (setf (aref *icnt-event* i)
          (if (= n +rcnt-never+)
              +rcnt-never+
              (+ *iop-cycles* (ceiling (- (* n (icnt-den i)) (aref (rcnt-frac *icnt*) i)) (icnt-num i))))))
  (icnt-next-update)
  nil)

(defun icnt-due ()
  "the counters whose event came: brought up to the clock, their lines raised"
  (dotimes (i 6)
    (when (<= (aref *icnt-event* i) *iop-cycles*)
      (icnt-sync i)
      (icnt-schedule i)))
  (when (<= *spu2-event* *iop-cycles*) (iop-spu2-sync))
  nil)

(defun icnt-index (p)
  "the counter of the register at physical P, or 6"
  (declare (type (unsigned-byte 32) p))
  (cond ((and (>= p #x1F801100) (< p #x1F801130)) (ash (- p #x1F801100) -4))
        ((and (>= p #x1F801480) (< p #x1F8014B0)) (+ 3 (ash (- p #x1F801480) -4)))
        (t 6)))

(defun icnt-read (i r)
  "counter I's register R (0 COUNT, 4 MODE, 8 TARGET)"
  (declare (type (unsigned-byte 32) i r))
  (icnt-sync i)
  (rcnt-reg-read *icnt* i r))

(defun icnt-write (i r v)
  (declare (type (unsigned-byte 32) i r v))
  (icnt-sync i)
  (rcnt-reg-write *icnt* i r v)
  (icnt-schedule i)
  nil)

(defun icnt-vblank ()
  "the vblank's start: the counters it gates in mode 1 restart at 0"
  (dotimes (i 6)
    (when (rcnt-vblank-resets-p *icnt* i)
      (icnt-sync i)
      (setf (aref (rcnt-count *icnt*) i) 0)
      (icnt-schedule i)))
  nil)

(defun icnt-reset ()
  (dotimes (i 6)
    (rcnt-setup *icnt* i (if (< i 3) #xFFFF #xFFFFFFFF) (if (>= i 4) #x63FF #x3FF)
                (case i (0 +rcnt-gate-hblank+) ((1 3) +rcnt-gate-vblank+) (t +rcnt-gate-none+)))
    (setf (aref (rcnt-count *icnt*) i) 0 (aref (rcnt-mode *icnt*) i) #x400 (aref (rcnt-target *icnt*) i) 0
          (aref (rcnt-last *icnt*) i) *iop-cycles* (aref (rcnt-frac *icnt*) i) 0 (aref *icnt-event* i) +rcnt-never+)
    (rcnt-reg-write *icnt* i 4 0))
  (setq *icnt-next* +rcnt-never+)
  nil)
