;;;; iopalm.lisp - tests of the IOP kernel's alarms (thbase's SetAlarm, CancelAlarm and their i- forms), run by an IRX.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One IRX (irx.lisp) whose start, in modload's thread of priority 8:
;;;;  - sets alarm A (argument 5) 100 cycles on, which SetAlarm raises to the
;;;;    least wait, 3686, writing it back; A's handler logs A, sets alarm I
;;;;    with iSetAlarm, and asks to run again 5000 on; the second time its
;;;;    iCancelAlarm of itself finds nothing (it is out of the list while it
;;;;    runs) and it returns 0, which ends it;
;;;;  - sets alarm C 4000 on, whose handler asks for 1 more (raised to 3686),
;;;;    then ends: the log ACCAI;
;;;;  - is refused: the same handler and argument again (KE_FOUND_HANDLER),
;;;;    iSetAlarm and iCancelAlarm from a thread (KE_ILLEGAL_CONTEXT),
;;;;    CancelAlarm of one never set (KE_NOTFOUND_HANDLER); alarm B, set then
;;;;    cancelled, never runs;
;;;;  - starts thread E, which delays, then sets alarm F; sets alarm H, then
;;;;    starts thread G, which delays. The test makes F's time E's end and H's
;;;;    G's: F's handler sees E already ready (the delay set first is served
;;;;    first), H's sees G still waiting; E and G then log e, g, and the
;;;;    start, its own delay over, D.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun iop-ram (a) (ram-read32 (+ +iop-flat+ a)))

