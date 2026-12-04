;;;; plat.lisp - the platform's own events: the RSX, vblanks, audio periods, handlers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; On a PS3 these happen beside the PPU threads: the RSX consumes its FIFO,
;;;; the display raises a vertical blank 60 times a second, the audio
;;;; hardware finishes a period every 5.33 ms, and LV2 runs the game's flip
;;;; and vblank handlers on an interrupt thread. Here the scheduler calls
;;;; PLAT-TICK between slices and while every thread sleeps, so everything
;;;; is on the virtual clock (CLOCK-NOW) and runs the same every time:
;;;;
;;;;  - GCM-SERVICE runs the FIFO from GET towards PUT (cheap when idle);
;;;;  - every vblank due by the clock is counted (GCM-VBLANK); with a vblank
;;;;    handler set, the next vblank is a deadline, so a sleeping game still
;;;;    sees time pass;
;;;;  - AUDIO-UPDATE runs the audio periods due;
;;;;  - a handler call the RSX owes (GCM-NEXT-HANDLER) starts as a thread of
;;;;    the highest priority on a stack of its own, running handler(arg) and
;;;;    returning into sys_ppu_thread_exit; the next one starts when it ends.
;;;;    That is how an interrupt thread behaves for the game: it runs before
;;;;    the game's threads continue, one at a time.

(in-package :sys.ps3.lv2)

(defconstant vblank-hz 60)
(defconstant handler-stack-size #x4000)

(declaim (type (unsigned-byte 64) *plat-vblanks*))
(defparameter *plat-vblanks* 0)       ; vblanks raised since the reset
;; *plat-handler*, the slot of the running handler thread, is thread.lisp's: the thread's end clears it

(defun plat-reset ()
  (setq *plat-vblanks* 0 *plat-handler* ppu-thread-max))

(defun vblank-time (n)
  "the virtual time of vblank N (the first is one frame after the reset)"
  (declare (type (unsigned-byte 64) n))
  (floor (* n 1000000) vblank-hz))

(defun plat-next-deadline ()
  "the next moment the platform has something for the game, or NO-DEADLINE"
  (if (= *gcm-vblank-handler* 0)
      no-deadline
      (vblank-time (+ *plat-vblanks* 1))))

(defun handler-start (opd arg)
  "start handler(ARG), the function of the OPD, as an interrupt thread would
   run it -> the slot, or PPU-THREAD-MAX when no slot or stack is free"
  (declare (type (unsigned-byte 32) opd) (type (unsigned-byte 64) arg))
  (let ((slot (ppu-thread-free-slot)))
    (if (= slot ppu-thread-max)
        slot
        (let ((stack (arena-alloc *stack-arena* handler-stack-size #x1000)))
          (if (= stack 0)
              ppu-thread-max
              (progn
                (setf (aref *thr-state* slot) thread-ready
                      (aref *thr-join* slot) join-detached
                      (aref *thr-fresh* slot) 1            ; registers set when it first runs
                      (aref *thr-wait* slot) wait-none
                      (aref *thr-atexit* slot) 0
                      (aref *thr-entry* slot) opd
                      (aref *thr-tls* slot) (aref *thr-tls* 0)
                      (aref *thr-arg* slot) arg
                      (aref *thr-arg2* slot) 0
                      (aref *thr-prio* slot) ppu-prio-min
                      (aref *thr-stack* slot) stack
                      (aref *thr-stack-size* slot) handler-stack-size
                      (aref *thr-exit* slot) 0
                      (aref *thr-stamp* slot) 0)
                (thread-log slot "handler starts")
                slot))))))

(defun plat-handlers ()
  "start the next owed handler call when none is running (the running one's
   end is its thread's: thread-release)"
  (when (= *plat-handler* ppu-thread-max)
    (let ((opd (gcm-next-handler)))
      (unless (= opd 0)
        (setq *plat-handler* (handler-start opd *gcm-handler-arg*))))))

(defun plat-tick ()
  "everything the platform does by the time CLOCK-NOW says it is"
  (let ((now (clock-now)))
    (gcm-service)
    (loop while (>= now (vblank-time (+ *plat-vblanks* 1))) do
      (setq *plat-vblanks* (+ *plat-vblanks* 1))
      (gcm-vblank))
    (audio-update)
    (plat-handlers)
    nil))
