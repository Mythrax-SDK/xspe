;;;; iopmbx.lisp - tests of the IOP kernel's message boxes (thmsgbx), run by an IRX.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ps2autotests' kernel/iop/messagebox cases, whose outputs a console
;;;; printed [PS2AUTOTESTS], made again with this suite's IRX (irx.lisp).
;;;; Its start, in modload's thread of priority 8, writes a letter to a log
;;;; at some steps:
;;;;  - three messages of priorities 3, 2, 1 (payloads 1, 2, 3) into a box
;;;;    in arrival order come out 1, 2, 3; into a box by priority
;;;;    (attribute 4), 3, 2, 1, and a fourth of priority 2 goes after the
;;;;    one there; a message sent into an empty box points at
;;;;    itself, whatever its next word held;
;;;;  - receiver R (priority 7) waits: the box says one waiting thread; the
;;;;    send gives R the message at once (R logs r before the start's a);
;;;;  - receivers 1, 2, 3 (priorities 7, 6, 5) wait on a box in arrival
;;;;    order, then on one by priority (attribute 1); three sends give
;;;;    messages 1, 2, 3 to 1, 2, 3, then to 3, 2, 1 (each logs its number
;;;;    and its message's);
;;;;  - PollMbx of an empty box KE_MBOX_NOMSG, then the oldest message;
;;;;    unknown boxes KE_UNKNOWN_MBXID, attribute 2 KE_ILLEGAL_ATTR, iSendMbx
;;;;    from a thread KE_ILLEGAL_CONTEXT;
;;;;  - DeleteMbx readies its waiter X with KE_WAIT_DELETE (X logs x first);
;;;;  - a handler of line 9, raised while the start delays and thread Q
;;;;    (30) spins on a word: SendMbx and ReferMbxStatus there
;;;;    KE_ILLEGAL_CONTEXT, iSendMbx gives receiver V its message, which V
;;;;    gets once the handler is done (it logs h), before Q goes on; V sets
;;;;    the word: h, v, q, then the start's D.
;;;; Then, called from Lisp, a send into a box by priority whose ring does
;;;; not come back to its newest message stops the IOP, said.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun iop-ram (a) (ram-read32 (+ +iop-flat+ a)))
(defun iop-put (a w) (ram-write32 (+ +iop-flat+ a) w))

(defun logc (ch) (list (list 'addiu 4 0 (char-code ch)) '(:call logc)))

(defun send3 (box-reg m1 m2 m3)
  (loop for m in (list m1 m2 m3) append `((addu 4 ,box-reg 0) (:la 5 ,m) (:call SendMbx))))

(defun receivers (param th1 th2 th3 p1 p2 p3 st x1 x2 x3)
  "a box of attributes PARAM, receivers TH1-TH3 (P1-P3 their parameters) waiting on it, its status into ST, then
   messages X1-X3 sent"
  `((:la 4 ,param) (:call CreateMbx) (addu 16 2 0)
    (:la 8 ,p1) (sw 16 4 8) (:la 8 ,p2) (sw 16 4 8) (:la 8 ,p3) (sw 16 4 8)
    (:la 4 ,th1) (:call CreateThread) (addu 4 2 0) (:la 5 ,p1) (:call StartThread)
    (:la 4 ,th2) (:call CreateThread) (addu 4 2 0) (:la 5 ,p2) (:call StartThread)
    (:la 4 ,th3) (:call CreateThread) (addu 4 2 0) (:la 5 ,p3) (:call StartThread)
    (addu 4 16 0) (:la 5 ,st) (:call ReferMbxStatus)
    ,@(send3 16 x1 x2 x3)
    ,@(logc #\|)))

(defparameter *mbx-items*
  `(;; ---- the start
    start
    (addiu 29 29 -32) (sw 31 28 29) (sw 16 24 29)
    ;; three messages, in arrival order then by priority
    (:la 4 fifo) (:call CreateMbx) (addu 16 2 0)
    ,@(send3 16 'm1 'm2 'm3)
    (addu 4 16 0) (:la 5 st1) (:call ReferMbxStatus)
    (:la 4 mspri) (:call CreateMbx) (addu 16 2 0)
    ,@(send3 16 'n1 'n2 'n3)
    (addu 4 16 0) (:la 5 n4) (:call SendMbx)
    (addu 4 16 0) (:la 5 st2) (:call ReferMbxStatus)
    (:la 4 fifo) (:call CreateMbx) (addu 4 2 0) (:la 5 k1) (:call SendMbx)
    ;; a receiver waiting, given the message at once
    (:la 4 fifo) (:call CreateMbx) (addu 16 2 0)
    (:la 4 thR) (:call CreateThread) (addu 4 2 0) (addu 5 16 0) (:call StartThread)
    (addu 4 16 0) (:la 5 st4a) (:call ReferMbxStatus)
    (addu 4 16 0) (:la 5 w1) (:call SendMbx) (:store 2 r-send)
    ,@(logc #\a)
    (addu 4 16 0) (:la 5 st4b) (:call ReferMbxStatus)
    ;; three receivers, in arrival order, then by priority
    ,@(receivers 'fifo 'thA1 'thA2 'thA3 'pa1 'pa2 'pa3 'st5 'x1 'x2 'x3)
    ,@(receivers 'thpri 'thB1 'thB2 'thB3 'pb1 'pb2 'pb3 'st6 'y1 'y2 'y3)
    ;; polling
    (:la 4 fifo) (:call CreateMbx) (addu 16 2 0)
    (:la 4 pm) (addu 5 16 0) (:call PollMbx) (:store 2 r-poll0)
    (addu 4 16 0) (:la 5 q1) (:call SendMbx) (addu 4 16 0) (:la 5 q2) (:call SendMbx)
    (:la 4 pm) (addu 5 16 0) (:call PollMbx) (:store 2 r-poll1)
    (addu 4 16 0) (:la 5 st7) (:call ReferMbxStatus)
    ;; refusals
    (addiu 4 0 -1) (addiu 5 0 0) (:call SendMbx) (:store 2 r-bad-send)
    (addiu 4 0 0) (addiu 5 0 -1) (:call ReceiveMbx) (:store 2 r-bad-recv)
    (addiu 4 0 0) (addiu 5 0 -1) (:call PollMbx) (:store 2 r-bad-poll)
    (addiu 4 0 99) (:la 5 st8) (:call ReferMbxStatus) (:store 2 r-bad-refer)
    (:la 4 badattr) (:call CreateMbx) (:store 2 r-bad-attr)
    (addu 4 16 0) (:la 5 q3) (:call iSendMbx) (:store 2 r-isend)
    ;; deleting a box a thread waits on
    (:la 4 fifo) (:call CreateMbx) (addu 16 2 0)
    (:la 4 thX) (:call CreateThread) (addu 4 2 0) (addu 5 16 0) (:call StartThread)
    (addu 4 16 0) (:call DeleteMbx) (:store 2 r-del)
    ,@(logc #\d)
    (addu 4 16 0) (:la 5 q3) (:call SendMbx) (:store 2 r-after-del)
    ;; an interrupt handler sends
    (:la 4 fifo) (:call CreateMbx) (addu 16 2 0) (:store 2 ibox)
    (addiu 4 0 9) (addiu 5 0 1) (:la 6 inth) (addiu 7 0 0) (:call RegisterIntrHandler)
    (addiu 4 0 9) (:call EnableIntr)
    (:la 4 thV) (:call CreateThread) (addu 4 2 0) (addu 5 16 0) (:call StartThread)
    (:la 4 thQ) (:call CreateThread) (:store 2 qid) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (:li 4 2000) (:call DelayThread)
    ,@(logc #\D)
    (lw 31 28 29) (lw 16 24 29) (addiu 29 29 32) (jr 31) (addiu 2 0 0)
    ;; ---- R (a0 = the box): ReceiveMbx, the payload kept
    r (addiu 29 29 -24) (sw 31 20 29)
    (addu 5 4 0) (:la 4 rmsg) (:call ReceiveMbx)
    (:load 8 rmsg) (lw 9 8 8) (sll 0 0 0) (:store 9 r-payload)
    ,@(logc #\r) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- a numbered receiver (a0 = {its number's letter, the box}): logs its letter and its message's payload
    tt (addiu 29 29 -32) (sw 31 28 29) (sw 16 24 29)
    (addu 16 4 0) (sw 0 16 29)
    (addiu 4 29 16) (lw 5 4 16) (sll 0 0 0) (:call ReceiveMbx)
    (lw 4 0 16) (sll 0 0 0) (:call logc)
    (lw 8 16 29) (sll 0 0 0) (lw 4 8 8) (sll 0 0 0) (addiu 4 4 48) (:call logc)
    (lw 31 28 29) (lw 16 24 29) (addiu 29 29 32) (jr 31) (sll 0 0 0)
    ;; ---- X (a0 = the box): ReceiveMbx's result kept
    x (addiu 29 29 -24) (sw 31 20 29)
    (addu 5 4 0) (:la 4 xmsg) (:call ReceiveMbx) (:store 2 r-x)
    ,@(logc #\x) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- V (a0 = the box): the message kept
    v (addiu 29 29 -24) (sw 31 20 29)
    (addu 5 4 0) (:la 4 vmsg) (:call ReceiveMbx)
    ,@(logc #\v) (addiu 8 0 1) (:store 8 spin) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- Q: spins until V sets the word
    q (addiu 29 29 -24) (sw 31 20 29) (addiu 16 0 #x5A5)
    qloop (:load 8 spin) (beq 8 0 qloop) (sll 0 0 0)
    (:store 16 qkept) ,@(logc #\q) (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- the handler of line 9
    inth (addiu 29 29 -24) (sw 31 20 29)
    (:load 4 ibox) (:la 5 h1) (:call SendMbx) (:store 2 r-h-send)
    (:load 4 ibox) (:la 5 h1) (:call iSendMbx) (:store 2 r-h-isend)
    (:load 4 ibox) (:la 5 sth) (:call iReferMbxStatus) (:store 2 r-h-irefer)
    (:load 4 ibox) (:la 5 st8) (:call ReferMbxStatus) (:store 2 r-h-refer)
    ,@(logc #\h)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 1)
    ;; ---- logc(a0): the next letter of the log
    logc (:load 8 logpos) (:la 9 logbuf) (addu 9 9 8) (sb 4 0 9) (addiu 8 8 1) (:store 8 logpos) (jr 31) (sll 0 0 0)
    ;; ---- imports
    (:import "thbase" #x0101 (4 CreateThread) (6 StartThread) (33 DelayThread))
    (:import "thmsgbx" #x0101 (4 CreateMbx) (5 DeleteMbx) (6 SendMbx) (7 iSendMbx) (8 ReceiveMbx) (9 PollMbx)
             (11 ReferMbxStatus) (12 iReferMbxStatus))
    (:import "intrman" #x0102 (4 RegisterIntrHandler) (6 EnableIntr))
    ;; ---- data: boxes' {attr, option}; messages {next, priority, payload}; threads; statuses of 7 words
    fifo 0 #x55 mspri 4 0 thpri 1 0 badattr 2 0 brkparam 4 0
    m1 0 3 1 m2 0 2 2 m3 0 1 3
    n1 0 3 1 n2 0 2 2 n3 0 1 3 n4 0 2 4
    k1 (:ptr k2) 0 0 k2 0 0 0
    w1 0 0 #xBEEF
    x1 0 3 1 x2 0 2 2 x3 0 1 3
    y1 0 3 1 y2 0 2 2 y3 0 1 3
    q1 0 0 1 q2 0 0 2 q3 0 0 3 h1 0 0 4
    thR #x02000000 0 (:ptr r) #x800 7
    thA1 #x02000000 0 (:ptr tt) #x800 7 thA2 #x02000000 0 (:ptr tt) #x800 6 thA3 #x02000000 0 (:ptr tt) #x800 5
    thB1 #x02000000 0 (:ptr tt) #x800 7 thB2 #x02000000 0 (:ptr tt) #x800 6 thB3 #x02000000 0 (:ptr tt) #x800 5
    thX #x02000000 0 (:ptr x) #x800 7
    thV #x02000000 0 (:ptr v) #x800 6
    thQ #x02000000 0 (:ptr q) #x800 30
    pa1 49 0 pa2 50 0 pa3 51 0 pb1 49 0 pb2 50 0 pb3 51 0
    st1 0 0 0 0 0 0 0 st2 0 0 0 0 0 0 0 st4a 0 0 0 0 0 0 0 st4b 0 0 0 0 0 0 0
    st5 0 0 0 0 0 0 0 st6 0 0 0 0 0 0 0 st7 0 0 0 0 0 0 0 st8 0 0 0 0 0 0 0 sth 0 0 0 0 0 0 0
    rmsg 0 xmsg 0 vmsg 0 pm 0 ibox 0 spin 0 qid 0 qkept 0
    r-send 0 r-payload 0 r-poll0 0 r-poll1 0 r-bad-send 0 r-bad-recv 0 r-bad-poll 0 r-bad-refer 0 r-bad-attr 0
    r-isend 0 r-del 0 r-after-del 0 r-x 0 r-h-send 0 r-h-isend 0 r-h-irefer 0 r-h-refer 0
    logpos 0
    logbuf 0 0 0 0 0 0 0 0 0 0))

(defun kcall (lib fn &rest args)
  "library LIB's function FN with ARGS, as a thread's import calls it -> v0"
  (loop for a in args for r from 4 below 8 do (iop-set-gpr r (ldb (byte 32 0) a)))
  (iop-set-gpr 31 #x6FF00)
  (iop-library-call lib fn)
  (iop-gpr 2))

(defun iopmbx-main ()
  (stage-reset)
  (iop-cpu-reset)
  (iop-kernel-reset)
  (setq *kern-log* 0)
  (multiple-value-bind (words relocs labels) (irx-assemble *mbx-items*)
    (let* ((v (make-irx words #() (* 4 (length words)) relocs "testX" #x0101))
           (id (iop-load-module #x100000 (put-file v #x100000)))
           (base (aref *iop-mod-base* 0)))
      (flet ((adr (l) (+ base (irx-label labels l)))
             (at (l) (iop-ram (+ base (irx-label labels l))))
             (text-at (l n) (coerce (loop for i below n collect (code-char (ram-read8 (+ +iop-flat+ base (irx-label labels l) i))))
                                    'string)))
        (flet ((status (l) (loop for k below 5 collect (iop-ram (+ (adr l) (* 4 k)))))
               (ring (l n)                ; N payloads from the status's top message on
                 (loop with m = (iop-ram (+ (adr l) 16)) repeat n collect (iop-ram (+ m 8)) do (setq m (iop-ram m)))))
          (check "the module loads" id 1)
          (mem-write 8 #x180010 109) (mem-write 8 #x180011 0)
          (iop-start-module 1 #x180010 1 0 0)
          (iop-run 40000)
          (check "in arrival order: attr 0, option #x55, no waiter, 3 messages, the top m1"
                 (status 'st1) (list 0 #x55 0 3 (adr 'm1)))
          (check "their payloads from the top: 1, 2, 3, then m1 again" (ring 'st1 4) '(1 2 3 1))
          (check "by priority (attribute 4): the top n3, payloads 3, 2, 1; a fourth of priority 2 after the one there"
                 (list (iop-ram (+ (adr 'st2) 16)) (ring 'st2 4)) (list (adr 'n3) '(3 2 4 1)))
          (check "a message sent into an empty box points at itself" (at 'k1) (adr 'k1))
          (check "R waits: one waiting thread, no message" (status 'st4a) (list 0 #x55 1 0 0))
          (check "the send gives R #xBEEF at once: 0, R logged before the start"
                 (list (at 'r-send) (at 'r-payload) (text-at 'logbuf 2)) (list 0 #xBEEF "ra"))
          (check "after it: no waiter, no message" (status 'st4b) (list 0 #x55 0 0 0))
          (check "three receivers waiting" (list (iop-ram (+ (adr 'st5) 8)) (iop-ram (+ (adr 'st6) 8))) '(3 3))
          (check "messages 1, 2, 3 to receivers 1, 2, 3 in arrival order, to 3, 2, 1 by priority"
                 (text-at 'logbuf 16) "ra112233|312213|")
          (check "PollMbx: KE_MBOX_NOMSG, then 0 and q1; one message left, q2"
                 (list (at 'r-poll0) (at 'r-poll1) (at 'pm) (iop-ram (+ (adr 'st7) 12)) (iop-ram (+ (adr 'st7) 16)))
                 (list (wrap 32 -424) 0 (adr 'q1) 1 (adr 'q2)))
          (check "unknown boxes: KE_UNKNOWN_MBXID for send, receive, poll and status"
                 (list (at 'r-bad-send) (at 'r-bad-recv) (at 'r-bad-poll) (at 'r-bad-refer))
                 (make-list 4 :initial-element (wrap 32 -410)))
          (check "attribute 2: KE_ILLEGAL_ATTR; iSendMbx from a thread: KE_ILLEGAL_CONTEXT"
                 (list (at 'r-bad-attr) (at 'r-isend)) (list (wrap 32 -401) (wrap 32 -100)))
          (check "DeleteMbx: 0, X gets KE_WAIT_DELETE and runs first; the box gone"
                 (list (at 'r-del) (at 'r-x) (text-at 'logbuf 18) (at 'r-after-del))
                 (list 0 (wrap 32 -425) "ra112233|312213|xd" (wrap 32 -410)))
          (check "the start delays, V waits, Q spins" (list *iop-idle* *iop-cur*) (list 0 (at 'qid)))
          (iop-intc-raise 9)
          (iop-run 200000)
          (check "in the handler: SendMbx and ReferMbxStatus KE_ILLEGAL_CONTEXT, iSendMbx 0, then no waiter"
                 (list (at 'r-h-send) (at 'r-h-refer) (at 'r-h-isend) (at 'r-h-irefer) (iop-ram (+ (adr 'sth) 8)))
                 (list (wrap 32 -100) (wrap 32 -100) 0 0 0))
          (check "V got h1 after the handler, Q went on (its s0 kept), then the start's delay ended"
                 (list (at 'vmsg) (at 'qkept) (text-at 'logbuf (at 'logpos))) (list (adr 'h1) #x5A5 "ra112233|312213|xdhvqD"))
          (check "the start returned 0" (aref *iop-mod-start* 0) 0)
          ;; the summary's lines of the IOP's threads: each one left, dormant, with the last kernel call it made
          (iop-say-threads)
          ;; a ring broken by the program: q1's next points at q3, which points at itself
          (setq *iop-in-intr* 0)
          (let ((b (kcall 19 4 (adr 'brkparam))))
            (kcall 19 6 b (adr 'q1))
            (iop-put (adr 'q1) (adr 'q3)) (iop-put (adr 'q3) (adr 'q3))
            (iop-put (+ (adr 'q2) 4) 9)
            (setq *iop-halt* 0)
            (kcall 19 6 b (adr 'q2))
            (check "a send into that ring: the IOP stops" *iop-halt* 1))))))
  nil)

(iopmbx-main)
