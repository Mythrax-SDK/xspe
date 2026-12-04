;;;; kern.lisp - the EE kernel as HLE: threads, semaphores, interrupt handlers, alarms, the syscalls.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS2's EE kernel (in its boot ROM) is replaced by this description:
;;;; a game's `syscall` (number in v1, negative for the forms callable from
;;;; an interrupt handler; arguments a0-a3, t0-t3; result in v0) stops the
;;;; R5900's run loop, and KERN-SYSCALL does what the kernel would. The
;;;; numbers are ps2sdk's (ee/kernel/include/syscallnr.h [PS2SDK]); what
;;;; each does follows Play!'s HLE kernel (Source/ee/PS2OS.cpp [PLAY]) and
;;;; the ps2sdk documentation.
;;;;
;;;; Threads (up to 255, id 1 the main one, made at boot): a priority (0
;;;; highest, 127 lowest) and a place in the ready queue (a serial number
;;;; taken when it becomes ready: the lowest priority number, then the
;;;; lowest serial, runs). The scheduler is the kernel's: no time slices; a
;;;; thread runs until it waits (semaphore, sleep), exits, or a thread of
;;;; higher priority becomes ready (at once after a syscall, at the end of
;;;; an interrupt otherwise); RotateThreadReadyQueue moves a thread behind
;;;; those of its priority. A thread's registers (GPRs with their upper
;;;; halves, HI LO HI1 LO1 SA, pc npc nnpc, the FPU's) are kept in its slot
;;;; while it does not run; slot 0 holds the context an interrupt stopped.
;;;; When no thread is ready the machine is idle: time goes to the next
;;;; event (run.lisp).
;;;;
;;;; Interrupts: the INTC's (I_STAT & I_MASK) and the DMAC's (D_STAT CIS &
;;;; CIM) are taken when the running thread has Status.IE and EIE set (or
;;;; none runs) and no handler runs: the DMAC's first, from channel 14 down,
;;;; then the INTC's lines in Play!'s order (GS, VBLANK start, VBLANK end,
;;;; VIF0, VIF1, VU1, IPU, timers 0-3, then the others). The line's
;;;; I_STAT (or the channel's CIS) bit is cleared and the handlers added
;;;; for it (AddIntcHandler / AddDmacHandler, in their queue order) are
;;;; called in turn, handler(cause, arg) with their gp, on the kernel's
;;;; interrupt stack, until one returns a negative value. A handler
;;;; returns to a stub in low RAM, `addiu v1, zero, -#x1000; syscall`,
;;;; which brings it back here; a thread's function returns to `addiu v1,
;;;; zero, #x23; syscall` (ExitThread). Alarms (SetAlarm, in H-blanks) call
;;;; handler(id, time, arg) the same way.

(in-package :sys.ps2)

(defconstant +stub-irq-ret+ #x00001000)
(defconstant +stub-thread-exit+ #x00001010)
(defconstant +kstack-top+ #x000F0000)     ; the interrupt handlers' stack, in RAM below the games' 1 MiB
(defconstant +stackres+ #x2A0)            ; what a thread's stack keeps above its first frame (Play!)
(defconstant +max-thr+ 256)
(defconstant +max-sema+ 256)
(defconstant +max-handlers+ 128)
(defconstant +max-alarms+ 64)

;;; thread status (ReferThreadStatus): 1 RUN (or ready), 4 WAIT, 8 SUSPEND, 12 WAITSUSPEND, 16 DORMANT
(declaim (type (simple-array (unsigned-byte 8) (256)) *thr-status* *thr-prio* *thr-init-prio* *thr-wait*)
         (type (simple-array (unsigned-byte 32) (256)) *thr-entry* *thr-stack* *thr-stack-size* *thr-gp*
               *thr-wait-id* *thr-seq* *thr-wait-seq* *thr-heap* *thr-attr* *thr-option* *thr-last-sc*)
         (type (simple-array (signed-byte 32) (256)) *thr-wakeups*)
         (type (simple-array (unsigned-byte 64) (16384)) *ctx-gpr*)
         (type (simple-array (unsigned-byte 64) (2816)) *ctx-misc*)
         (type (simple-array (unsigned-byte 32) (8192)) *ctx-fpr*)
         (type (unsigned-byte 32) *cur* *seq* *in-irq* *irq-kind* *irq-cause* *irq-pos* *kern-todo* *kern-unknown*
               *kern-log* *kern-exit* *kern-syscalls*))
(defparameter *thr-status* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-prio* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-init-prio* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-wait* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)) ; 0 none, 1 sleep, 2 sema
(defparameter *thr-entry* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-stack* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-stack-size* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-gp* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-wait-id* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-last-sc* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)) ; its last syscall
(defparameter *thr-seq* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-wait-seq* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-heap* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-attr* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-option* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-wakeups* (make-array 256 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *ctx-gpr* (make-array 16384 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *ctx-misc* (make-array 2816 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *ctx-fpr* (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *cur* 0)                    ; the running thread, 0: none (idle)
(defparameter *seq* 1)                    ; the next ready-queue serial
(defparameter *in-irq* 0)                 ; 1 while handlers run
(defparameter *irq-kind* 0)               ; 1 INTC, 2 DMAC, 3 an alarm
(defparameter *irq-cause* 0)
(defparameter *irq-pos* 0)                ; the queue position of the handler running
(defparameter *kern-todo* 0)              ; syscalls without a body called
(defparameter *kern-unknown* 0)           ; unknown syscalls called
(defparameter *kern-log* 1)               ; 2: every syscall
(defparameter *kern-exit* 0)              ; 1 once the program exited
(defparameter *kern-syscalls* 0)

(defmacro gpr32 (r) `(ldb (byte 32 0) (aref (mips-gpr *ee*) ,r)))
(defmacro set-v0 (v) `(setf (aref (mips-gpr *ee*) 2) (wrap 64 (sext 32 (wrap 32 ,v)))))

;;; ---- contexts --------------------------------------------------------------------------------

(defun ctx-save (slot)
  "the EE's registers to SLOT"
  (declare (type (unsigned-byte 32) slot))
  (let ((g (* slot 64)) (m (* slot 11)) (f (* slot 32)) (cpu *ee*))
    (dotimes (r 32)
      (setf (aref *ctx-gpr* (+ g r)) (aref (mips-gpr cpu) r)
            (aref *ctx-gpr* (+ g 32 r)) (aref (mips-gprhi cpu) r)
            (aref *ctx-fpr* (+ f r)) (aref (mips-fpr cpu) r)))
    (setf (aref *ctx-misc* m) (mips-hi cpu) (aref *ctx-misc* (+ m 1)) (mips-lo cpu)
          (aref *ctx-misc* (+ m 2)) (mips-hi1 cpu) (aref *ctx-misc* (+ m 3)) (mips-lo1 cpu)
          (aref *ctx-misc* (+ m 4)) (mips-sa cpu) (aref *ctx-misc* (+ m 5)) (mips-pc cpu)
          (aref *ctx-misc* (+ m 6)) (mips-npc cpu) (aref *ctx-misc* (+ m 7)) (mips-nnpc cpu)
          (aref *ctx-misc* (+ m 8)) (mips-bd cpu) (aref *ctx-misc* (+ m 9)) (mips-fcr31 cpu)
          (aref *ctx-misc* (+ m 10)) (mips-facc cpu)))
  nil)

(defun ctx-load (slot)
  "SLOT's registers to the EE"
  (declare (type (unsigned-byte 32) slot))
  (let ((g (* slot 64)) (m (* slot 11)) (f (* slot 32)) (cpu *ee*))
    (dotimes (r 32)
      (setf (aref (mips-gpr cpu) r) (aref *ctx-gpr* (+ g r))
            (aref (mips-gprhi cpu) r) (aref *ctx-gpr* (+ g 32 r))
            (aref (mips-fpr cpu) r) (aref *ctx-fpr* (+ f r))))
    (setf (mips-hi cpu) (aref *ctx-misc* m) (mips-lo cpu) (aref *ctx-misc* (+ m 1))
          (mips-hi1 cpu) (aref *ctx-misc* (+ m 2)) (mips-lo1 cpu) (aref *ctx-misc* (+ m 3))
          (mips-sa cpu) (ldb (byte 32 0) (aref *ctx-misc* (+ m 4)))
          (mips-pc cpu) (ldb (byte 32 0) (aref *ctx-misc* (+ m 5)))
          (mips-npc cpu) (ldb (byte 32 0) (aref *ctx-misc* (+ m 6)))
          (mips-nnpc cpu) (ldb (byte 32 0) (aref *ctx-misc* (+ m 7)))
          (mips-bd cpu) (ldb (byte 8 0) (aref *ctx-misc* (+ m 8)))
          (mips-fcr31 cpu) (ldb (byte 32 0) (aref *ctx-misc* (+ m 9)))
          (mips-facc cpu) (ldb (byte 32 0) (aref *ctx-misc* (+ m 10)))
          (mips-exc cpu) 0 (mips-jmp cpu) 0))
  nil)

(defun ctx-set-gpr (slot r v)
  (declare (type (unsigned-byte 32) slot r) (type (unsigned-byte 64) v))
  (setf (aref *ctx-gpr* (+ (* slot 64) r)) v)
  nil)

(defun ctx-fresh (id entry arg)
  "thread ID's context at its start: pc ENTRY, a0 ARG, sp its stack's top, gp, ra the exit stub"
  (declare (type (unsigned-byte 32) id entry arg))
  (let ((g (* id 64)) (m (* id 11)))
    (dotimes (r 64) (setf (aref *ctx-gpr* (+ g r)) 0))
    (dotimes (k 11) (setf (aref *ctx-misc* (+ m k)) 0))
    (setf (aref *ctx-gpr* (+ g 4)) arg
          (aref *ctx-gpr* (+ g 28)) (aref *thr-gp* id)
          (aref *ctx-gpr* (+ g 29)) (wrap 32 (- (+ (aref *thr-stack* id) (aref *thr-stack-size* id)) +stackres+))
          (aref *ctx-gpr* (+ g 31)) +stub-thread-exit+
          (aref *ctx-misc* (+ m 5)) entry (aref *ctx-misc* (+ m 6)) (wrap 32 (+ entry 4))
          (aref *ctx-misc* (+ m 7)) (wrap 32 (+ entry 8))))
  nil)

;;; ---- scheduling ------------------------------------------------------------------------------

(defun thr-ready (id)
  "thread ID becomes ready, at the end of its priority's queue"
  (declare (type (unsigned-byte 32) id))
  (setf (aref *thr-status* id) 1 (aref *thr-wait* id) 0 (aref *thr-seq* id) *seq*)
  (setq *seq* (wrap 32 (+ *seq* 1)))
  nil)

(defun thr-before-p (a b)
  "does thread A go before thread B: a higher priority, or the same and earlier in the queue"
  (declare (type (unsigned-byte 32) a b))
  (or (< (aref *thr-prio* a) (aref *thr-prio* b))
      (and (= (aref *thr-prio* a) (aref *thr-prio* b)) (< (aref *thr-seq* a) (aref *thr-seq* b)))))

(defun thr-pick ()
  "the ready thread that runs next, 0 for none"
  (let ((best 0))
    (declare (type (unsigned-byte 32) best))
    (loop for id from 1 below +max-thr+ do
      (when (and (= (aref *thr-status* id) 1) (or (= best 0) (thr-before-p id best)))
        (setq best id)))
    best))

(defun kern-reschedule ()
  "after a syscall: run the thread that should run now (the current one unless it waits or one
   goes before it); not while handlers run"
  (when (= *in-irq* 0)
    (let ((best (thr-pick)) (cur *cur*))
      (cond ((= best cur))
            ((= best 0)
             (unless (= cur 0) (ctx-save cur))
             (setq *cur* 0))
            ((or (= cur 0) (/= (aref *thr-status* cur) 1) (thr-before-p best cur))
             (unless (= cur 0) (ctx-save cur))
             (ctx-load best)
             (setq *cur* best)))))
  nil)

(defun thr-block (kind id)
  "the current thread waits (KIND 1 sleep, 2 semaphore ID)"
  (declare (type (unsigned-byte 8) kind) (type (unsigned-byte 32) id))
  (let ((c *cur*))
    (setf (aref *thr-status* c) 4 (aref *thr-wait* c) kind (aref *thr-wait-id* c) id
          (aref *thr-wait-seq* c) *seq*)
    (setq *seq* (wrap 32 (+ *seq* 1))))
  nil)

(defun thr-wake (id v0)
  "thread ID stops waiting: its syscall returns V0"
  (declare (type (unsigned-byte 32) id v0))
  (ctx-set-gpr id 2 (wrap 64 (sext 32 v0)))
  (if (= (aref *thr-status* id) 12)
      (setf (aref *thr-status* id) 8 (aref *thr-wait* id) 0)
      (thr-ready id))
  nil)

(defun thr-alloc ()
  "a free thread id, 0 when none"
  (loop for id from 1 below +max-thr+ do
    (when (= (aref *thr-status* id) 0) (return-from thr-alloc id)))
  0)

;;; ---- semaphores ------------------------------------------------------------------------------

(declaim (type (simple-array (signed-byte 32) (256)) *sema-count* *sema-max* *sema-init*)
         (type (simple-array (unsigned-byte 32) (256)) *sema-attr* *sema-option*)
         (type (simple-array (unsigned-byte 8) (256)) *sema-used*))
(defparameter *sema-count* (make-array 256 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *sema-max* (make-array 256 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *sema-init* (make-array 256 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *sema-attr* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sema-option* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sema-used* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))

(defun sema-ok (id) (declare (type (unsigned-byte 32) id)) (and (> id 0) (< id +max-sema+) (= (aref *sema-used* id) 1)))

(defun sema-waiter (id)
  "the first thread waiting on semaphore ID, 0 for none"
  (declare (type (unsigned-byte 32) id))
  (let ((best 0))
    (declare (type (unsigned-byte 32) best))
    (loop for t1 from 1 below +max-thr+ do
      (when (and (or (= (aref *thr-status* t1) 4) (= (aref *thr-status* t1) 12)) (= (aref *thr-wait* t1) 2)
                 (= (aref *thr-wait-id* t1) id)
                 (or (= best 0) (< (aref *thr-wait-seq* t1) (aref *thr-wait-seq* best))))
        (setq best t1)))
    best))

(defun sema-waiters (id)
  (declare (type (unsigned-byte 32) id))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop for t1 from 1 below +max-thr+ do
      (when (and (or (= (aref *thr-status* t1) 4) (= (aref *thr-status* t1) 12)) (= (aref *thr-wait* t1) 2)
                 (= (aref *thr-wait-id* t1) id))
        (setq n (+ n 1))))
    n))

;;; ---- interrupt handlers ----------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 8) (128)) *h-kind* *h-on*)
         (type (simple-array (unsigned-byte 32) (128)) *h-cause* *h-addr* *h-arg* *h-gp*)
         (type (simple-array (signed-byte 32) (128)) *h-pos*)
         (type (signed-byte 32) *h-lo* *h-hi*))
(defparameter *h-kind* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0)) ; 0 free, 1 INTC, 2 DMAC
(defparameter *h-on* (make-array 128 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *h-cause* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *h-addr* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *h-arg* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *h-gp* (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *h-pos* (make-array 128 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *h-lo* 0)
(defparameter *h-hi* 0)

(defun handler-add (kind cause addr next arg)
  "add a handler: NEXT 0 at the queue's front, -1 at its back, else before handler NEXT -> its id"
  (declare (type (unsigned-byte 8) kind) (type (unsigned-byte 32) cause addr next arg))
  (let ((id 0))
    (declare (type (unsigned-byte 32) id))
    (loop for h from 1 below +max-handlers+ do
      (when (= (aref *h-kind* h) 0) (setq id h) (return)))
    (when (= id 0) (return-from handler-add #xFFFFFFFF))
    (setf (aref *h-kind* id) kind (aref *h-on* id) 1 (aref *h-cause* id) cause (aref *h-addr* id) addr
          (aref *h-arg* id) arg (aref *h-gp* id) (gpr32 28))
    (cond ((= next 0) (setq *h-lo* (- *h-lo* 1)) (setf (aref *h-pos* id) *h-lo*))
          ((or (= next #xFFFFFFFF) (>= next +max-handlers+) (= (aref *h-kind* next) 0))
           (setq *h-hi* (+ *h-hi* 1)) (setf (aref *h-pos* id) *h-hi*))
          (t (let ((p (aref *h-pos* next)))
               (loop for h from 1 below +max-handlers+ do
                 (when (and (/= (aref *h-kind* h) 0) (/= h id) (>= (aref *h-pos* h) p))
                   (setf (aref *h-pos* h) (+ (aref *h-pos* h) 1))))
               (setq *h-hi* (+ *h-hi* 1))
               (setf (aref *h-pos* id) p))))
    id))

;;; ---- alarms ----------------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 64) (64)) *alarm-due*)
         (type (simple-array (unsigned-byte 32) (64)) *alarm-addr* *alarm-arg* *alarm-gp* *alarm-time*)
         (type (simple-array (unsigned-byte 8) (64)) *alarm-used*))
(defparameter *alarm-due* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)) ; EE cycle
(defparameter *alarm-addr* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *alarm-arg* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *alarm-gp* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *alarm-time* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *alarm-used* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))

(defun alarm-next-due ()
  (let ((best #xFFFFFFFFFFFFFFFF))
    (declare (type (unsigned-byte 64) best))
    (dotimes (i 64)
      (when (= (aref *alarm-used* i) 1) (setq best (min best (aref *alarm-due* i)))))
    best))

;;; ---- the interrupt dispatch ------------------------------------------------------------------

(defun irq-call (addr a0 a1 a2 gp)
  "call a handler at ADDR on the interrupt stack, returning to the stub"
  (declare (type (unsigned-byte 32) addr a0 a1 a2 gp))
  (let ((g (mips-gpr *ee*)))
    (setf (aref g 4) a0 (aref g 5) a1 (aref g 6) a2 (aref g 28) (wrap 64 (sext 32 gp))
          (aref g 29) (- +kstack-top+ #x100) (aref g 31) +stub-irq-ret+)
    (isa.mips:mips-reset *ee* addr))
  nil)

(defun irq-next ()
  "the next handler of the current cause after position *IRQ-POS* -> T, or NIL when none is left"
  (let ((best 0))
    (declare (type (unsigned-byte 32) best))
    (loop for h from 1 below +max-handlers+ do
      (when (and (= (aref *h-kind* h) *irq-kind*) (= (aref *h-on* h) 1) (= (aref *h-cause* h) *irq-cause*)
                 (> (aref *h-pos* h) (sext 32 *irq-pos*))
                 (or (= best 0) (< (aref *h-pos* h) (aref *h-pos* best))))
        (setq best h)))
    (if (= best 0)
        nil
        (progn
          (setq *irq-pos* (wrap 32 (aref *h-pos* best)))
          (irq-call (aref *h-addr* best) *irq-cause* (aref *h-arg* best) 0 (aref *h-gp* best))
          t))))

(defun irq-end ()
  "the handlers are done: the interrupted context again, then the scheduler"
  (setq *in-irq* 0)
  (if (= *cur* 0)
      (setf (mips-exc *ee*) 0)
      (ctx-load 0))
  (kern-reschedule)
  nil)

(defun irq-begin (kind cause)
  (declare (type (unsigned-byte 32) kind cause))
  (unless (= *cur* 0) (ctx-save 0))
  (setq *in-irq* 1 *irq-kind* kind *irq-cause* cause *irq-pos* #x80000000)
  (unless (irq-next)
    (irq-end))
  nil)

(defun irq-return ()
  "a handler returned (the stub's syscall): the next one, unless it returned a negative value"
  (if (and (/= *irq-kind* 3) (>= (sext 32 (gpr32 2)) 0) (irq-next))
      nil
      (irq-end))
  nil)

(defun interrupts-enabled-p ()
  (or (= *cur* 0)
      (let ((s (aref (mips-cop0 *ee*) 12)))
        (and (logbitp 0 s) (logbitp 16 s)))))

(declaim (type (simple-array (unsigned-byte 8) (15)) *intc-order*))
(defparameter *intc-order*
  (make-array 15 :element-type '(unsigned-byte 8) :initial-contents '(0 2 3 4 5 7 8 9 10 11 12 1 6 13 14)))

(defun intc-pick (pending)
  "the INTC line taken first among PENDING (bits): GS, VBLANK start/end, VIF0, VIF1, VU1, IPU,
   timers 0-3, then SBUS, VU0, SFIFO, VU0 watchdog"
  (declare (type (unsigned-byte 32) pending))
  (dotimes (i 15)
    (let ((l (aref *intc-order* i)))
      (when (logbitp l pending) (return-from intc-pick l))))
  0)

(defun kern-interrupts ()
  "take a pending interrupt if it may be taken now -> T when handlers started"
  (when (or (= *in-irq* 1) (not (interrupts-enabled-p)))
    (return-from kern-interrupts nil))
  ;; the GS's events are level: CSR and IMR assert line 0
  (when (gs-interrupt-p *gsm*) (intc-raise 0))
  (when (dmac-interrupt-p)
    (let ((pending (logand (d-stat) (ash (d-stat) -16) #x63FF)))
      (loop for ch from 14 downto 0 do
        (when (logbitp ch pending)
          (setf (d-stat) (logand (d-stat) (lognot (ash 1 ch))))
          (irq-begin 2 ch)
          (return-from kern-interrupts t)))))
  (let ((pending (logand *intc-stat* *intc-mask*)))
    (unless (or (= pending 0) (< *ee-cycles* *intc-due*))
      (let ((l (intc-pick pending)))
        (setq *intc-stat* (logand *intc-stat* (lognot (ash 1 l))))
        (irq-begin 1 l)
        (return-from kern-interrupts t))))
  ;; alarms
  (dotimes (i 64)
    (when (and (= (aref *alarm-used* i) 1) (<= (aref *alarm-due* i) *ee-cycles*))
      (setf (aref *alarm-used* i) 0)
      (unless (= *cur* 0) (ctx-save 0))
      (setq *in-irq* 1 *irq-kind* 3 *irq-cause* (+ i 1))
      (irq-call (aref *alarm-addr* i) (+ i 1) (logand (aref *alarm-time* i) #xFFFF) (aref *alarm-arg* i)
                (aref *alarm-gp* i))
      (return-from kern-interrupts t)))
  nil)

(defun thr-count ()
  "threads that exist"
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop for id from 1 below +max-thr+ do (unless (= (aref *thr-status* id) 0) (setq n (+ n 1))))
    n))

(defun kern-say-threads ()
  "the threads, for the summary (--log 1): id, status, priority, wait, pc, ra, the last syscall it made"
  (say 0 "kern: running " (udec *cur*) " pc " (hex (mips-pc *ee*) 8) " ra "
       (hex (ldb (byte 32 0) (aref (mips-gpr *ee*) 31)) 8) " in-irq " (udec *in-irq*)
       " interrupted pc " (hex (ldb (byte 32 0) (aref *ctx-misc* 5)) 8) " ra " (hex (ldb (byte 32 0) (aref *ctx-gpr* 31)) 8))
  (loop for id from 1 below +max-thr+ do
    (unless (= (aref *thr-status* id) 0)
      (say 0 "kern: thread " (udec id) " status " (udec (aref *thr-status* id)) " prio " (udec (aref *thr-prio* id))
           " wait " (udec (aref *thr-wait* id)) " id " (udec (aref *thr-wait-id* id))
           " pc " (hex (ldb (byte 32 0) (aref *ctx-misc* (+ (* id 11) 5))) 8)
           " ra " (hex (ldb (byte 32 0) (aref *ctx-gpr* (+ (* id 64) 31))) 8)
           " last syscall " (dec (sext 32 (aref *thr-last-sc* id))))))
  nil)
