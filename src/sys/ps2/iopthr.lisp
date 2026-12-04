;;;; iopthr.lisp - the IOP kernel's threads (thbase), semaphores (thsemap), event flags (thevent), message boxes (thmsgbx), delays, alarms and the system clock, as HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The behaviour of the IOP's threadman as ps2sdk's reimplementation of it
;;;; describes it [PS2SDK] iop/system/threadman (thbase.c, thsemap.c,
;;;; thevent.c, thmsgbx.c, thcommon.c), with its error codes (kerr.h):
;;;;
;;;; - a thread has a priority from 1 (highest) to 126; each priority has a
;;;;   ready queue in order; the highest priority ready thread runs. A thread
;;;;   made ready goes to the back of its queue; one preempted goes to the
;;;;   front. Starting or waking a thread of a higher priority than the one
;;;;   running switches to it at once (thread_start); from an interrupt
;;;;   handler (the i- functions) the switch waits for the handler's end.
;;;; - CreateThread(param {attr, option, entry, stacksize, priority}): the
;;;;   stack (stacksize rounded up to 256) from sysmem, gp the creator's; the
;;;;   thread is dormant. StartThread(id, arg): a0 = arg, sp the stack's top,
;;;;   ra ExitThread (a return from the thread's function exits it), gp.
;;;; - SleepThread uses one of the thread's wakeups if it has any, else waits;
;;;;   WakeupThread readies a sleeping thread, else counts a wakeup;
;;;;   CancelWakeupThread returns the count and clears it.
;;;; - DelayThread(usec) waits USec2SysClock(usec) of the system clock, which
;;;;   counts the IOP's cycles (36.864 MHz). The kernel's own timer, a
;;;;   hardware timer the real threadman takes for itself, is here the INTC
;;;;   line 16 (timer 5): due delays raise it, and its handler, the kernel's
;;;;   own, readies their threads.
;;;; - Semaphores: WaitSema takes a count or waits (in arrival order, or by
;;;;   priority with attribute 1); SignalSema readies the first waiter or
;;;;   counts up to the maximum (KE_SEMA_OVF past it); PollSema KE_SEMA_ZERO at
;;;;   0; DeleteSema readies its waiters with KE_WAIT_DELETE.
;;;; - Event flags: WaitEventFlag(id, bits, mode, resbits) with mode 0 all
;;;;   the bits, 1 any of them, #x10 clear the flag when satisfied; one waiter
;;;;   only unless the flag's attribute is 2 (KE_EVF_MULTI); SetEventFlag
;;;;   readies the waiters it satisfies, writing their resbits.
;;;; - Message boxes: a message is the sender's own memory, its first word
;;;;   the next message and its byte 4 its priority; a box keeps a ring of
;;;;   them through that word, by its newest. SendMbx gives the message to
;;;;   the first waiting receiver (in arrival order, or by priority with
;;;;   attribute 1), writing it to the receiver's msgvar, else puts it at the
;;;;   ring's end (with attribute 4: after those of its priority or a higher
;;;;   one); ReceiveMbx takes the oldest or waits; PollMbx KE_MBOX_NOMSG with
;;;;   none; DeleteMbx readies its waiters with KE_WAIT_DELETE. Receivers
;;;;   waiting in arrival order are counted and woken as those by priority
;;;;   are, as a console shows ([PS2AUTOTESTS] kernel/iop/messagebox; ps2sdk's
;;;;   thmsgbx.c counts only the latter, so its SendMbx would queue). The calls
;;;;   without i- are refused in an interrupt handler, iSendMbx and
;;;;   iReferMbxStatus outside one (KE_ILLEGAL_CONTEXT).
;;;; - Alarms: SetAlarm(clock, handler, arg) calls handler(arg) from the
;;;;   kernel's timer interrupt CLOCK from now (at least USec2SysClock(100),
;;;;   written back to CLOCK); the handler's result is the next interval
;;;;   (raised to that least) or 0, which ends the alarm. One handler and
;;;;   argument pair is set once (KE_FOUND_HANDLER); CancelAlarm ends it
;;;;   (KE_NOTFOUND_HANDLER when not set, as during its own call). Due
;;;;   delays and alarms are served earliest first, equal ones in the order
;;;;   they were set, as threadman keeps both in one list.
;;;; Thread and object ids are small numbers here, not the real kernel's
;;;; handles (an address and a tag), which programs only pass back.
;;;;
;;;; Context: a thread's registers, hi, lo, pc and SR (*IOP-CTX*, 40 words a
;;;; thread) are saved when it stops running and loaded when it runs again.
;;;; A kernel call that waits saves the caller with pc at its return address
;;;; and the result in v0 set when it is released.

(in-package :sys.ps2)