(defun logc (ch) (list (list 'addiu 4 0 (char-code ch)) '(:call logc)))

(defun stamp (count times)
  "GetSystemTime into TIMES' entry COUNT (8 bytes each), COUNT then one more"
  `((:load 8 ,count) (sll 8 8 3) (:la 4 ,times) (addu 4 4 8) (:call GetSystemTime)
    (:load 8 ,count) (addiu 8 8 1) (:store 8 ,count)))

(defparameter *alm-items*
  `(;; ---- the start
    start
    (addiu 29 29 -32) (sw 31 28 29)
    (:la 4 t0) (:call GetSystemTime)
    (:la 4 clkA) (:la 5 alh) (addiu 6 0 5) (:call SetAlarm) (:store 2 r-set)
    (:la 4 clkC) (:la 5 clh) (addiu 6 0 9) (:call SetAlarm)
    (:la 4 clkA2) (:la 5 alh) (addiu 6 0 5) (:call SetAlarm) (:store 2 r-dup)
    (:la 4 clkA2) (:la 5 alh) (addiu 6 0 6) (:call iSetAlarm) (:store 2 r-iset)
    (:la 4 alh) (addiu 5 0 5) (:call iCancelAlarm) (:store 2 r-icancel)
    (:la 4 alh) (addiu 5 0 6) (:call CancelAlarm) (:store 2 r-cancel-none)
    (:la 4 clkB) (:la 5 blh) (addiu 6 0 7) (:call SetAlarm) (:store 2 r-setB)
    (:la 4 blh) (addiu 5 0 7) (:call CancelAlarm) (:store 2 r-cancelB)
    ;; a delay set before an alarm; an alarm set before a delay
    (:la 4 thE) (:call CreateThread) (:store 2 eid) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (:la 4 clkF) (:la 5 flh) (addiu 6 0 0) (:call SetAlarm)
    (:la 4 clkH) (:la 5 hlh) (addiu 6 0 0) (:call SetAlarm)
    (:la 4 thG) (:call CreateThread) (:store 2 gid) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (:li 4 20000) (:call DelayThread)
    ,@(logc #\D)
    (lw 31 28 29) (addiu 29 29 32) (jr 31) (addiu 2 0 0)
    ;; ---- A's handler (a0 = its argument)
    alh (addiu 29 29 -24) (sw 31 20 29)
    (:store 4 a-arg)
    ,@(stamp 'a-count 'ta)
    ,@(logc #\A)
    (:load 8 a-count) (addiu 9 0 1) (bne 8 9 alh2) (sll 0 0 0)
    (:la 4 clkI) (:la 5 ilh) (addiu 6 0 1) (:call iSetAlarm) (:store 2 r-iset-in)
    (:li 2 5000) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    alh2
    (:la 4 alh) (addiu 5 0 5) (:call iCancelAlarm) (:store 2 r-cancel-self)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    ;; ---- C's: 1 more, then the end
    clh (addiu 29 29 -24) (sw 31 20 29)
    ,@(stamp 'c-count 'tc)
    ,@(logc #\C)
    (:load 8 c-count) (addiu 9 0 1) (bne 8 9 clh2) (sll 0 0 0)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 1)
    clh2 (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    ;; ---- I's, B's: a letter
    ilh (addiu 29 29 -24) (sw 31 20 29) ,@(logc #\I) (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    blh (addiu 29 29 -24) (sw 31 20 29) ,@(logc #\B) (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    ;; ---- F's and H's: the status of E, of G
    flh (addiu 29 29 -24) (sw 31 20 29)
    (:load 4 eid) (:la 5 info) (:call iReferThreadStatus) (:load 8 info-status) (:store 8 f-status)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    hlh (addiu 29 29 -24) (sw 31 20 29)
    (:load 4 gid) (:la 5 info) (:call iReferThreadStatus) (:load 8 info-status) (:store 8 h-status)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    ;; ---- E, G: a delay, then a letter
    e (addiu 29 29 -24) (sw 31 20 29) (:li 4 10000) (:call DelayThread) ,@(logc #\e)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    g (addiu 29 29 -24) (sw 31 20 29) (:li 4 10000) (:call DelayThread) ,@(logc #\g)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- logc(a0): the next letter of the log
    logc (:load 8 logpos) (:la 9 logbuf) (addu 9 9 8) (sb 4 0 9) (addiu 8 8 1) (:store 8 logpos) (jr 31) (sll 0 0 0)
    ;; ---- imports
    (:import "thbase" #x0101 (4 CreateThread) (6 StartThread) (23 iReferThreadStatus) (33 DelayThread)
             (34 GetSystemTime) (35 SetAlarm) (36 iSetAlarm) (37 CancelAlarm) (38 iCancelAlarm))
    ;; ---- data: clocks {low, high}
    clkA 100 0 clkA2 100 0 clkB 20000 0 clkC 4000 0 clkI 8000 0 clkF 1105920 0 clkH 1105920 0
    thE #x02000000 0 (:ptr e) #x800 7
    thG #x02000000 0 (:ptr g) #x800 7
    t0 0 0 ta 0 0 0 0 tc 0 0 0 0
    a-count 0 c-count 0 a-arg 0 eid 0 gid 0 f-status 0 h-status 0
    r-set 0 r-dup 0 r-iset 0 r-icancel 0 r-cancel-none 0 r-setB 0 r-cancelB 0 r-iset-in 0 r-cancel-self 0
    info 0 0 info-status 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    logpos 0
    logbuf 0 0 0 0))

(defun iopalm-main ()
  (stage-reset)
  (iop-cpu-reset)
  (iop-kernel-reset)
  (setq *kern-log* 0)
  (multiple-value-bind (words relocs labels) (irx-assemble *alm-items*)
    (let* ((v (make-irx words #() (* 4 (length words)) relocs "testA" #x0101))
           (id (iop-load-module #x100000 (put-file v #x100000)))
           (base (aref *iop-mod-base* 0)))
      (flet ((adr (l) (+ base (irx-label labels l)))
             (at (l) (iop-ram (+ base (irx-label labels l))))
             (text-at (l n) (coerce (loop for i below n collect (code-char (ram-read8 (+ +iop-flat+ base (irx-label labels l) i))))
                                    'string)))
        (flet ((time-at (l k) (logior (iop-ram (+ (adr l) (* 8 k))) (ash (iop-ram (+ (adr l) (* 8 k) 4)) 32)))
               (alarm-of (l) (loop for i from 1 below +iop-alarms+
                                   when (and (= (aref *ialm-used* i) 1) (= (aref *ialm-cb* i) (adr l))) return i)))
          (check "the module loads" id 1)
          (mem-write 8 #x180010 109) (mem-write 8 #x180011 0)
          (iop-start-module 1 #x180010 1 0 0)
          ;; A, C, C, A, I are over; E, G and the start delay; F and H wait
          (iop-run 60000)
          (check "SetAlarm 0, its clock raised to the least wait and written back" (list (at 'r-set) (at 'clkA)) '(0 3686))
          (check "again: KE_FOUND_HANDLER; iSetAlarm, iCancelAlarm from a thread: KE_ILLEGAL_CONTEXT"
                 (list (at 'r-dup) (at 'r-iset) (at 'r-icancel)) (list (wrap 32 -104) (wrap 32 -100) (wrap 32 -100)))
          (check "CancelAlarm of none: KE_NOTFOUND_HANDLER; B set and cancelled: 0, 0"
                 (list (at 'r-cancel-none) (at 'r-setB) (at 'r-cancelB)) (list (wrap 32 -105) 0 0))
          (check "the handlers in time order, B never: ACCAI" (text-at 'logbuf (at 'logpos)) "ACCAI")
          (check "A's argument; iSetAlarm in it 0; its iCancelAlarm of itself KE_NOTFOUND_HANDLER"
                 (list (at 'a-arg) (at 'r-iset-in) (at 'r-cancel-self)) (list 5 0 (wrap 32 -105)))
          (let ((a1 (- (time-at 'ta 0) (time-at 't0 0))) (a2 (- (time-at 'ta 1) (time-at 'ta 0)))
                (c2 (- (time-at 'tc 1) (time-at 'tc 0))))
            (check "A first 3686 on (a few cycles more: the call), then 5000 later, C's second 3686 after its first"
                   (list (<= 3686 a1 3750) (<= 4968 a2 5032) (<= 3654 c2 3718)) '(t t t)))
          (let ((f (alarm-of 'flh)) (h (alarm-of 'hlh)))
            (check "F and H set" (list (/= f 0) (/= h 0)) '(t t))
            (setf (aref *ialm-target* f) (aref *ithr-wake* (at 'eid))
                  (aref *ialm-target* h) (aref *ithr-wake* (at 'gid)))
            (iop-next-wake-update))
          (iop-run 1000000)
          (check "F saw E ready (2), H saw G waiting (4)" (list (at 'f-status) (at 'h-status)) '(2 4))
          (check "the log goes on e, g, D; the start returned 0" (list (text-at 'logbuf (at 'logpos)) (aref *iop-mod-start* 0))
                 (list "ACCAIegD" 0))
          (check "no alarm left" (loop for i from 1 below +iop-alarms+ count (/= (aref *ialm-used* i) 0)) 0)))))
  nil)

(iopalm-main)
