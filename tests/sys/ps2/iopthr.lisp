;;;; iopthr.lisp - tests of the IOP kernel's threads, semaphores, event flags, interrupts, memory and printf, run by an IRX.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One IRX made here (irx.lisp) whose start, in modload's thread of
;;;; priority 8, writes a letter to a log at each step:
;;;;  - it creates threads H (priority 4), L (20); starts L (no switch: L is
;;;;    lower), then H, which runs at once (higher), logs and sleeps; woken,
;;;;    H runs at once again, logs and waits on a semaphore; signalled, H runs
;;;;    at once, logs and returns (it exits); the start then delays 1000 us:
;;;;    L runs, logs and exits; the IOP idles until the delay's end. The log:
;;;;    AHShsxeLd;
;;;;  - PollSema at 0, SignalSema past the maximum, WakeupThread of a dormant
;;;;    thread, ReferThreadStatus's status of L: their codes;
;;;;  - thread W (5) waits for bits 1 and 2 of an event flag with clear: bit 1
;;;;    set, W still waits; bit 2 set, W runs at once with resbits 3 and the
;;;;    flag cleared, before the start logs again; PollEventFlag then
;;;;    KE_EVF_COND;
;;;;  - CpuSuspendIntr twice (the second KE_CPUDI, I_CTRL off), CpuResumeIntr;
;;;;  - sysmem: a block freed, freed again (-1), and taken again at its address;
;;;;  - printf and sprintf of the usual conversions;
;;;;  - a handler for line 9 (its argument #x77), thread V (6) waiting on a
;;;;    second semaphore, thread Q (30) spinning on a word; the start delays
;;;;    2000 us, so Q runs; the test raises line 9: the handler signals
;;;;    (iSignalSema), V preempts Q after it, logs, sets the word and exits; Q
;;;;    goes on from where it was, logs and exits; the IOP idles until the
;;;;    start's delay ends (the kernel's timer). The log goes on vqD.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun iop-ram (a) (ram-read32 (+ +iop-flat+ a)))