(defconstant +iop-thr-max+ 128)
(defconstant +ths-run+ 1)
(defconstant +ths-ready+ 2)
(defconstant +ths-wait+ 4)
(defconstant +ths-dormant+ 16)
(defconstant +tsw-sleep+ 1)
(defconstant +tsw-delay+ 2)
(defconstant +tsw-sema+ 3)
(defconstant +tsw-evf+ 4)
(defconstant +tsw-mbx+ 5)
(defconstant +iop-kernel-timer-line+ 16)  ; counter 5's (iopcnt.lisp)
(defconstant +iop-no-wake+ #xFFFFFFFFFFFFFFFF)
(defconstant +ke-ok+ 0)
(defconstant +ke-illegal-context+ -100)
(defconstant +ke-cpudi+ -102)
(defconstant +ke-found-handler+ -104)
(defconstant +ke-notfound-handler+ -105)
(defconstant +ke-illegal-attr+ -401)
(defconstant +ke-illegal-entry+ -402)
(defconstant +ke-illegal-priority+ -403)
(defconstant +ke-illegal-stack-size+ -404)
(defconstant +ke-illegal-mode+ -405)
(defconstant +ke-illegal-thid+ -406)
(defconstant +ke-unknown-thid+ -407)
(defconstant +ke-unknown-semid+ -408)
(defconstant +ke-unknown-evfid+ -409)
(defconstant +ke-unknown-mbxid+ -410)
(defconstant +ke-dormant+ -413)
(defconstant +ke-not-dormant+ -414)
(defconstant +ke-sema-zero+ -419)
(defconstant +ke-sema-ovf+ -420)
(defconstant +ke-evf-cond+ -421)
(defconstant +ke-evf-multi+ -422)
(defconstant +ke-evf-ilpat+ -423)
(defconstant +ke-mbox-nomsg+ -424)
(defconstant +ke-wait-delete+ -425)

(declaim (type (simple-array (unsigned-byte 32) (128)) *ithr-status* *ithr-prio* *ithr-iprio* *ithr-attr* *ithr-option*
               *ithr-entry* *ithr-stack* *ithr-ssize* *ithr-gp* *ithr-wtype* *ithr-wid* *ithr-wakeups* *ithr-seq*
               *ithr-evbits* *ithr-evmode*)
         (type (simple-array (unsigned-byte 64) (128)) *ithr-wake*)
         (type (simple-array (unsigned-byte 32) (5120)) *iop-ctx*)
         (type (unsigned-byte 32) *iop-cur* *iop-seq-back* *iop-seq-front* *iop-in-intr*)
         (type (unsigned-byte 64) *iop-cycles*))
(defmacro defithr (name) `(defparameter ,name (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)))
(defithr *ithr-status*) (defithr *ithr-prio*) (defithr *ithr-iprio*) (defithr *ithr-attr*) (defithr *ithr-option*)
(defithr *ithr-entry*) (defithr *ithr-stack*) (defithr *ithr-ssize*) (defithr *ithr-gp*) (defithr *ithr-wtype*)
(defithr *ithr-wid*) (defithr *ithr-wakeups*) (defithr *ithr-seq*) (defithr *ithr-evbits*) (defithr *ithr-evmode*)
(declaim (type (simple-array (unsigned-byte 32) (128)) *ithr-lastcall*))
(defithr *ithr-lastcall*)                ; the last kernel function the thread called: library * 256 + function
(defparameter *ithr-wake* (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *iop-ctx* (make-array 5120 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-cur* 0)               ; the thread running, 0 none
(defparameter *iop-seq-back* #x80000000) ; the order of ready and waiting threads: back ones count up,
(defparameter *iop-seq-front* #x7FFFFFFF) ; front ones down
(defparameter *iop-in-intr* 0)           ; 1 while interrupt handlers run (QueryIntrContext)
(defparameter *iop-cycles* 0)            ; the IOP's clock: its cycles since the reset

;; semaphores, event flags and message boxes: 1 to 127
(declaim (type (simple-array (unsigned-byte 32) (128)) *isem-used* *isem-count* *isem-max* *isem-init* *isem-attr*
               *isem-option* *ievf-used* *ievf-bits* *ievf-init* *ievf-attr* *ievf-option*))
(defithr *isem-used*) (defithr *isem-count*) (defithr *isem-max*) (defithr *isem-init*) (defithr *isem-attr*) (defithr *isem-option*)
(defithr *ievf-used*) (defithr *ievf-bits*) (defithr *ievf-init*) (defithr *ievf-attr*) (defithr *ievf-option*)
(declaim (type (simple-array (unsigned-byte 32) (128)) *imbx-used* *imbx-attr* *imbx-option* *imbx-newest* *imbx-count*))
(defithr *imbx-used*) (defithr *imbx-attr*) (defithr *imbx-option*)
(defithr *imbx-newest*)                  ; the ring's newest message (its next is the oldest), 0 none
(defithr *imbx-count*)                   ; the messages in the ring

;; alarms: 1 to 63, each a handler and its argument called at a time of the system clock
(defconstant +iop-alarms+ 64)
(defconstant +iop-min-wait+ 3686)        ; USec2SysClock(100): threadman's least wait ([PS2SDK] thcommon.c init_timer)
(declaim (type (simple-array (unsigned-byte 32) (64)) *ialm-used* *ialm-cb* *ialm-arg* *ialm-seq*)
         (type (simple-array (unsigned-byte 64) (64)) *ialm-target*)
         (type (unsigned-byte 32) *ialm-calling* *ialm-full-said*))
(defparameter *ialm-used* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; 1 set, 2 its handler runs
(defparameter *ialm-cb* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ialm-arg* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ialm-seq* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; its order among equal times
(defparameter *ialm-target* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *ialm-calling* 0)          ; the alarm whose handler runs, 0 none
(defparameter *ialm-full-said* 0)        ; 1: a SetAlarm with all the alarms set was said

(defun iop-thr-reset ()
  "no thread, semaphore, event flag, message box or alarm; the kernel's timer line enabled"
  (dotimes (i +iop-thr-max+)
    (setf (aref *ithr-status* i) 0 (aref *isem-used* i) 0 (aref *ievf-used* i) 0 (aref *imbx-used* i) 0))
  (dotimes (i +iop-alarms+) (setf (aref *ialm-used* i) 0))
  (setq *iop-cur* 0 *iop-in-intr* 0 *iop-cycles* 0 *ialm-calling* 0
        *iop-seq-back* #x80000000 *iop-seq-front* #x7FFFFFFF)
  ;; the kernel's counter, 5 (threadman's AllocHardTimer(1, 32, 1) at boot takes it, [PS2SDK] thcommon.c): the
  ;; system clock, running free, its line at each target
  (icnt-reset)
  (icnt-write 5 4 #x50)
  (iop-next-wake-update)
  ;; the lines the kernel holds: its timer, and VBLANK start and end (vblank.irx's)
  (setq *iop-imask* (logior *iop-imask* (ash 1 +iop-kernel-timer-line+) 1 (ash 1 11)))
  nil)

;;; ---- contexts and the ready queues -----------------------------------------------------------

(defun iop-thr-save (id)
  "the CPU's state into thread ID's context"
  (declare (type (unsigned-byte 32) id))
  (let ((b (* id 40)))
    (dotimes (r 32) (setf (aref *iop-ctx* (+ b r)) (iop-gpr r)))
    (setf (aref *iop-ctx* (+ b 32)) (ldb (byte 32 0) (mips-hi *iop*))
          (aref *iop-ctx* (+ b 33)) (ldb (byte 32 0) (mips-lo *iop*))
          (aref *iop-ctx* (+ b 34)) (mips-pc *iop*)
          (aref *iop-ctx* (+ b 35)) (aref (mips-cop0 *iop*) 12)))
  nil)

(defun iop-thr-save-exc (id)
  "what an exception interrupted (*IOP-EXC-CTX*) into thread ID's context, to go on at EPC with SR as rfe leaves it"
  (declare (type (unsigned-byte 32) id))
  (let ((b (* id 40)) (sr (aref *iop-exc-ctx* 35)))
    (dotimes (r 34) (setf (aref *iop-ctx* (+ b r)) (aref *iop-exc-ctx* r)))
    (setf (aref *iop-ctx* (+ b 34)) (aref *iop-exc-ctx* 34)
          (aref *iop-ctx* (+ b 35)) (logior (logand sr #xFFFFFFF0) (logand (ash sr -2) #xF))))
  nil)

(defun iop-thr-load (id)
  "thread ID runs: its context into the CPU"
  (declare (type (unsigned-byte 32) id))
  (let ((b (* id 40)))
    (dotimes (r 32) (iop-set-gpr r (aref *iop-ctx* (+ b r))))
    (setf (mips-hi *iop*) (aref *iop-ctx* (+ b 32)) (mips-lo *iop*) (aref *iop-ctx* (+ b 33))
          (aref (mips-cop0 *iop*) 12) (aref *iop-ctx* (+ b 35)))
    (mips-reset *iop* (aref *iop-ctx* (+ b 34))))
  (setf (aref *ithr-status* id) +ths-run+)
  (setq *iop-cur* id *iop-idle* 0)
  nil)

(defun iop-ready (id front)
  "thread ID ready: at the back of its priority's queue, or at the front (FRONT 1)"
  (declare (type (unsigned-byte 32) id front))
  (setf (aref *ithr-status* id) +ths-ready+)
  (if (= front 1)
      (setf (aref *ithr-seq* id) *iop-seq-front* *iop-seq-front* (- *iop-seq-front* 1))
      (setf (aref *ithr-seq* id) *iop-seq-back* *iop-seq-back* (+ *iop-seq-back* 1)))
  nil)

(defun iop-best-ready ()
  "the ready thread to run next -> its id, or 0"
  (let ((best 0))
    (declare (type (unsigned-byte 32) best))
    (loop for i from 1 below +iop-thr-max+ do
      (when (and (= (aref *ithr-status* i) +ths-ready+)
                 (or (= best 0) (< (aref *ithr-prio* i) (aref *ithr-prio* best))
                     (and (= (aref *ithr-prio* i) (aref *ithr-prio* best)) (< (aref *ithr-seq* i) (aref *ithr-seq* best)))))
        (setq best i)))
    best))

(defun iop-schedule ()
  "the current thread stopped running: the best ready one runs, or the IOP idles"
  (let ((b (iop-best-ready)))
    (if (= b 0)
        (setq *iop-cur* 0 *iop-idle* 1)
        (iop-thr-load b)))
  nil)

(defun iop-preempt ()
  "after a kernel call that readied threads (the caller already set to return): a ready thread of a higher
   priority than the caller runs, the caller first in its queue"
  (let ((b (iop-best-ready)) (c *iop-cur*))
    (when (and (/= b 0) (/= c 0) (< (aref *ithr-prio* b) (aref *ithr-prio* c)))
      (iop-thr-save c)
      (iop-ready c 1)
      (iop-thr-load b)))
  nil)

(defun iop-wait (wtype wid result)
  "the calling thread waits (WTYPE, WID): it returns RESULT when released; another runs"
  (declare (type (unsigned-byte 32) wtype wid result))
  (let ((c *iop-cur*))
    (iop-return result)
    (iop-thr-save c)
    (setf (aref *ithr-status* c) +ths-wait+ (aref *ithr-wtype* c) wtype (aref *ithr-wid* c) wid
          (aref *ithr-seq* c) *iop-seq-back*)
    (setq *iop-seq-back* (+ *iop-seq-back* 1))
    (iop-schedule))
  nil)

(defun iop-release (id result)
  "waiting thread ID ready again, returning RESULT"
  (declare (type (unsigned-byte 32) id result))
  (setf (aref *iop-ctx* (+ (* id 40) 2)) result (aref *ithr-wtype* id) 0 (aref *ithr-wid* id) 0)
  (iop-ready id 0)
  nil)

(defun iop-first-waiter (wtype wid by-prio)
  "the thread first in the queue of the object WID of WTYPE (by arrival, or by priority then arrival) -> its id or 0"
  (declare (type (unsigned-byte 32) wtype wid by-prio))
  (let ((best 0))
    (declare (type (unsigned-byte 32) best))
    (loop for i from 1 below +iop-thr-max+ do
      (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) wtype) (= (aref *ithr-wid* i) wid)
                 (or (= best 0)
                     (and (= by-prio 1) (< (aref *ithr-prio* i) (aref *ithr-prio* best)))
                     (and (or (= by-prio 0) (= (aref *ithr-prio* i) (aref *ithr-prio* best)))
                          (< (aref *ithr-seq* i) (aref *ithr-seq* best)))))
        (setq best i)))
    best))

;;; ---- the system clock and delays -------------------------------------------------------------

(defun usec-to-sysclock (us)
  "USec2SysClock: the IOP's cycles in US microseconds (36.864 a microsecond)"
  (declare (type (unsigned-byte 32) us))
  (floor (* us 36864) 1000))

(defun iop-next-wake-update ()
  "the kernel's counter's target at the first delay's or alarm's end (with none, a turn of the counter away)"
  (let ((w +iop-no-wake+))
    (declare (type (unsigned-byte 64) w))
    (loop for i from 1 below +iop-thr-max+ do
      (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-delay+) (< (aref *ithr-wake* i) w))
        (setq w (aref *ithr-wake* i))))
    (loop for i from 1 below +iop-alarms+ do
      (when (and (= (aref *ialm-used* i) 1) (< (aref *ialm-target* i) w))
        (setq w (aref *ialm-target* i))))
    (icnt-sync 5)
    (icnt-write 5 8 (wrap 32 (+ (aref (rcnt-count *icnt*) 5)
                                (cond ((= w +iop-no-wake+) #xFFFFFFFF)
                                      ((<= w *iop-cycles*) 1)
                                      (t (min #xFFFFFFFF (- w *iop-cycles*))))))))
  nil)

(defun iop-kernel-timer ()
  "the kernel's timer interrupt: the counter's status read (and so cleared, as threadman's handler does), then the
   delays and alarms due -> 1 when an alarm's handler was called (its return goes on with them), else 0"
  (icnt-read 5 4)
  (iop-kernel-timer-go))

(defun iop-earlier (t1 s1 t2 s2)
  "is the time T1 set in order S1 before T2 set in S2"
  (declare (type (unsigned-byte 64) t1 t2) (type (unsigned-byte 32) s1 s2))
  (or (< t1 t2) (and (= t1 t2) (< s1 s2))))

(defun iop-due-delay ()
  "the thread whose delay is over, earliest first -> its id, or 0"
  (let ((d 0))
    (declare (type (unsigned-byte 32) d))
    (loop for i from 1 below +iop-thr-max+ do
      (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-delay+)
                 (<= (aref *ithr-wake* i) *iop-cycles*)
                 (or (= d 0) (iop-earlier (aref *ithr-wake* i) (aref *ithr-seq* i) (aref *ithr-wake* d) (aref *ithr-seq* d))))
        (setq d i)))
    d))

(defun iop-due-alarm ()
  "the alarm whose time came, earliest first -> its index, or 0"
  (let ((a 0))
    (declare (type (unsigned-byte 32) a))
    (loop for i from 1 below +iop-alarms+ do
      (when (and (= (aref *ialm-used* i) 1) (<= (aref *ialm-target* i) *iop-cycles*)
                 (or (= a 0) (iop-earlier (aref *ialm-target* i) (aref *ialm-seq* i) (aref *ialm-target* a) (aref *ialm-seq* a))))
        (setq a i)))
    a))

(defun iop-kernel-timer-go ()
  "the delays and alarms due, earliest first: a delay's thread ready; an alarm's handler called in the interrupt
   (-> 1, IOP-ALARM-RETURNED goes on); none left: the counter's next target (-> 0)"
  (let ((r 0))
    (declare (type (unsigned-byte 32) r))
    (loop
      (let ((d (iop-due-delay)) (a (iop-due-alarm)))
        (declare (type (unsigned-byte 32) d a))
        (cond ((and (= d 0) (= a 0))
               (iop-next-wake-update)
               (return))
              ((or (= a 0)
                   (and (/= d 0) (iop-earlier (aref *ithr-wake* d) (aref *ithr-seq* d)
                                              (aref *ialm-target* a) (aref *ialm-seq* a))))
               (iop-release d 0))
              (t (setf (aref *ialm-used* a) 2)
                 (setq *ialm-calling* a *iop-in-intr* 1 r 1)
                 (iop-call-guest (aref *ialm-cb* a) (aref *ialm-arg* a) 0 +iop-intr-stack+ +iop-cont-alarm+)
                 (return)))))
    r))

(defun iop-alarm-returned (v)
  "the handler of alarm *IALM-CALLING* returned V: 0 ends the alarm, else its next time is V on (at least the
   least wait); the interrupt goes on with the delays and alarms still due, then the next line"
  (declare (type (unsigned-byte 32) v))
  (let ((a *ialm-calling*))
    (setq *ialm-calling* 0)
    (if (= v 0)
        (setf (aref *ialm-used* a) 0)
        (setf (aref *ialm-used* a) 1
              (aref *ialm-target* a) (wrap 64 (+ (aref *ialm-target* a) (max v +iop-min-wait+)))
              (aref *ialm-seq* a) *iop-seq-back*
              *iop-seq-back* (+ *iop-seq-back* 1)))
    (when (= (iop-kernel-timer-go) 0) (iop-intr-next)))
  nil)

(defun iop-alarm-find (cb arg)
  "the alarm set with handler CB and argument ARG (not one whose handler runs) -> its index, or 0"
  (declare (type (unsigned-byte 32) cb arg))
  (let ((k 0))
    (declare (type (unsigned-byte 32) k))
    (loop for i from 1 below +iop-alarms+ do
      (when (and (= (aref *ialm-used* i) 1) (= (aref *ialm-cb* i) cb) (= (aref *ialm-arg* i) arg))
        (setq k i)
        (return)))
    k))

(defun iop-set-alarm (fn clock cb arg)
  "SetAlarm (FN 35) or iSetAlarm (36) (clock, cb, arg): CB(ARG) called in the kernel's timer interrupt when the 64-bit
   count at CLOCK (raised to the least wait, and written back so) has passed"
  (declare (type (unsigned-byte 32) fn clock cb arg))
  (cond ((/= (if (= fn 36) 1 0) *iop-in-intr*) (iop-return (wrap 32 +ke-illegal-context+)))
        ((/= (iop-alarm-find cb arg) 0) (iop-return (wrap 32 +ke-found-handler+)))
        (t (let ((k 0))
             (declare (type (unsigned-byte 32) k))
             (loop for i from 1 below +iop-alarms+ do (when (= (aref *ialm-used* i) 0) (setq k i) (return)))
             (if (= k 0)
                 (progn (when (= *ialm-full-said* 0)
                          (setq *ialm-full-said* 1)
                          (say 0 "iop: SetAlarm with the kit's " (udec (- +iop-alarms+ 1))
                               " alarms all set: it returns KE_NO_MEMORY (-400) (said once)"))
                        (iop-return (wrap 32 +ke-no-memory+)))
                 (progn
                   (when (and (= (iop-mem32 (+ clock 4)) 0) (< (iop-mem32 clock) +iop-min-wait+))
                     (iop-mem-write32 clock +iop-min-wait+))
                   (setf (aref *ialm-used* k) 1 (aref *ialm-cb* k) cb (aref *ialm-arg* k) arg
                         (aref *ialm-target* k) (wrap 64 (+ *iop-cycles* (logior (iop-mem32 clock)
                                                                                (ash (iop-mem32 (+ clock 4)) 32))))
                         (aref *ialm-seq* k) *iop-seq-back*)
                   (setq *iop-seq-back* (+ *iop-seq-back* 1))
                   (iop-next-wake-update)
                   (iop-return 0))))))
  nil)

(defun iop-cancel-alarm (fn cb arg)
  "CancelAlarm (FN 37) or iCancelAlarm (38) (cb, arg): the alarm ends; the counter's target stays (threadman's
   handler finds nothing due there)"
  (declare (type (unsigned-byte 32) fn cb arg))
  (if (/= (if (= fn 38) 1 0) *iop-in-intr*)
      (iop-return (wrap 32 +ke-illegal-context+))
      (let ((k (iop-alarm-find cb arg)))
        (if (= k 0)
            (iop-return (wrap 32 +ke-notfound-handler+))
            (progn (setf (aref *ialm-used* k) 0) (iop-return 0)))))
  nil)

;;; ---- thbase ----------------------------------------------------------------------------------

(defun iop-say-threads ()
  "the IOP's threads, for the summary (--log 1): status, priority, wait, pc, ra, the last kernel function called"
  (say 0 "iop: running " (udec *iop-cur*) ", idle " (udec *iop-idle*) ", in an interrupt " (udec *iop-in-intr*)
       ", I_STAT " (hex *iop-istat* 8) " I_MASK " (hex *iop-imask* 8) " DICR " (hex (aref *iop-dma* 29) 8)
       " DICR2 " (hex (aref *iop-dma* 61) 8))
  (loop for i from 1 below +iop-thr-max+ do
    (unless (= (aref *ithr-status* i) 0)
      (say 0 "iop: thread " (udec i) " status " (udec (aref *ithr-status* i)) " prio " (udec (aref *ithr-prio* i))
           " wait " (udec (aref *ithr-wtype* i)) " id " (udec (aref *ithr-wid* i))
           " pc " (hex (aref *iop-ctx* (+ (* i 40) 34)) 8) " ra " (hex (aref *iop-ctx* (+ (* i 40) 31)) 8)
           " last call library " (udec (ash (aref *ithr-lastcall* i) -8))
           " function " (udec (logand (aref *ithr-lastcall* i) 255)))))
  nil)

(defun iop-thr-id (id)
  "a thread id a call names (0 the caller) -> the index, or 0 when there is no such thread"
  (declare (type (unsigned-byte 32) id))
  (cond ((= id 0) *iop-cur*)
        ((and (< id +iop-thr-max+) (/= (aref *ithr-status* id) 0)) id)
        (t 0)))

(defun iop-create-thread (param)
  "CreateThread(param) -> the thread's id, or an error"
  (declare (type (unsigned-byte 32) param))
  (let ((attr (iop-mem32 param)) (entry (iop-mem32 (+ param 8))) (ssize (iop-mem32 (+ param 12)))
        (prio (iop-mem32 (+ param 16))) (id 0))
    (declare (type (unsigned-byte 32) attr entry ssize prio id))
    (cond ((= *iop-in-intr* 1) +ke-illegal-context+)
          ((/= (logand attr (lognot #x03300008)) 0) +ke-illegal-attr+)
          ((> prio 126) +ke-illegal-priority+)
          ((/= (logand entry 3) 0) +ke-illegal-entry+)
          ((< ssize #x130) +ke-illegal-stack-size+)
          (t
           (loop for i from 1 below +iop-thr-max+ do (when (= (aref *ithr-status* i) 0) (setq id i) (return)))
           (let* ((size (* 256 (ceiling ssize 256))) (stack (if (= id 0) 0 (iop-alloc 1 size 0))))
             (declare (type (unsigned-byte 32) size stack))
             (if (or (= id 0) (= stack 0))
                 +ke-no-memory+
                 (progn
                   (setf (aref *ithr-status* id) +ths-dormant+ (aref *ithr-iprio* id) prio (aref *ithr-prio* id) prio
                         (aref *ithr-attr* id) attr (aref *ithr-option* id) (iop-mem32 (+ param 4))
                         (aref *ithr-entry* id) entry (aref *ithr-stack* id) stack (aref *ithr-ssize* id) size
                         (aref *ithr-gp* id) (iop-gpr 28) (aref *ithr-wakeups* id) 0 (aref *ithr-wtype* id) 0)
                   ;; the real threadman fills the stack with #xFF unless TH_NO_FILLSTACK
                   (when (= (logand attr #x00100000) 0)
                     (dotimes (k (- size #x30)) (iop-bus-write 8 (+ stack k) #xFF)))
                   id)))))))

(defun iop-start-thread (id arg ra)
  "thread ID (dormant) set to run its function with a0 ARG, returning to RA; ready -> nil"
  (declare (type (unsigned-byte 32) id arg ra))
  (let ((b (* id 40)) (top (+ (aref *ithr-stack* id) (aref *ithr-ssize* id))))
    (dotimes (r 40) (setf (aref *iop-ctx* (+ b r)) 0))
    (setf (aref *iop-ctx* (+ b 4)) arg (aref *iop-ctx* (+ b 28)) (aref *ithr-gp* id)
          (aref *iop-ctx* (+ b 29)) top (aref *iop-ctx* (+ b 30)) top (aref *iop-ctx* (+ b 31)) ra
          (aref *iop-ctx* (+ b 34)) (aref *ithr-entry* id)
          ;; interrupts on at the CPU (IEc, Im2), as after the real kernel's rfe from its saved #x404
          (aref *iop-ctx* (+ b 35)) (logior #x401 (logand (aref *ithr-attr* id) 8))
          (aref *ithr-prio* id) (aref *ithr-iprio* id) (aref *ithr-wakeups* id) 0 (aref *ithr-wtype* id) 0)
    (iop-ready id 0))
  nil)

(defun iop-thread-ended (delete)
  "the current thread's function returned, or it called ExitThread (DELETE 1: ExitDeleteThread): dormant, or gone
   with its stack"
  (declare (type (unsigned-byte 32) delete))
  (let ((c *iop-cur*))
    (unless (= c 0)
      (if (= delete 1)
          (progn (iop-free (aref *ithr-stack* c)) (setf (aref *ithr-status* c) 0))
          (setf (aref *ithr-status* c) +ths-dormant+))
      (setq *iop-cur* 0))
    (iop-schedule))
  nil)

(defun iop-refer-thread (id info)
  "ReferThreadStatus(id, info): iop_thread_info_t -> 0 or an error"
  (declare (type (unsigned-byte 32) id info))
  (let ((t0 (iop-thr-id id)))
    (if (= t0 0)
        +ke-unknown-thid+
        (progn
          (iop-mem-write32 info (aref *ithr-attr* t0)) (iop-mem-write32 (+ info 4) (aref *ithr-option* t0))
          (iop-mem-write32 (+ info 8) (aref *ithr-status* t0)) (iop-mem-write32 (+ info 12) (aref *ithr-entry* t0))
          (iop-mem-write32 (+ info 16) (aref *ithr-stack* t0)) (iop-mem-write32 (+ info 20) (aref *ithr-ssize* t0))
          (iop-mem-write32 (+ info 24) (aref *ithr-gp* t0)) (iop-mem-write32 (+ info 28) (aref *ithr-iprio* t0))
          (iop-mem-write32 (+ info 32) (aref *ithr-prio* t0)) (iop-mem-write32 (+ info 36) (aref *ithr-wtype* t0))
          (iop-mem-write32 (+ info 40) (aref *ithr-wid* t0)) (iop-mem-write32 (+ info 44) (aref *ithr-wakeups* t0))
          (dotimes (k 5) (iop-mem-write32 (+ info 48 (* 4 k)) 0))
          0))))

(defun iop-change-priority (id prio)
  "ChangeThreadPriority(id, prio) -> the result; the caller set to return, a switch made where the rules say"
  (declare (type (unsigned-byte 32) id prio))
  (let ((t0 (iop-thr-id id)) (p prio))
    (declare (type (unsigned-byte 32) t0 p))
    (cond ((= t0 0) (iop-return (wrap 32 +ke-unknown-thid+)))
          ((and (/= id 0) (= (aref *ithr-status* t0) +ths-dormant+)) (iop-return (wrap 32 +ke-dormant+)))
          ((and (/= p 0) (> (- p 1) 125)) (iop-return (wrap 32 +ke-illegal-priority+)))
          (t
           (when (= p 0) (setq p (aref *ithr-prio* *iop-cur*)))
           (iop-return 0)
           (setf (aref *ithr-prio* t0) p)
           (if (= t0 *iop-cur*)
               ;; the caller: it yields to a ready thread of its new priority or higher
               (let ((b (iop-best-ready)))
                 (when (and (/= b 0) (>= p (aref *ithr-prio* b)))
                   (iop-thr-save t0)
                   (iop-ready t0 0)
                   (iop-schedule)))
               (when (= (aref *ithr-status* t0) +ths-ready+)
                 (iop-ready t0 0)
                 (iop-preempt))))))
  nil)

(defun iop-thbase (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)) (c *iop-cur*))
    (declare (type (unsigned-byte 32) a0 a1 c))
    (case fn
      (4 (iop-return (wrap 32 (iop-create-thread a0))))
      (5 (let ((t0 (iop-thr-id a0)))                                   ; DeleteThread
           (cond ((or (= a0 0) (= t0 0)) (iop-return (wrap 32 +ke-unknown-thid+)))
                 ((/= (aref *ithr-status* t0) +ths-dormant+) (iop-return (wrap 32 +ke-not-dormant+)))
                 (t (iop-free (aref *ithr-stack* t0)) (setf (aref *ithr-status* t0) 0) (iop-return 0)))))
      (6 (let ((t0 (iop-thr-id a0)))                                   ; StartThread
           (cond ((= *iop-in-intr* 1) (iop-return (wrap 32 +ke-illegal-context+)))
                 ((= a0 0) (iop-return (wrap 32 +ke-illegal-thid+)))
                 ((= t0 0) (iop-return (wrap 32 +ke-unknown-thid+)))
                 ((/= (aref *ithr-status* t0) +ths-dormant+) (iop-return (wrap 32 +ke-not-dormant+)))
                 (t (iop-start-thread t0 a1 +iop-trap-thread-exit+) (iop-return 0) (iop-preempt)))))
      (8 (iop-thread-ended 0))                                         ; ExitThread
      (9 (iop-thread-ended 1))                                         ; ExitDeleteThread
      (10 (let ((t0 (iop-thr-id a0)))                                  ; TerminateThread
            (cond ((or (= a0 0) (= t0 0) (= t0 c)) (iop-return (wrap 32 +ke-illegal-thid+)))
                  ((= (aref *ithr-status* t0) +ths-dormant+) (iop-return (wrap 32 +ke-dormant+)))
                  (t (setf (aref *ithr-status* t0) +ths-dormant+ (aref *ithr-wtype* t0) 0) (iop-next-wake-update)
                     (iop-return 0)))))
      ((14 15) (iop-change-priority a0 a1))
      ((16 17) (let ((p (if (= a0 0) (aref *ithr-prio* c) a0)))          ; RotateThreadReadyQueue
                 (iop-return 0)
                 (when (and (/= c 0) (= p (aref *ithr-prio* c)))
                   (let ((b (iop-best-ready)))
                     (when (and (/= b 0) (<= (aref *ithr-prio* b) p))
                       (iop-thr-save c) (iop-ready c 0) (iop-schedule))))))
      (20 (iop-return (if (= *iop-in-intr* 1) (wrap 32 +ke-illegal-context+) c)))   ; GetThreadId
      ((22 23) (iop-return (wrap 32 (iop-refer-thread a0 a1))))
      (24 (cond ((= *iop-in-intr* 1) (iop-return (wrap 32 +ke-illegal-context+))) ; SleepThread
                ((> (aref *ithr-wakeups* c) 0)
                 (setf (aref *ithr-wakeups* c) (- (aref *ithr-wakeups* c) 1)) (iop-return 0))
                (t (iop-wait +tsw-sleep+ 0 0))))
      ((25 26) (let ((t0 (iop-thr-id a0)))                              ; WakeupThread, iWakeupThread
                 (cond ((or (= a0 0) (= t0 c)) (iop-return (wrap 32 +ke-illegal-thid+)))
                       ((= t0 0) (iop-return (wrap 32 +ke-unknown-thid+)))
                       ((= (aref *ithr-status* t0) +ths-dormant+) (iop-return (wrap 32 +ke-dormant+)))
                       ((and (= (aref *ithr-status* t0) +ths-wait+) (= (aref *ithr-wtype* t0) +tsw-sleep+))
                        (iop-release t0 0) (iop-return 0) (when (= fn 25) (iop-preempt)))
                       (t (setf (aref *ithr-wakeups* t0) (+ (aref *ithr-wakeups* t0) 1)) (iop-return 0)))))
      ((27 28) (let ((t0 (iop-thr-id a0)))                              ; CancelWakeupThread
                 (if (= t0 0)
                     (iop-return (wrap 32 +ke-unknown-thid+))
                     (let ((n (aref *ithr-wakeups* t0))) (setf (aref *ithr-wakeups* t0) 0) (iop-return n)))))
      (33 (if (= *iop-in-intr* 1)                                        ; DelayThread
              (iop-return (wrap 32 +ke-illegal-context+))
              (progn (setf (aref *ithr-wake* c) (+ *iop-cycles* (usec-to-sysclock a0)))
                     (iop-wait +tsw-delay+ 0 0)
                     (iop-next-wake-update))))
      (34 (iop-mem-write32 a0 (ldb (byte 32 0) *iop-cycles*))             ; GetSystemTime
          (iop-mem-write32 (+ a0 4) (ldb (byte 32 32) *iop-cycles*)) (iop-return 0))
      (43 (iop-return (ldb (byte 32 0) *iop-cycles*)))                      ; GetSystemTimeLow
      ((35 36) (iop-set-alarm fn a0 a1 (iop-gpr 6)))                     ; SetAlarm, iSetAlarm
      ((37 38) (iop-cancel-alarm fn a0 a1))                              ; CancelAlarm, iCancelAlarm
      (39 (let ((c64 (* a0 36864)))                                       ; USec2SysClock(usec, clock)
            (setq c64 (floor c64 1000))
            (iop-mem-write32 a1 (ldb (byte 32 0) c64)) (iop-mem-write32 (+ a1 4) (ldb (byte 32 32) c64))
            (iop-return 0)))
      (40 (let* ((c64 (logior (iop-mem32 a0) (ash (iop-mem32 (+ a0 4)) 32)))  ; SysClock2USec(clock, sec, usec)
                 (us (floor (* c64 1000) 36864)))
            (iop-mem-write32 a1 (floor us 1000000)) (iop-mem-write32 (iop-gpr 6) (mod us 1000000))
            (iop-return 0)))
      (t (iop-not-there "thbase" fn))))
  nil)

;;; ---- thsemap ---------------------------------------------------------------------------------

(defun iop-sem-ok (id) (declare (type (unsigned-byte 32) id)) (and (> id 0) (< id 128) (= (aref *isem-used* id) 1)))

(defun iop-thsemap (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)))
    (declare (type (unsigned-byte 32) a0 a1))
    (if (and (= *iop-in-intr* 1) (not (or (= fn 7) (= fn 12))))
        (iop-return (wrap 32 +ke-illegal-context+))
        (case fn
          (4 (let ((attr (iop-mem32 a0)) (id 0))                         ; CreateSema(param)
               (declare (type (unsigned-byte 32) attr id))
               (loop for i from 1 below 128 do (when (= (aref *isem-used* i) 0) (setq id i) (return)))
               (cond ((/= (logand attr (lognot #x201)) 0) (iop-return (wrap 32 +ke-illegal-attr+)))
                     ((= id 0) (iop-return (wrap 32 +ke-no-memory+)))
                     (t (setf (aref *isem-used* id) 1 (aref *isem-attr* id) attr (aref *isem-option* id) (iop-mem32 (+ a0 4))
                              (aref *isem-count* id) (iop-mem32 (+ a0 8)) (aref *isem-init* id) (iop-mem32 (+ a0 8))
                              (aref *isem-max* id) (iop-mem32 (+ a0 12)))
                        (iop-return id)))))
          (5 (if (not (iop-sem-ok a0))                                   ; DeleteSema
                 (iop-return (wrap 32 +ke-unknown-semid+))
                 (let ((n 0))
                   (declare (type (unsigned-byte 32) n))
                   (loop for i from 1 below +iop-thr-max+ do
                     (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-sema+)
                                (= (aref *ithr-wid* i) a0))
                       (iop-release i (wrap 32 +ke-wait-delete+)) (setq n (+ n 1))))
                   (setf (aref *isem-used* a0) 0)
                   (iop-return 0)
                   (unless (= n 0) (iop-preempt)))))
          ((6 7) (if (not (iop-sem-ok a0))                               ; SignalSema, iSignalSema
                     (iop-return (wrap 32 +ke-unknown-semid+))
                     (let ((w (iop-first-waiter +tsw-sema+ a0 (logand (aref *isem-attr* a0) 1))))
                       (cond ((/= w 0) (iop-release w 0) (iop-return 0) (when (= fn 6) (iop-preempt)))
                             ((>= (sext 32 (aref *isem-count* a0)) (sext 32 (aref *isem-max* a0)))
                              (iop-return (wrap 32 +ke-sema-ovf+)))
                             (t (setf (aref *isem-count* a0) (wrap 32 (+ (aref *isem-count* a0) 1))) (iop-return 0))))))
          (8 (cond ((not (iop-sem-ok a0)) (iop-return (wrap 32 +ke-unknown-semid+)))   ; WaitSema
                   ((> (sext 32 (aref *isem-count* a0)) 0)
                    (setf (aref *isem-count* a0) (- (aref *isem-count* a0) 1)) (iop-return 0))
                   (t (iop-wait +tsw-sema+ a0 0))))
          (9 (cond ((not (iop-sem-ok a0)) (iop-return (wrap 32 +ke-unknown-semid+)))   ; PollSema
                   ((<= (sext 32 (aref *isem-count* a0)) 0) (iop-return (wrap 32 +ke-sema-zero+)))
                   (t (setf (aref *isem-count* a0) (- (aref *isem-count* a0) 1)) (iop-return 0))))
          ((11 12) (if (not (iop-sem-ok a0))                              ; ReferSemaStatus
                       (iop-return (wrap 32 +ke-unknown-semid+))
                       (let ((waiters 0))
                         (declare (type (unsigned-byte 32) waiters))
                         (loop for i from 1 below +iop-thr-max+ do
                           (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-sema+)
                                      (= (aref *ithr-wid* i) a0))
                             (setq waiters (+ waiters 1))))
                         (iop-mem-write32 a1 (aref *isem-attr* a0)) (iop-mem-write32 (+ a1 4) (aref *isem-option* a0))
                         (iop-mem-write32 (+ a1 8) (aref *isem-init* a0)) (iop-mem-write32 (+ a1 12) (aref *isem-max* a0))
                         (iop-mem-write32 (+ a1 16) (aref *isem-count* a0)) (iop-mem-write32 (+ a1 20) waiters)
                         (iop-return 0))))
          (t (iop-not-there "thsemap" fn)))))
  nil)

;;; ---- thevent ---------------------------------------------------------------------------------

(defun iop-evf-ok (id) (declare (type (unsigned-byte 32) id)) (and (> id 0) (< id 128) (= (aref *ievf-used* id) 1)))

(defun iop-evf-met (have bits mode)
  "are BITS satisfied by HAVE in MODE (bit 0: any, else all)"
  (declare (type (unsigned-byte 32) have bits mode))
  (if (logbitp 0 mode) (/= (logand have bits) 0) (= (logand have bits) bits)))

(defun iop-evf-waiters (id)
  (declare (type (unsigned-byte 32) id))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop for i from 1 below +iop-thr-max+ do
      (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-evf+) (= (aref *ithr-wid* i) id))
        (setq n (+ n 1))))
    n))

(defun iop-thevent (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)) (a2 (iop-gpr 6)) (a3 (iop-gpr 7)))
    (declare (type (unsigned-byte 32) a0 a1 a2 a3))
    (if (and (= *iop-in-intr* 1) (not (or (= fn 7) (= fn 9) (= fn 14))))
        (iop-return (wrap 32 +ke-illegal-context+))
        (case fn
          (4 (let ((id 0))                                               ; CreateEventFlag(param)
               (declare (type (unsigned-byte 32) id))
               (loop for i from 1 below 128 do (when (= (aref *ievf-used* i) 0) (setq id i) (return)))
               (if (= id 0)
                   (iop-return (wrap 32 +ke-no-memory+))
                   (progn (setf (aref *ievf-used* id) 1 (aref *ievf-attr* id) (iop-mem32 a0)
                                (aref *ievf-option* id) (iop-mem32 (+ a0 4)) (aref *ievf-bits* id) (iop-mem32 (+ a0 8))
                                (aref *ievf-init* id) (iop-mem32 (+ a0 8)))
                          (iop-return id)))))
          (5 (if (not (iop-evf-ok a0))                                   ; DeleteEventFlag
                 (iop-return (wrap 32 +ke-unknown-evfid+))
                 (let ((n 0))
                   (declare (type (unsigned-byte 32) n))
                   (loop for i from 1 below +iop-thr-max+ do
                     (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-evf+)
                                (= (aref *ithr-wid* i) a0))
                       (iop-release i (wrap 32 +ke-wait-delete+)) (setq n (+ n 1))))
                   (setf (aref *ievf-used* a0) 0)
                   (iop-return 0)
                   (unless (= n 0) (iop-preempt)))))
          ((6 7) (if (not (iop-evf-ok a0))                               ; SetEventFlag, iSetEventFlag
                     (iop-return (wrap 32 +ke-unknown-evfid+))
                     (let ((n 0))
                       (declare (type (unsigned-byte 32) n))
                       (setf (aref *ievf-bits* a0) (logior (aref *ievf-bits* a0) a1))
                       ;; the waiters in arrival order, while bits are left
                       (loop
                         (let ((w (iop-first-evf-waiter a0)))
                           (when (or (= w 0) (= (aref *ievf-bits* a0) 0)) (return))
                           (setf (aref *ithr-wtype* w) #xFF)      ; looked at
                           (when (iop-evf-met (aref *ievf-bits* a0) (aref *ithr-evbits* w) (aref *ithr-evmode* w))
                             (let ((res (aref *iop-ctx* (+ (* w 40) 7))))   ; its resbits, kept in a3
                               (unless (= res 0) (iop-mem-write32 res (aref *ievf-bits* a0))))
                             (when (logbitp 4 (aref *ithr-evmode* w)) (setf (aref *ievf-bits* a0) 0))
                             (iop-release w 0)
                             (setq n (+ n 1)))))
                       ;; those looked at and not satisfied wait on
                       (loop for i from 1 below +iop-thr-max+ do
                         (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) #xFF))
                           (setf (aref *ithr-wtype* i) +tsw-evf+)))
                       (iop-return 0)
                       (when (and (= fn 6) (/= n 0)) (iop-preempt)))))
          ((8 9) (if (not (iop-evf-ok a0))                               ; ClearEventFlag: bits AND a1
                     (iop-return (wrap 32 +ke-unknown-evfid+))
                     (progn (setf (aref *ievf-bits* a0) (logand (aref *ievf-bits* a0) a1)) (iop-return 0))))
          ((10 11) (cond ((/= (logand a2 (lognot #x11)) 0) (iop-return (wrap 32 +ke-illegal-mode+)))  ; Wait, Poll
                         ((= a1 0) (iop-return (wrap 32 +ke-evf-ilpat+)))
                         ((not (iop-evf-ok a0)) (iop-return (wrap 32 +ke-unknown-evfid+)))
                         ((and (= (logand (aref *ievf-attr* a0) 2) 0) (> (iop-evf-waiters a0) 0))
                          (iop-return (wrap 32 +ke-evf-multi+)))
                         ((iop-evf-met (aref *ievf-bits* a0) a1 a2)
                          (unless (= a3 0) (iop-mem-write32 a3 (aref *ievf-bits* a0)))
                          (when (logbitp 4 a2) (setf (aref *ievf-bits* a0) 0))
                          (iop-return 0))
                         ((= fn 11) (iop-return (wrap 32 +ke-evf-cond+)))
                         (t (setf (aref *ithr-evbits* *iop-cur*) a1 (aref *ithr-evmode* *iop-cur*) a2)
                            (iop-wait +tsw-evf+ a0 0))))
          ((13 14) (if (not (iop-evf-ok a0))                              ; ReferEventFlagStatus
                       (iop-return (wrap 32 +ke-unknown-evfid+))
                       (progn (iop-mem-write32 a1 (aref *ievf-attr* a0)) (iop-mem-write32 (+ a1 4) (aref *ievf-option* a0))
                              (iop-mem-write32 (+ a1 8) (aref *ievf-init* a0)) (iop-mem-write32 (+ a1 12) (aref *ievf-bits* a0))
                              (iop-mem-write32 (+ a1 16) (iop-evf-waiters a0))
                              (iop-return 0))))
          (t (iop-not-there "thevent" fn)))))
  nil)

(defun iop-first-evf-waiter (id)
  (declare (type (unsigned-byte 32) id))
  (iop-first-waiter +tsw-evf+ id 0))

;;; ---- thmsgbx ---------------------------------------------------------------------------------

(defun iop-mbx-ok (id) (declare (type (unsigned-byte 32) id)) (and (> id 0) (< id 128) (= (aref *imbx-used* id) 1)))

(defun iop-mbx-waiters (id)
  (declare (type (unsigned-byte 32) id))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop for i from 1 below +iop-thr-max+ do
      (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-mbx+) (= (aref *ithr-wid* i) id))
        (setq n (+ n 1))))
    n))

(defun iop-mbx-put (id msg)
  "message MSG into box ID's ring: after its newest, or with attribute 4 after the messages of its priority or a
   higher one (a lower number) -> 0, or 1 when the ring does not come back to its newest within its count (a
   message sent twice breaks it): the IOP stops, as the kernel's walk would not end"
  (declare (type (unsigned-byte 32) id msg))
  (let ((last (aref *imbx-newest* id)) (n (aref *imbx-count* id)))
    (declare (type (unsigned-byte 32) last n))
    (setf (aref *imbx-count* id) (wrap 32 (+ n 1)))
    (cond ((= last 0) (iop-mem-write32 msg msg) (setf (aref *imbx-newest* id) msg) 0)
          ((= (logand (aref *imbx-attr* id) 4) 0)
           (iop-mem-write32 msg (iop-mem32 last)) (iop-mem-write32 last msg) (setf (aref *imbx-newest* id) msg) 0)
          (t (let ((prev last) (cur (iop-mem32 last)) (p (iop-bus-read 8 (+ msg 4)))
                   (k 0))
               (declare (type (unsigned-byte 32) prev cur p k))
               (loop while (>= p (iop-bus-read 8 (+ cur 4))) do
                 (setq prev cur)
                 (when (= cur last) (setf (aref *imbx-newest* id) msg) (return))
                 (setq cur (iop-mem32 cur) k (+ k 1))
                 (when (> k n)
                   (say 0 "iop: message box " (udec id) "'s ring does not come back to its newest message "
                        (hex last 8) " in its " (udec n) " messages: the IOP stops")
                   (setq *iop-halt* 1)
                   (return-from iop-mbx-put 1)))
               (iop-mem-write32 msg (iop-mem32 prev)) (iop-mem-write32 prev msg)
               0)))))

(defun iop-mbx-take (id)
  "box ID's oldest message (it has one) out of its ring -> its address"
  (declare (type (unsigned-byte 32) id))
  (let* ((last (aref *imbx-newest* id)) (msg (iop-mem32 last)))
    (declare (type (unsigned-byte 32) last msg))
    (setf (aref *imbx-count* id) (- (aref *imbx-count* id) 1))
    (if (= msg (iop-mem32 msg))
        (setf (aref *imbx-newest* id) 0)
        (iop-mem-write32 last (iop-mem32 msg)))
    msg))

(defun iop-mbx-send (fn id msg)
  "SendMbx (FN 6) or iSendMbx (7): MSG to the first waiting receiver, written to its msgvar (its a0), or into the
   ring"
  (declare (type (unsigned-byte 32) fn id msg))
  (if (not (iop-mbx-ok id))
      (iop-return (wrap 32 +ke-unknown-mbxid+))
      (let ((w (iop-first-waiter +tsw-mbx+ id (logand (aref *imbx-attr* id) 1))))
        (declare (type (unsigned-byte 32) w))
        (if (= w 0)
            (when (= (iop-mbx-put id msg) 0) (iop-return 0))
            (let ((var (aref *iop-ctx* (+ (* w 40) 4))))
              (unless (= var 0) (iop-mem-write32 var msg))
              (iop-release w 0)
              (iop-return 0)
              (when (= fn 6) (iop-preempt))))))
  nil)

(defun iop-thmsgbx (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)))
    (declare (type (unsigned-byte 32) a0 a1))
    (case fn
      ((4 5 6 7 8 9 11 12)
       (if (/= (if (or (= fn 7) (= fn 12)) 1 0) *iop-in-intr*)
           (iop-return (wrap 32 +ke-illegal-context+))
           (case fn
             (4 (let ((attr (iop-mem32 a0)) (id 0))                     ; CreateMbx(param {attr, option})
                  (declare (type (unsigned-byte 32) attr id))
                  (loop for i from 1 below 128 do (when (= (aref *imbx-used* i) 0) (setq id i) (return)))
                  (cond ((/= (logand attr (lognot 5)) 0) (iop-return (wrap 32 +ke-illegal-attr+)))
                        ((= id 0) (iop-return (wrap 32 +ke-no-memory+)))
                        (t (setf (aref *imbx-used* id) 1 (aref *imbx-attr* id) attr
                                 (aref *imbx-option* id) (iop-mem32 (+ a0 4))
                                 (aref *imbx-newest* id) 0 (aref *imbx-count* id) 0)
                           (iop-return id)))))
             (5 (if (not (iop-mbx-ok a0))                               ; DeleteMbx
                    (iop-return (wrap 32 +ke-unknown-mbxid+))
                    (let ((n 0))
                      (declare (type (unsigned-byte 32) n))
                      (loop for i from 1 below +iop-thr-max+ do
                        (when (and (= (aref *ithr-status* i) +ths-wait+) (= (aref *ithr-wtype* i) +tsw-mbx+)
                                   (= (aref *ithr-wid* i) a0))
                          (iop-release i (wrap 32 +ke-wait-delete+)) (setq n (+ n 1))))
                      (setf (aref *imbx-used* a0) 0)
                      (iop-return 0)
                      (unless (= n 0) (iop-preempt)))))
             ((6 7) (iop-mbx-send fn a0 a1))
             ((8 9) (cond ((not (iop-mbx-ok a1)) (iop-return (wrap 32 +ke-unknown-mbxid+)))   ; Receive, Poll(msgvar, id)
                          ((> (aref *imbx-count* a1) 0) (iop-mem-write32 a0 (iop-mbx-take a1)) (iop-return 0))
                          ((= fn 9) (iop-return (wrap 32 +ke-mbox-nomsg+)))
                          (t (iop-wait +tsw-mbx+ a1 0))))
             (t (if (not (iop-mbx-ok a0))                               ; ReferMbxStatus, iReferMbxStatus
                    (iop-return (wrap 32 +ke-unknown-mbxid+))
                    (let ((last (aref *imbx-newest* a0)))
                      (iop-mem-write32 a1 (aref *imbx-attr* a0)) (iop-mem-write32 (+ a1 4) (aref *imbx-option* a0))
                      (iop-mem-write32 (+ a1 8) (iop-mbx-waiters a0)) (iop-mem-write32 (+ a1 12) (aref *imbx-count* a0))
                      (iop-mem-write32 (+ a1 16) (if (= last 0) 0 (iop-mem32 last)))
                      (iop-return 0)))))))
      (t (iop-not-there "thmsgbx" fn))))
  nil)
