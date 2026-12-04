;;;; rcnt.lisp - the three root counters (timers) at 1F801100h.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "Timers": three 16-bit counters, a bank of src/dev/rcnt (the
;;;; counting, the interrupts, the registers and the gates are described
;;;; there, shared with the PS2's IOP), 10h apart. What is the PS1's: the
;;;; clock sources, timer 0 the system clock or the GPU's dotclock, timer 1
;;;; the system clock or hblanks, timer 2 the system clock or it divided by 8
;;;; ("0-1 or 2-3"); the gates, timer 0's the hblank, timer 1's the vblank,
;;;; timer 2 none; the interrupt lines IRQ4+n.
;;;;
;;;; Each counter is brought up to *NOW* at a read, a write or its event (its
;;;; scheduler's slot, set for the cycle it reaches the value whose interrupt
;;;; is enabled); hblank-clocked counters move at the hblank events. The
;;;; dotclock is the GPU clock divided by the dots per pixel of the
;;;; horizontal resolution (10, 8, 5, 4, or 7 for 368). Left out: the 2-cycle
;;;; holds at 0 after a reset or write.

(in-package :sys.ps1)

(defvar *rc* (make-rcnt))

(defun rc-reset ()
  "the counters at power on: 16 bits, MODE's bits 0-9 written, the gates; count 0, MODE #x400"
  (dotimes (i 3)
    (rcnt-setup *rc* i #xFFFF #x3FF (case i (0 +rcnt-gate-hblank+) (1 +rcnt-gate-vblank+) (t +rcnt-gate-none+)))
    (setf (aref (rcnt-mode *rc*) i) #x400 (aref (rcnt-count *rc*) i) 0 (aref (rcnt-last *rc*) i) 0))
  nil)

(defun rc-source (i)
  "0 the system clock, 1 the system clock / 8, 2 hblanks, 3 the dotclock"
  (declare (type u8 i))
  (let ((m (aref (rcnt-mode *rc*) i)))
    (case i
      (0 (if (logbitp 8 m) 3 0))
      (1 (if (logbitp 8 m) 2 0))
      (t (if (logbitp 9 m) 1 0)))))

(defun rc-dot-divider ()
  (let ((m (gpu-dmode *gpu*)))
    (if (logbitp 6 m) 7 (case (logand m 3) (0 10) (1 8) (2 5) (t 4)))))

(defun rc-raise-fired ()
  "the interrupts of the counters whose condition came"
  (let ((f (rcnt-take-fired *rc*)))
    (dotimes (i 3) (when (logbitp i f) (irq-raise (+ +irq-timer0+ i)))))
  nil)

(defun rc-sync (i)
  "bring timer I up to *NOW*"
  (declare (type u8 i))
  (case (rc-source i)
    (0 (rcnt-sync *rc* i *now* 1 1))
    (1 (rcnt-sync *rc* i *now* 1 8))
    (3 (rcnt-sync *rc* i *now* (gpu-hz) (* 33868800 (rc-dot-divider))))
    (t (rcnt-sync *rc* i *now* 0 1)))
  (rc-raise-fired)
  nil)

(defun rc-schedule (i)
  "timer I's event: the cycle its counter reaches the value whose IRQ is enabled"
  (declare (type u8 i))
  (let ((ticks (rcnt-to-event *rc* i)) (src (rc-source i)))
    (declare (type u64 ticks))
    (if (or (= ticks +rcnt-never+) (= src 2))
        (sched-at (+ ev-timer i) ev-never)
        (sched-in (+ ev-timer i)
                  (case src
                    (0 ticks)
                    (1 (- (* ticks 8) (aref (rcnt-frac *rc*) i)))
                    (t (max 1 (ceiling (* ticks 33868800 (rc-dot-divider)) (gpu-hz))))))))
  nil)

(defun rcnt-event (i)
  (declare (type u8 i))
  (rc-sync i)
  (rc-schedule i))

(defun rcnt-hblank ()
  (when (= (rc-source 1) 2)
    (rcnt-advance *rc* 1 1)
    (rc-raise-fired))
  nil)

(defun rcnt-vblank ()
  ;; timer 1, synchronisation mode 1: "Reset counter to 0000h at Vblank(s)"
  (when (rcnt-vblank-resets-p *rc* 1)
    (rc-sync 1)
    (setf (aref (rcnt-count *rc*) 1) 0)
    (rc-schedule 1))
  nil)

(defun rcnt-read (a)
  "the 32-bit register at A (1F801100h-1F80112Fh)"
  (declare (type u32 a))
  (let ((i (logand (ash a -4) 3)) (r (logand a 15)))
    (if (= i 3)
        0
        (progn (rc-sync i) (rcnt-reg-read *rc* i r)))))

(defun rcnt-write (a v)
  (declare (type u32 a v))
  (let ((i (logand (ash a -4) 3)) (r (logand a 15)))
    (unless (= i 3)
      (rc-sync i)
      (rcnt-reg-write *rc* i r v)
      (rc-schedule i)))
  nil)