(defun logc (ch) (list (list 'addiu 4 0 (char-code ch)) '(:call logc)))

(defparameter *thr-items*
  `(;; ---- the start (argc, argv)
    start
    (addiu 29 29 -48) (sw 31 44 29) (sw 16 40 29) (sw 17 36 29)
    (:la 4 semparam) (:call CreateSema) (:store 2 semid)
    (:la 4 thH) (:call CreateThread) (addu 16 2 0) (:store 2 hid)
    (:la 4 thL) (:call CreateThread) (:store 2 lid)
    (:load 4 lid) (addiu 5 0 0) (:call StartThread)
    ,@(logc #\A)
    (addu 4 16 0) (addiu 5 0 7) (:call StartThread)
    ,@(logc #\S)
    (addu 4 16 0) (:call WakeupThread)
    ,@(logc #\s)
    (:load 4 semid) (:call SignalSema)
    ,@(logc #\e)
    (:li 4 1000) (:call DelayThread)
    ,@(logc #\d)
    ;; codes
    (:load 4 semid) (:call PollSema) (:store 2 r-poll)
    (:load 4 semid) (:call SignalSema) (:load 4 semid) (:call SignalSema) (:store 2 r-ovf)
    (:load 4 lid) (:call WakeupThread) (:store 2 r-wakedorm)
    (:load 4 lid) (:la 5 info) (:call ReferThreadStatus) (:store 2 r-refer)
    (:call GetThreadId) (:store 2 r-self)
    ;; event flags
    (:la 4 evfparam) (:call CreateEventFlag) (:store 2 evfid)
    (:la 4 thW) (:call CreateThread) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (:load 4 evfid) (addiu 5 0 1) (:call SetEventFlag)
    ,@(logc #\1)
    (:load 4 evfid) (addiu 5 0 2) (:call SetEventFlag)
    ,@(logc #\2)
    (:load 4 evfid) (:la 5 evfinfo) (:call ReferEventFlagStatus)
    (:load 4 evfid) (addiu 5 0 1) (addiu 6 0 0) (addiu 7 0 0) (:call PollEventFlag) (:store 2 r-evfpoll)
    ;; interrupts at the controller
    (:la 4 st1) (:call CpuSuspendIntr) (:store 2 r-susp1)
    (:la 4 st2) (:call CpuSuspendIntr) (:store 2 r-susp2)
    (:load 4 st1) (:call CpuResumeIntr)
    ;; sysmem
    (addiu 4 0 0) (addiu 5 0 1000) (addiu 6 0 0) (:call AllocSysMemory) (addu 17 2 0) (:store 2 r-alloc)
    (addu 4 17 0) (:call FreeSysMemory) (:store 2 r-free1)
    (addu 4 17 0) (:call FreeSysMemory) (:store 2 r-free2)
    (addiu 4 0 2) (addiu 5 0 256) (addu 6 17 0) (:call AllocSysMemory) (:store 2 r-alloc2)
    ;; printf: "t %d %x %s %c|%5d|%-4s|%03u" -12 #xBEEF "hey" Z 42 "ab" 7
    (:la 4 fmt) (addiu 5 0 -12) (:li 6 #xBEEF) (:la 7 hey)
    (addiu 8 0 90) (sw 8 16 29) (addiu 8 0 42) (sw 8 20 29) (:la 8 ab) (sw 8 24 29) (addiu 8 0 7) (sw 8 28 29)
    (:call printf) (:store 2 r-printf)
    (:la 4 sbuf) (:la 5 sfmt) (:la 6 ex) (addiu 7 0 5) (:call sprintf) (:store 2 r-sprintf)
    ;; an interrupt handler signals a thread
    (:la 4 sem2param) (:call CreateSema) (:store 2 sem2id)
    (addiu 4 0 9) (addiu 5 0 1) (:la 6 inth) (addiu 7 0 #x77) (:call RegisterIntrHandler) (:store 2 r-reg)
    (addiu 4 0 9) (:call EnableIntr)
    (:la 4 thV) (:call CreateThread) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (:la 4 thQ) (:call CreateThread) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (:li 4 2000) (:call DelayThread)
    ,@(logc #\D)
    (lw 31 44 29) (lw 16 40 29) (lw 17 36 29) (addiu 29 29 48) (jr 31) (addiu 2 0 0)
    ;; ---- H (a0 = 7)
    h (addiu 29 29 -24) (sw 31 20 29)
    (:store 4 harg) (:call GetThreadId) (:store 2 hself)
    ,@(logc #\H) (:call SleepThread)
    ,@(logc #\h) (:load 4 semid) (:call WaitSema)
    ,@(logc #\x)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- L
    l (addiu 29 29 -24) (sw 31 20 29) ,@(logc #\L) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- W: WaitEventFlag(evf, 3, AND | CLEAR, &resbits)
    w (addiu 29 29 -24) (sw 31 20 29)
    (:load 4 evfid) (addiu 5 0 3) (addiu 6 0 #x10) (:la 7 resbits) (:call WaitEventFlag) (:store 2 r-wait)
    ,@(logc #\w) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- V: waits on the second semaphore
    v (addiu 29 29 -24) (sw 31 20 29)
    (:load 4 sem2id) (:call WaitSema) ,@(logc #\v)
    (addiu 8 0 1) (:store 8 spin)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- Q: spins until the word is set
    q (addiu 29 29 -24) (sw 31 20 29) (addiu 16 0 #x5A5)
    qloop (:load 8 spin) (beq 8 0 qloop) (sll 0 0 0)
    (:store 16 qkept) ,@(logc #\q) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- the handler of line 9 (a0 = its argument)
    inth (addiu 29 29 -24) (sw 31 20 29)
    (:store 4 iarg) (:load 4 sem2id) (:call iSignalSema)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 1)
    ;; ---- logc(a0): the next letter of the log
    logc (:load 8 logpos) (:la 9 logbuf) (addu 9 9 8) (sb 4 0 9) (addiu 8 8 1) (:store 8 logpos) (jr 31) (sll 0 0 0)
    ;; ---- imports
    (:import "thbase" #x0101 (4 CreateThread) (6 StartThread) (20 GetThreadId) (22 ReferThreadStatus)
             (24 SleepThread) (25 WakeupThread) (33 DelayThread))
    (:import "thsemap" #x0101 (4 CreateSema) (6 SignalSema) (7 iSignalSema) (8 WaitSema) (9 PollSema))
    (:import "thevent" #x0101 (4 CreateEventFlag) (6 SetEventFlag) (10 WaitEventFlag) (11 PollEventFlag)
             (13 ReferEventFlagStatus))
    (:import "intrman" #x0102 (4 RegisterIntrHandler) (6 EnableIntr) (17 CpuSuspendIntr) (18 CpuResumeIntr))
    (:import "sysmem" #x0101 (4 AllocSysMemory) (5 FreeSysMemory))
    (:import "stdio" #x0102 (4 printf))
    (:import "sysclib" #x0101 (19 sprintf))
    ;; ---- data
    semparam 0 0 0 1
    sem2param 0 0 0 1
    evfparam 0 0 0
    thH #x02000000 0 (:ptr h) #x800 4
    thL #x02000000 0 (:ptr l) #x800 20
    thW #x02000000 0 (:ptr w) #x800 5
    thV #x02000000 0 (:ptr v) #x800 6
    thQ #x02000000 0 (:ptr q) #x800 30
    fmt (:asciz ,(format nil "t %d %x %s %c|%5d|%-4s|%03u~%"))
    hey (:asciz "hey") ab (:asciz "ab") sfmt (:asciz "%s-%d") ex (:asciz "x")
    spin 0 qkept 0 semid 0 sem2id 0 evfid 0 hid 0 lid 0 harg 0 hself 0 iarg 0 resbits 0 st1 0 st2 0
    r-poll 0 r-ovf 0 r-wakedorm 0 r-refer 0 r-self 0 r-evfpoll 0 r-wait 0 r-susp1 0 r-susp2 0
    r-alloc 0 r-free1 0 r-free2 0 r-alloc2 0 r-printf 0 r-sprintf 0 r-reg 0
    info 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    evfinfo 0 0 0 0 0 0 0
    sbuf 0 0 0 0
    logpos 0
    logbuf 0 0 0 0 0 0 0 0))

(defun iopthr-main ()
  (stage-reset)
  (iop-cpu-reset)
  (iop-kernel-reset)
  (setq *kern-log* 0)
  (multiple-value-bind (words relocs labels) (irx-assemble *thr-items*)
    (let* ((v (make-irx words #() (* 4 (length words)) relocs "testT" #x0101))
           (id (iop-load-module #x100000 (put-file v #x100000)))
           (base (aref *iop-mod-base* 0)))
      (flet ((at (l) (iop-ram (+ base (irx-label labels l))))
             (text-at (l n) (coerce (loop for i below n collect (code-char (ram-read8 (+ +iop-flat+ base (irx-label labels l) i))))
                                    'string)))
        (check "the module loads" id 1)
        (mem-write 8 #x180010 109) (mem-write 8 #x180011 0)
        (iop-start-module 1 #x180010 1 0 0)
        ;; until the start waits in its second delay
        (iop-run 60000)
        (check "the log so far: AHShsxeLd, then 1 w 2" (text-at 'logbuf (at 'logpos)) "AHShsxeLd1w2")
        (check "H got 7 and its id" (list (at 'harg) (at 'hself)) (list 7 (at 'hid)))
        (check "PollSema at 0, SignalSema past the maximum" (list (at 'r-poll) (at 'r-ovf)) (list (wrap 32 -419) (wrap 32 -420)))
        (check "WakeupThread of dormant L, its status" (list (at 'r-wakedorm) (at 'r-refer) (iop-ram (+ base (irx-label labels 'info) 8)))
               (list (wrap 32 -413) 0 16))
        (check "the start's thread first, then H and L" (list (at 'r-self) (at 'hid) (at 'lid)) '(1 2 3))
        (check "W: WaitEventFlag 0, resbits 3, the flag cleared, PollEventFlag KE_EVF_COND"
               (list (at 'r-wait) (at 'resbits) (iop-ram (+ base (irx-label labels 'evfinfo) 12)) (at 'r-evfpoll))
               (list 0 3 0 (wrap 32 -421)))
        (check "CpuSuspendIntr: 0 then KE_CPUDI, the state 1 then 0; resumed: I_CTRL 1"
               (list (at 'r-susp1) (at 'st1) (at 'r-susp2) (at 'st2) *iop-ictrl*) (list 0 1 (wrap 32 -102) 0 1))
        (check "sysmem: freed, freed again -1, taken again at its address"
               (list (at 'r-free1) (at 'r-free2) (= (at 'r-alloc2) (at 'r-alloc)) (/= (at 'r-alloc) 0))
               (list 0 (wrap 32 -1) t t))
        (check "printf's count, sprintf's text and count" (list (at 'r-printf) (text-at 'sbuf 3) (at 'r-sprintf))
               (list 32 "x-5" 3))
        (check "the handler registered" (at 'r-reg) 0)
        ;; line 9 while Q spins in the start's delay
        (check "Q (thread 6) runs, the start waiting" (list *iop-idle* *iop-cur*) '(0 6))
        (iop-intc-raise 9)
        (iop-run 200000)
        (check "the handler's argument, then the log: v, q, D" (list (at 'iarg) (text-at 'logbuf (at 'logpos)))
               (list #x77 "AHShsxeLd1w2vqD"))
        (check "Q's s0 kept across the switch" (at 'qkept) #x5A5)
        (check "the start returned 0, the IOP idles" (list (aref *iop-mod-start* 0) *iop-idle*) '(0 1)))))
  nil)

(iopthr-main)
