;;;; timer.lisp - LV2 time: the current time, sleeping, timers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Everything here reads the virtual clock of thread.lisp (microseconds).
;;;; A sleeping thread waits for WAIT-SLEEP until its deadline. A timer,
;;;; while running, sends an event to its queue at each expiry: source =
;;;; the name it was connected with, data1/data2 as given, data3 = the
;;;; expiry time; the run loop (sched.lisp) calls TIMER-EXPIRE.

(in-package :sys.ps3.lv2)

;;; ---- current time -----------------------------------------------------------------------

(deflv2 145 "sys_time_get_current_time" ((sec u32) (nsec u32))
  (if (or (= sec 0) (= nsec 0))
      cell_efault
      (let ((us (+ *clock-epoch* (clock-now))))
        (mem-write 64 sec (floor us 1000000))
        (mem-write 64 nsec (* 1000 (mod us 1000000)))
        cell_ok)))

;; the console's time zone and summer time, minutes east of UTC
(defconstant lv2-timezone 0)
(defconstant lv2-summertime 0)

(deflv2 144 "sys_time_get_timezone" ((timezone u32) (summertime u32))
  (cond ((or (= timezone 0) (= summertime 0)) cell_efault)
        (t (mem-write 32 timezone lv2-timezone) (mem-write 32 summertime lv2-summertime) cell_ok)))

;;; ---- sleeping -------------------------------------------------------------------------------

(deflv2 141 "sys_timer_usleep" ((usec u64))
  (if (= usec 0)
      (setq *sched-switch* 1)              ; a yield
      (sched-block *thr-current* wait-sleep 0 usec))
  cell_ok)

(deflv2 142 "sys_timer_sleep" ((sec u32))
  (if (= sec 0)
      (setq *sched-switch* 1)
      (sched-block *thr-current* wait-sleep 0 (* sec 1000000)))
  cell_ok)

;;; ---- timers -----------------------------------------------------------------------------------

(define-guest-struct sys-timer-information
  (next-expire u64) (period u64) (state u32) (pad u32))

(defconstant sys_timer_state_stop 0)
(defconstant sys_timer_state_run 1)

;; A = state, B = period (0: once), C = next expiry, D = queue slot + 1 (0:
;; none), E/F = data1/data2 of the events; the name is the event source
(defmacro tm-state (s) `(aref *obj-a* ,s))
(defmacro tm-period (s) `(aref *obj-b* ,s))
(defmacro tm-next (s) `(aref *obj-c* ,s))
(defmacro tm-queue (s) `(aref *obj-d* ,s))
(defmacro tm-data1 (s) `(aref *obj-e* ,s))
(defmacro tm-data2 (s) `(aref *obj-f* ,s))

(deflv2 70 "sys_timer_create" ((timer-id u32))
  (if (= timer-id 0) cell_efault (obj-create obj-timer 0 timer-id)))

(deflv2 71 "sys_timer_destroy" ((timer-id u32))
  (let ((s (obj-find timer-id obj-timer)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (tm-queue s) 0) cell_eisconn)
          (t (obj-delete s) (timer-recompute) cell_ok))))

(deflv2 72 "sys_timer_get_information" ((timer-id u32) (info u32))
  (let ((s (obj-find timer-id obj-timer)))
    (cond ((= s obj-max) cell_esrch)
          ((= info 0) cell_efault)
          (t (guest-set sys-timer-information next-expire info (tm-next s))
             (guest-set sys-timer-information period info (tm-period s))
             (guest-set sys-timer-information state info (tm-state s))
             cell_ok))))

(deflv2 73 "_sys_timer_start" ((timer-id u32) (base u64) (period u64))
  (let ((s (obj-find timer-id obj-timer)))
    (cond ((= s obj-max) cell_esrch)
          ((= (tm-state s) sys_timer_state_run) cell_ebusy)
          ((and (/= period 0) (< period 100)) cell_einval)
          ((and (= period 0) (= base 0)) cell_einval)
          ((= (tm-queue s) 0) cell_enotconn)
          (t (setf (tm-state s) sys_timer_state_run
                   (tm-period s) period
                   (tm-next s) (if (= base 0) (wrap 64 (+ (clock-now) period)) base))
             (setq *timer-due* (min *timer-due* (tm-next s)))
             cell_ok))))

(deflv2 74 "sys_timer_stop" ((timer-id u32))
  (let ((s (obj-find timer-id obj-timer)))
    (cond ((= s obj-max) cell_esrch)
          (t (setf (tm-state s) sys_timer_state_stop) (timer-recompute) cell_ok))))

(deflv2 75 "sys_timer_connect_event_queue"
    ((timer-id u32) (queue-id u32) (name u64) (data1 u64) (data2 u64))
  (let ((s (obj-find timer-id obj-timer)) (q (obj-find queue-id obj-equeue)))
    (cond ((or (= s obj-max) (= q obj-max)) cell_esrch)
          ((/= (tm-queue s) 0) cell_eisconn)
          (t (setf (tm-queue s) (+ q 1) (aref *obj-name* s) name (tm-data1 s) data1 (tm-data2 s) data2)
             cell_ok))))

(deflv2 76 "sys_timer_disconnect_event_queue" ((timer-id u32))
  (let ((s (obj-find timer-id obj-timer)))
    (cond ((= s obj-max) cell_esrch)
          ((= (tm-queue s) 0) cell_enotconn)
          (t (setf (tm-queue s) 0 (tm-state s) sys_timer_state_stop) (timer-recompute) cell_ok))))

;; The earliest expiry of a running timer, kept so that the scheduler, which
;; asks between every two slices, need not scan the object table: lowered
;; when a timer starts, computed again by a scan when one stops or expires.
(declaim (type (unsigned-byte 64) *timer-due*))
(defparameter *timer-due* #xFFFFFFFFFFFFFFFF)

(defun timer-recompute ()
  "*TIMER-DUE* from the object table"
  (let ((next no-deadline))
    (declare (type (unsigned-byte 64) next))
    (dotimes (s obj-max)
      (when (and (= (aref *obj-kind* s) obj-timer) (= (tm-state s) sys_timer_state_run))
        (setq next (min next (tm-next s)))))
    (setq *timer-due* next)
    nil))

(defun timer-expire (now)
  "every running timer due at NOW sends its event and is rearmed or stopped"
  (declare (type (unsigned-byte 64) now))
  (when (<= *timer-due* now)
    (dotimes (s obj-max)
      (when (and (= (aref *obj-kind* s) obj-timer) (= (tm-state s) sys_timer_state_run)
                 (<= (tm-next s) now))
        (let ((q (- (tm-queue s) 1)) (due (tm-next s)))
          (when (and (>= q 0) (= (aref *obj-kind* q) obj-equeue))
            (eq-send q (aref *obj-name* s) (tm-data1 s) (tm-data2 s) due))
          (cond ((= (tm-period s) 0) (setf (tm-state s) sys_timer_state_stop))
                ;; a timer that fell behind skips the expiries it missed
                (t (let ((next (wrap 64 (+ due (tm-period s)))))
                     (setf (tm-next s) (if (<= next now) (wrap 64 (+ now (tm-period s))) next))))))))
    (timer-recompute)))

(defun timer-next-deadline ()
  "the earliest expiry of a running timer, or NO-DEADLINE"
  *timer-due*)
