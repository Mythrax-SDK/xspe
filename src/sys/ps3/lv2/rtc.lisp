;;;; rtc.lisp - cellRtc: the clock and the calendar.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A tick is a microsecond since 0001-01-01 00:00:00 of the proleptic
;;;; Gregorian calendar; the Unix epoch is tick 62135596800000000. A
;;;; CellRtcDateTime is year, month, day, hour, minute, second (u16 each)
;;;; and microsecond (u32). The current time is LV2's
;;;; (sys_time_get_current_time: the host's clock at the reset plus the
;;;; virtual clock), local time adds LV2's time zone and summer time
;;;; (sys_time_get_timezone, both 0 here). Tick, epoch, structures, error
;;;; codes and checks as RPCS3's cellRtc.cpp and cellRtc.h read them
;;;; [RPCS3] (facts only); the calendar is the Gregorian rule (a leap year
;;;; every 4, not every 100, every 400).

(in-package :sys.ps3.lv2)

(defconstant cell_rtc_error_invalid_pointer #x80010602)
(defconstant cell_rtc_error_invalid_value #x80010603)

(defconstant rtc-unix-epoch 62135596800000000)   ; the tick of 1970-01-01 00:00:00
(defconstant rtc-usec-per-day 86400000000)

(define-guest-struct cell-rtc-date-time
  (year u16) (month u16) (day u16) (hour u16) (minute u16) (second u16) (microsecond u32))

(defun rtc-leap-p (y)
  (declare (type (unsigned-byte 32) y))
  (and (= (mod y 4) 0) (or (/= (mod y 100) 0) (= (mod y 400) 0))))

(defun rtc-month-start (y m)
  "the days of year Y before month M (1..12)"
  (declare (type (unsigned-byte 32) y m))
  (+ (case m (1 0) (2 31) (3 59) (4 90) (5 120) (6 151) (7 181) (8 212) (9 243) (10 273) (11 304) (t 334))
     (if (and (> m 2) (rtc-leap-p y)) 1 0)))

(defun rtc-days-before-year (y)
  "the days from 0001-01-01 to January 1 of year Y (>= 1)"
  (declare (type (unsigned-byte 32) y))
  (let ((p (- y 1)))
    (+ (* 365 p) (floor p 4) (- (floor p 100)) (floor p 400))))

(defun rtc-date-tick (dt)
  "the tick of the CellRtcDateTime at DT; a month outside 1..12 is taken as
   the nearest, and said"
  (declare (type (unsigned-byte 32) dt))
  (let ((y (guest-ref cell-rtc-date-time year dt)) (m (guest-ref cell-rtc-date-time month dt)))
    (when (or (= m 0) (> m 12))
      (lib:say 1 "cellRtc: month " (udec m) " of a date is taken as " (udec (if (= m 0) 1 12)))
      (setq m (if (= m 0) 1 12)))
    (+ (* (+ (rtc-days-before-year y) (rtc-month-start y m) (guest-ref cell-rtc-date-time day dt) -1)
          rtc-usec-per-day)
       (* (guest-ref cell-rtc-date-time hour dt) 3600000000)
       (* (guest-ref cell-rtc-date-time minute dt) 60000000)
       (* (guest-ref cell-rtc-date-time second dt) 1000000)
       (guest-ref cell-rtc-date-time microsecond dt))))

(defun rtc-set-tick (dt tick)
  "write TICK at DT as a CellRtcDateTime"
  (declare (type (unsigned-byte 32) dt) (type (unsigned-byte 64) tick))
  (let* ((days (floor tick rtc-usec-per-day))
         (us (mod tick rtc-usec-per-day))
         (n400 (floor days 146097))
         (r (mod days 146097))
         (n100 (min (floor r 36524) 3))
         (r1 (- r (* n100 36524)))
         (n4 (floor r1 1461))
         (r2 (- r1 (* n4 1461)))
         (n1 (min (floor r2 365) 3))
         (yday (- r2 (* n1 365)))
         (y (+ (* 400 n400) (* 100 n100) (* 4 n4) n1 1))
         (m 12))
    (declare (type (unsigned-byte 32) m))
    (loop while (and (> m 1) (< yday (rtc-month-start y m))) do (setq m (- m 1)))
    (guest-set cell-rtc-date-time year dt y)
    (guest-set cell-rtc-date-time month dt m)
    (guest-set cell-rtc-date-time day dt (+ (- yday (rtc-month-start y m)) 1))
    (guest-set cell-rtc-date-time hour dt (floor us 3600000000))
    (guest-set cell-rtc-date-time minute dt (mod (floor us 60000000) 60))
    (guest-set cell-rtc-date-time second dt (mod (floor us 1000000) 60))
    (guest-set cell-rtc-date-time microsecond dt (mod us 1000000))))

(defun rtc-now ()
  "the current tick, UTC"
  (+ rtc-unix-epoch *clock-epoch* (clock-now)))

(defhle "cellRtc" "cellRtcGetCurrentClock" ((clock u32) (time-zone s32))
  (cond ((= clock 0) cell_rtc_error_invalid_pointer)
        (t (rtc-set-tick clock (+ (rtc-now) (* time-zone 60000000))) cell_ok)))

(defhle "cellRtc" "cellRtcGetCurrentClockLocalTime" ((clock u32))
  (cond ((= clock 0) cell_rtc_error_invalid_pointer)
        (t (rtc-set-tick clock (+ (rtc-now) (* (+ lv2-timezone lv2-summertime) 60000000))) cell_ok)))

(defhle "cellRtc" "cellRtcGetTick" ((time u32) (tick u32))
  (cond ((or (= time 0) (= tick 0)) cell_rtc_error_invalid_pointer)
        ((let ((y (guest-ref cell-rtc-date-time year time))) (or (= y 0) (>= y 10000)))
         cell_rtc_error_invalid_value)
        (t (mem-write 64 tick (rtc-date-tick time)) cell_ok)))

(defhle "cellRtc" "cellRtcSetTick" ((time u32) (tick u32))
  (cond ((or (= time 0) (= tick 0)) cell_rtc_error_invalid_pointer)
        (t (rtc-set-tick time (mem-read 64 tick)) cell_ok)))

(defhle "cellRtc" "cellRtcSetTime_t" ((time u32) (t-time u64))
  (cond ((= time 0) cell_rtc_error_invalid_pointer)
        (t (rtc-set-tick time (wrap 64 (+ (* t-time 1000000) rtc-unix-epoch))) cell_ok)))

(defhle "cellRtc" "cellRtcGetTime_t" ((time u32) (t-time u32))
  (cond ((or (= time 0) (= t-time 0)) cell_rtc_error_invalid_pointer)
        ((let ((y (guest-ref cell-rtc-date-time year time))) (or (= y 0) (>= y 10000)))
         (mem-write 64 t-time 0)
         cell_rtc_error_invalid_value)
        (t (let ((k (rtc-date-tick time)))
             (cond ((< k rtc-unix-epoch) (mem-write 64 t-time 0) cell_rtc_error_invalid_value)
                   (t (mem-write 64 t-time (floor (- k rtc-unix-epoch) 1000000)) cell_ok))))))

(defhle "cellRtc" "cellRtcGetDayOfWeek" ((year s32) (month s32) (day s32))
  ;; 0 Sunday .. 6 Saturday; 0001-01-01 was a Monday
  (if (or (< year 1) (< month 1) (> month 12) (< day 1))
      (progn (lib:say 1 "cellRtc: no weekday for " (dec year) "-" (dec month) "-" (dec day) ": 0 (Sunday) given")
             0)
      (mod (+ (rtc-days-before-year year) (rtc-month-start year month) day) 7)))
