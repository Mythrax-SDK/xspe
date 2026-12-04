;;;; sys.lisp - the EE kernel's syscalls (HLE): numbers, arguments, results.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; KERN-SYSCALL is called when the R5900 stops on `syscall` (kern.lisp's
;;;; header has the conventions). Numbers as ps2sdk's syscallnr.h
;;;; [PS2SDK]; behaviour as Play!'s PS2OS.cpp [PLAY] (sc_*), cited per
;;;; group. Structures (ps2sdk kernel.h): ee_thread_t {status, func,
;;;; stack, stack_size, gp_reg, initial_priority, current_priority, attr,
;;;; option}, ee_thread_status_t (the same, then waitType, waitId,
;;;; wakeupCount), ee_sema_t {count, max_count, init_count, wait_threads,
;;;; attr, option}, SifDmaTransfer_t {src, dest, size, attr}.

(in-package :sys.ps2)

(defmacro arg (n) `(gpr32 ,(+ 4 n)))
(defmacro peek32 (va) `(ram-read32 (ee-addr ,va)))
(defmacro poke32 (va v) `(ram-write32 (ee-addr ,va) (wrap 32 ,v)))

(declaim (type (unsigned-byte 32) *vsync-flag* *vsync-csr* *boot-path* *boot-path-len*))
(defparameter *vsync-flag* 0)          ; SetVSyncFlag's pointers: 1 and CSR at each vertical blank
(defparameter *vsync-csr* 0)
(defparameter *boot-path* 0)           ; the executable's path (staging), argv[0]
(defparameter *boot-path-len* 0)

;; SetSyscall's handlers: a syscall a game installed runs its function in place of the kernel's,
;; as a call, returning to a stub that comes back here. The table is in RAM at #x10000, one word
;; per number, where Play!'s is: libkernel finds the kernel's table by searching kernel memory
;; for the functions it installed (FindAddress), and patches it
(defconstant +stub-custom-ret+ #x00001020)
(defconstant +custom-table+ #x00010000)
(declaim (type (simple-array (unsigned-byte 64) (16)) *custom-ra*)
         (type (simple-array (unsigned-byte 32) (16)) *custom-pc*)
         (type (unsigned-byte 32) *custom-depth*))
(defparameter *custom-ra* (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *custom-pc* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *custom-depth* 0)

;; DECI2, the development kit's channel to a host debugger: Deci2Call's functions (ps2sdk deci2.h, deci2.c
;; [PS2SDK]) 1 open, 2 close, 3 reqsend, 4 poll, -5 exrecv, -6 exsend, -7 exreqsend, -8 exlock, -9 exunlock,
;; 16 kputs. A console has no host at the other end: a socket opens, and sending is refused with
;; DECI2_ERR_NOROUTE (-10), which libkernel's DECI2 output takes as a failed write (it waited for the send's
;; completion before); kputs's string goes to the run's log (--log 1), as KPUTCHAR's.
(defconstant +deci2-noroute+ -10)
(declaim (type (unsigned-byte 32) *deci2-sockets* *deci2-said*))
(defparameter *deci2-sockets* 0)        ; sockets opened: the next one's number
(defparameter *deci2-said* 0)           ; 1: a refused send was said (--log 1)

(defun deci2-call (fn args)
  "Deci2Call(FN, ARGS), ARGS the EE address of its arguments -> its result"
  (declare (type (unsigned-byte 32) fn args))
  (case fn
    (1 (setq *deci2-sockets* (+ *deci2-sockets* 1)) *deci2-sockets*)
    ((2 4 #xFFFFFFF8 #xFFFFFFF7) 0)
    ((3 #xFFFFFFFB #xFFFFFFFA #xFFFFFFF9)
     (when (and (= *deci2-said* 0) (>= *kern-log* 1))
       (setq *deci2-said* 1)
       (say 0 "kern: a DECI2 send: no host to take it, refused with -10 (said once)"))
     +deci2-noroute+)
    (16 (let ((s (ee-addr (peek32 args))))
          (unless (= s 0) (say 1 "tty: " (text s (cstr-len s 1024)))))
        0)
    (t (setq *kern-unknown* (+ *kern-unknown* 1))
       (say 0 "kern: Deci2Call function " (dec (sext 32 fn)) " has no HLE: it answers -1")
       -1)))

(defun say-syscall (n)
  (declare (type (signed-byte 32) n))
  (when (>= *kern-log* 2)
    (say 0 "sc " (dec n) " a0 " (hex (arg 0) 8) " a1 " (hex (arg 1) 8) " a2 " (hex (arg 2) 8)
         " pc " (hex (mips-pc *ee*) 8) " thread " (udec *cur*))))

(defun kern-todo (n)
  (declare (type (signed-byte 32) n))
  (setq *kern-todo* (+ *kern-todo* 1))
  (when (>= *kern-log* 1)
    (say 0 "kern: TODO syscall " (dec n) " at " (hex (mips-pc *ee*) 8)))
  nil)

;;; ---- threads (sc_CreateThread ... sc_EndOfHeap) ---------------------------------------------

(defun sc-create-thread (p)
  "CreateThread(ee_thread_t *) -> the id, a dormant thread"
  (declare (type (unsigned-byte 32) p))
  (let ((id (thr-alloc)))
    (if (= id 0)
        -1
        (progn
          (setf (aref *thr-status* id) 16 (aref *thr-entry* id) (peek32 (+ p 4))
                (aref *thr-stack* id) (peek32 (+ p 8)) (aref *thr-stack-size* id) (peek32 (+ p 12))
                (aref *thr-gp* id) (peek32 (+ p 16))
                (aref *thr-init-prio* id) (logand (peek32 (+ p 20)) 127)
                (aref *thr-prio* id) (logand (peek32 (+ p 20)) 127)
                (aref *thr-attr* id) (peek32 (+ p 28)) (aref *thr-option* id) (peek32 (+ p 32))
                (aref *thr-heap* id) (if (= *cur* 0) 0 (aref *thr-heap* *cur*))
                (aref *thr-wakeups* id) 0 (aref *thr-wait* id) 0)
          id))))

(defun thr-valid (id) (declare (type (unsigned-byte 32) id)) (and (> id 0) (< id +max-thr+) (/= (aref *thr-status* id) 0)))

(defun sc-refer-thread (id p)
  (declare (type (unsigned-byte 32) id p))
  (let ((t1 (if (= id 0) *cur* id)))
    (if (not (thr-valid t1))
        -1
        (progn
          (unless (= p 0)
            (poke32 p (aref *thr-status* t1)) (poke32 (+ p 4) (aref *thr-entry* t1))
            (poke32 (+ p 8) (aref *thr-stack* t1)) (poke32 (+ p 12) (aref *thr-stack-size* t1))
            (poke32 (+ p 16) (aref *thr-gp* t1)) (poke32 (+ p 20) (aref *thr-init-prio* t1))
            (poke32 (+ p 24) (aref *thr-prio* t1)) (poke32 (+ p 28) (aref *thr-attr* t1))
            (poke32 (+ p 32) (aref *thr-option* t1))
            (poke32 (+ p 36) (case (aref *thr-wait* t1) (1 1) (2 2) (t 0)))
            (poke32 (+ p 40) (aref *thr-wait-id* t1)) (poke32 (+ p 44) (aref *thr-wakeups* t1)))
          (aref *thr-status* t1)))))

(defun sc-setup-thread (gp stack size args)
  "SetupThread (RFU060): the main thread's stack (-1: the top of RAM less 4 KiB, Play!), argv at
   ARGS -> its stack pointer"
  (declare (type (unsigned-byte 32) gp stack size args) (ignore gp))
  (let* ((top (if (= stack #xFFFFFFFF) (- +ram-size+ 4096) (+ stack size))) (c (max 1 *cur*)))
    (setf (aref *thr-stack* c) (- top size) (aref *thr-stack-size* c) size)
    (unless (= args 0)
      ;; argc 1, argv[0] the boot path, argv[1] 0
      (let ((s (+ args 12)))
        (poke32 args 1) (poke32 (+ args 4) s) (poke32 (+ args 8) 0)
        (dotimes (i *boot-path-len*) (ram-write8 (ee-addr (+ s i)) (mem-read 8 (+ *boot-path* i))))
        (ram-write8 (ee-addr (+ s *boot-path-len*)) 0)))
    (- top +stackres+)))

;;; ---- semaphores (sc_CreateSema ... sc_ReferSemaStatus) -------------------------------------

(defun sc-signal-sema (id)
  (declare (type (unsigned-byte 32) id))
  (if (not (sema-ok id))
      -1
      (let ((w (sema-waiter id)))
        (if (/= w 0)
            (thr-wake w id)
            (setf (aref *sema-count* id) (+ (aref *sema-count* id) 1)))
        id)))

;;; ---- the dispatcher -------------------------------------------------------------------------

(defun kern-syscall ()
  "the EE stopped on `syscall`: do it, then continue after it (or switch threads)"
  (let* ((n (sext 32 (gpr32 3))) (pc (mips-pc *ee*)) (an (abs n)) (r 0) (set 1))
    (declare (type (signed-byte 64) r) (type (unsigned-byte 1) set))
    (setf (mips-exc *ee*) 0)
    (setq *kern-syscalls* (wrap 32 (+ *kern-syscalls* 1)))
    (when (and (/= *cur* 0) (= *in-irq* 0) (/= n -4096) (/= n -4097)) (setf (aref *thr-last-sc* *cur*) (wrap 32 n)))
    (say-syscall n)
    (when (= n -4096)                   ; the interrupt stub: a handler returned
      (irq-return)
      (return-from kern-syscall nil))
    (when (= n -4097)                   ; a custom syscall's function returned: ra and pc again
      (when (> *custom-depth* 0)
        (setq *custom-depth* (- *custom-depth* 1))
        (setf (aref (mips-gpr *ee*) 31) (aref *custom-ra* *custom-depth*))
        (isa.mips:mips-reset *ee* (aref *custom-pc* *custom-depth*)))
      (return-from kern-syscall nil))
    (when (and (< an 256) (/= (ram-read32 (+ +custom-table+ (* 4 an))) 0) (< *custom-depth* 16))
      (setf (aref *custom-ra* *custom-depth*) (aref (mips-gpr *ee*) 31)
            (aref *custom-pc* *custom-depth*) (wrap 32 (+ pc 4)))
      (setq *custom-depth* (+ *custom-depth* 1))
      (setf (aref (mips-gpr *ee*) 31) +stub-custom-ret+)
      (isa.mips:mips-reset *ee* (ram-read32 (+ +custom-table+ (* 4 an))))
      (return-from kern-syscall nil))
    (isa.mips:mips-reset *ee* (wrap 32 (+ pc 4)))
    (case an
      (1 nil)                                              ; ResetEE
      (2 (let ((smode2 (logior (if (= (arg 0) 0) 0 1) (if (= (arg 2) 0) 0 2))))   ; SetGsCrt(interlace, mode, field)
           (gs-priv-write *gsm* #x20 smode2 64)))
      (4 (setq *kern-exit* 1) (setq set 0))                ; Exit
      ((5 8 9) nil)
      ((6 7) (kern-todo n))                                ; LoadExecPS2, ExecPS2
      ((#x0D #x0E #x0F) (setq r 0))                        ; Set*Handler: the kernel's vectors
      (#x10 (setq r (handler-add 1 (arg 0) (arg 1) (arg 2) (arg 3))))          ; AddIntcHandler
      (#x12 (setq r (handler-add 2 (arg 0) (arg 1) (arg 2) (arg 3))))          ; AddDmacHandler
      ((#x11 #x13) (let ((h (arg 1)))                                            ; Remove*Handler(cause, id)
                     (when (and (> h 0) (< h +max-handlers+)) (setf (aref *h-kind* h) 0))
                     (setq r 0)))
      ((#x14 #x1A) (let ((m (ash 1 (logand (arg 0) 15))))                       ; EnableIntc
                     (setq r (if (= (logand *intc-mask* m) 0) 1 0))
                     (setq *intc-mask* (logior *intc-mask* m))))
      ((#x15 #x1B) (let ((m (ash 1 (logand (arg 0) 15))))                       ; DisableIntc
                     (setq r (if (= (logand *intc-mask* m) 0) 0 1))
                     (setq *intc-mask* (logand *intc-mask* (lognot m)))))
      ((#x16 #x1C) (let ((m (ash 1 (+ 16 (logand (arg 0) 15)))))                ; EnableDmac
                     (setq r (if (= (logand (d-stat) m) 0) 1 0))
                     (setf (d-stat) (logior (d-stat) m))))
      ((#x17 #x1D) (let ((m (ash 1 (+ 16 (logand (arg 0) 15)))))                ; DisableDmac
                     (setq r (if (= (logand (d-stat) m) 0) 0 1))
                     (setf (d-stat) (logand (d-stat) (lognot m)))))
      ((#x18 #x1E #xFC #xFD)                                ; SetAlarm(hsyncs, handler, arg)
       (let ((i 0) (found nil))
         (dotimes (k 64) (when (and (not found) (= (aref *alarm-used* k) 0)) (setq i k found t)))
         (if (not found)
             (setq r -1)
             (progn
               (setf (aref *alarm-used* i) 1 (aref *alarm-due* i) (+ *ee-cycles* (* (logand (arg 0) #xFFFF) +hsync-cycles+))
                     (aref *alarm-addr* i) (arg 1) (aref *alarm-arg* i) (arg 2) (aref *alarm-gp* i) (gpr32 28)
                     (aref *alarm-time* i) (arg 0))
               (setq r (+ i 1))))))
      ((#x19 #x1F #xFE #xFF) (let ((i (- (arg 0) 1)))        ; ReleaseAlarm
                               (setq r (if (and (< i 64) (= (aref *alarm-used* i) 1))
                                           (progn (setf (aref *alarm-used* i) 0) 0) -1))))
      (#x20 (setq r (sc-create-thread (arg 0))))                                 ; CreateThread
      (#x21 (let ((id (arg 0)))                                                  ; DeleteThread
              (setq r (if (and (thr-valid id) (/= id *cur*) (= (aref *thr-status* id) 16))
                          (progn (setf (aref *thr-status* id) 0) id) -1))))
      (#x22 (let ((id (arg 0)))                                                  ; StartThread(id, arg)
              (if (and (thr-valid id) (= (aref *thr-status* id) 16))
                  (progn (ctx-fresh id (aref *thr-entry* id) (arg 1))
                         (setf (aref *thr-prio* id) (aref *thr-init-prio* id))
                         (thr-ready id) (setq r id))
                  (setq r -1))))
      ((#x23 #x24) (let ((c *cur*))                                              ; ExitThread, ExitDeleteThread
                     (unless (= c 0)
                       (setf (aref *thr-status* c) (if (= an #x24) 0 16) (aref *thr-wait* c) 0))
                     (setq set 0)))
      ((#x25 #x26) (let ((id (arg 0)))                                           ; TerminateThread
                     (setq r (if (and (thr-valid id) (/= id *cur*))
                                 (progn (setf (aref *thr-status* id) 16 (aref *thr-wait* id) 0) id) -1))))
      ((#x27 #x28) (setq r 0))                                                   ; Disable/EnableDispatchThread
      ((#x29 #x2A) (let ((id (if (= (arg 0) 0) *cur* (arg 0))))                  ; ChangeThreadPriority
                     (if (thr-valid id)
                         (progn (setq r (aref *thr-prio* id))
                                (setf (aref *thr-prio* id) (logand (arg 1) 127))
                                (when (= (aref *thr-status* id) 1) (thr-ready id)))
                         (setq r -1))))
      ((#x2B #x2C) (let ((p (logand (arg 0) 127)))                               ; RotateThreadReadyQueue(prio)
                     (let ((first1 0))
                       (declare (type (unsigned-byte 32) first1))
                       (loop for id from 1 below +max-thr+ do
                         (when (and (= (aref *thr-status* id) 1) (= (aref *thr-prio* id) p)
                                    (or (= first1 0) (< (aref *thr-seq* id) (aref *thr-seq* first1))))
                           (setq first1 id)))
                       (unless (= first1 0) (thr-ready first1)))
                     (setq r p)))
      ((#x2D #x2E) (let ((id (arg 0)))                                           ; ReleaseWaitThread
                     (if (and (thr-valid id) (or (= (aref *thr-status* id) 4) (= (aref *thr-status* id) 12)))
                         (progn (thr-wake id #xFFFFFFFE) (setq r id))   ; the wait ends with an error
                         (setq r -1))))
      (#x2F (setq r *cur*))                                                      ; GetThreadId
      ((#x30 #x31) (setq r (sc-refer-thread (arg 0) (arg 1))))                   ; ReferThreadStatus
      (#x32 (let ((c *cur*))                                                     ; SleepThread
              (if (> (aref *thr-wakeups* c) 0)
                  (progn (setf (aref *thr-wakeups* c) (- (aref *thr-wakeups* c) 1)) (setq r c))
                  (progn (set-v0 c) (setq set 0) (thr-block 1 0)))))
      ((#x33 #x34) (let ((id (arg 0)))                                           ; WakeupThread
                     (cond ((not (thr-valid id)) (setq r -1))
                           ((and (= (aref *thr-wait* id) 1)
                                 (or (= (aref *thr-status* id) 4) (= (aref *thr-status* id) 12)))
                            (thr-wake id id) (setq r id))
                           (t (setf (aref *thr-wakeups* id) (+ (aref *thr-wakeups* id) 1)) (setq r id)))))
      ((#x35 #x36) (let ((id (if (= (arg 0) 0) *cur* (arg 0))))                  ; CancelWakeupThread
                     (if (thr-valid id)
                         (progn (setq r (aref *thr-wakeups* id)) (setf (aref *thr-wakeups* id) 0))
                         (setq r -1))))
      ((#x37 #x38) (let ((id (arg 0)))                                           ; SuspendThread
                     (cond ((not (thr-valid id)) (setq r -1))
                           ((= (aref *thr-status* id) 1) (setf (aref *thr-status* id) 8) (setq r id))
                           ((= (aref *thr-status* id) 4) (setf (aref *thr-status* id) 12) (setq r id))
                           (t (setq r -1)))))
      ((#x39 #x3A) (let ((id (arg 0)))                                           ; ResumeThread
                     (cond ((not (thr-valid id)) (setq r -1))
                           ((= (aref *thr-status* id) 8) (thr-ready id) (setq r id))
                           ((= (aref *thr-status* id) 12) (setf (aref *thr-status* id) 4) (setq r id))
                           (t (setq r -1)))))
      (#x3C (setq r (sc-setup-thread (arg 0) (arg 1) (arg 2) (arg 3))))         ; SetupThread
      (#x3D (let ((c (max 1 *cur*)))                                             ; SetupHeap(base, size)
              (setf (aref *thr-heap* c) (if (= (arg 1) #xFFFFFFFF) (aref *thr-stack* c) (wrap 32 (+ (arg 0) (arg 1)))))
              (setq r (aref *thr-heap* c))))
      (#x3E (setq r (aref *thr-heap* (max 1 *cur*))))                            ; EndOfHeap
      (#x40 (let ((id 0) (p (arg 0)))                                            ; CreateSema(ee_sema_t *)
              (loop for s from 1 below +max-sema+ do
                (when (= (aref *sema-used* s) 0) (setq id s) (return)))
              (if (= id 0)
                  (setq r -1)
                  (progn (setf (aref *sema-used* id) 1
                               (aref *sema-max* id) (sext 32 (peek32 (+ p 4)))
                               (aref *sema-init* id) (sext 32 (peek32 (+ p 8)))
                               (aref *sema-count* id) (sext 32 (peek32 (+ p 8)))
                               (aref *sema-attr* id) (peek32 (+ p 16)) (aref *sema-option* id) (peek32 (+ p 20)))
                         (setq r id)))))
      ((#x41 #x49) (let ((id (arg 0)))                                           ; DeleteSema
                     (if (sema-ok id)
                         (progn (loop (let ((w (sema-waiter id))) (when (= w 0) (return)) (thr-wake w #xFFFFFFFF)))
                                (setf (aref *sema-used* id) 0) (setq r id))
                         (setq r -1))))
      ((#x42 #x43) (setq r (sc-signal-sema (arg 0))))                            ; SignalSema
      (#x44 (let ((id (arg 0)))                                                  ; WaitSema
              (cond ((not (sema-ok id)) (setq r -1))
                    ((> (aref *sema-count* id) 0)
                     (setf (aref *sema-count* id) (- (aref *sema-count* id) 1)) (setq r id))
                    ((= *in-irq* 1) (setq r -1))
                    (t (set-v0 id) (setq set 0) (thr-block 2 id)))))
      ((#x45 #x46) (let ((id (arg 0)))                                           ; PollSema
                     (setq r (if (and (sema-ok id) (> (aref *sema-count* id) 0))
                                 (progn (setf (aref *sema-count* id) (- (aref *sema-count* id) 1)) id)
                                 -1))))
      ((#x47 #x48) (let ((id (arg 0)) (p (arg 1)))                               ; ReferSemaStatus
                     (if (sema-ok id)
                         (progn (unless (= p 0)
                                  (poke32 p (aref *sema-count* id)) (poke32 (+ p 4) (aref *sema-max* id))
                                  (poke32 (+ p 8) (aref *sema-init* id)) (poke32 (+ p 12) (sema-waiters id))
                                  (poke32 (+ p 16) (aref *sema-attr* id)) (poke32 (+ p 20) (aref *sema-option* id)))
                                (setq r id))
                         (setq r -1))))
      ((#x4A #x6E) (setq r 0))                                                   ; SetOsdConfigParam(2)
      (#x4B (unless (= (arg 0) 0) (poke32 (arg 0) 0)) (setq r 0))                ; GetOsdConfigParam: Japanese, 4:3
      (#x6F (unless (= (arg 0) 0) (dotimes (i (arg 1)) (ram-write8 (ee-addr (+ (arg 0) i)) 0))) (setq r 0))
      ((#x4C #x4D #x4E #x4F) (setq r 0))                                         ; Get/SetGsH/VParam
      ((#x50 #x51 #x52 #x53) (kern-todo n))                                      ; event flags
      ((#x5C #x5D #x5E #x5F) (let ((h (arg 1)))                                  ; Enable/DisableIntc/DmacHandler
                               (when (and (> h 0) (< h +max-handlers+))
                                 (setf (aref *h-on* h) (if (or (= an #x5C) (= an #x5E)) 1 0)))
                               (setq r 0)))
      ((#x60 #x61 #x62 #x64 #x68 #x66 #x6A #x6B) (setq r 0))                     ; caches, KSeg0, CpuConfig
      ((#x63 #x67) (setq r (sext 32 (aref (mips-cop0 *ee*) (logand (arg 0) 31))))) ; GetCop0
      ((#x6C #x6D) (setq r 0))
      (#x70 (setq r (wrap 32 (gsm-imr *gsm*))))                                  ; GsGetIMR
      (#x71 (let ((old (gsm-imr *gsm*)))                                         ; GsPutIMR
              (gs-priv-write *gsm* #x1010 (arg 0) 32) (setq r (wrap 32 old))))
      (#x72 (setq r 0))
      (#x73 (setq *vsync-flag* (arg 0) *vsync-csr* (arg 1) r 0))                 ; SetVSyncFlag
      (#x74 (let ((k (arg 0)))                                                   ; SetSyscall(number, function)
              (cond ((< k 256) (ram-write32 (+ +custom-table+ (* 4 k)) (arg 1)))
                    ((= k #x12C)                ; Timer 3's INTC handler (Play!: a libcdvd's trick)
                     (handler-add 1 12 (arg 1) 0 0)
                     (setq *intc-mask* (logior *intc-mask* (ash 1 12)))))
              (setq r 0)))
      (#x75 (setq r 0))                                                          ; _print
      (#x76 (setq r -1))                                                         ; SifDmaStat: done
      (#x77 (let ((p (arg 0)) (count (max 1 (arg 1))))                           ; SifSetDma(transfers, count)
              (dotimes (i count)
                (let ((x (+ p (* 16 i))))
                  (sif-dma (peek32 x) (peek32 (+ x 4)) (peek32 (+ x 8)) (peek32 (+ x 12)))))
              (setq r 1)))
      (#x78 (sif-packet-processed) (setq r 0))                                  ; SifSetDChain, iSifSetDChain
      (#x79 (sif-set-reg (arg 0) (arg 1)) (setq r 0))                            ; SifSetReg
      (#x7A (setq r (sif-get-reg (arg 0))))                                      ; SifGetReg
      ((#x7B #x7D) (setq r 0))                                                   ; ExecOSD, PSMode
      (#x7C (setq r (deci2-call (arg 0) (arg 1))))                               ; Deci2Call
      (#x7E (setq r 0))                                                          ; MachineType
      (#x7F (setq r +ram-size+))                                                 ; GetMemorySize
      (otherwise
       (setq *kern-unknown* (+ *kern-unknown* 1))
       (say 0 "kern: unknown syscall " (dec n) " at " (hex pc 8))))
    (when (= set 1) (set-v0 r))
    (kern-reschedule))
  nil)

(defun kern-boot (entry gp)
  "the main thread (1) at ENTRY, running"
  (declare (type (unsigned-byte 32) entry gp))
  ;; the stubs: addiu v1, zero, -#x1000; syscall / addiu v1, zero, #x23; syscall
  (ram-write32 +stub-irq-ret+ #x2403F000) (ram-write32 (+ +stub-irq-ret+ 4) #x0000000C)
  (ram-write32 +stub-thread-exit+ #x24030023) (ram-write32 (+ +stub-thread-exit+ 4) #x0000000C)
  (ram-write32 +stub-custom-ret+ #x2403EFFF) (ram-write32 (+ +stub-custom-ret+ 4) #x0000000C)
  (setf (aref *thr-status* 1) 1 (aref *thr-prio* 1) 0 (aref *thr-init-prio* 1) 0 (aref *thr-entry* 1) entry
        (aref *thr-stack* 1) (- +ram-size+ #x10000) (aref *thr-stack-size* 1) #x10000 (aref *thr-seq* 1) 0)
  (setq *cur* 1)
  (r5900-reset-cop0 *ee*)
  ;; Status: CU0-2, EDI EIE, IM2 IM3, IE; kernel mode (Play!'s threads run with interrupts on)
  (setf (aref (mips-cop0 *ee*) 12) #x70030C01)
  (setf (aref (mips-gpr *ee*) 28) gp (aref (mips-gpr *ee*) 29) (- +ram-size+ #x100))
  (isa.mips:mips-reset *ee* entry)
  ;; the DMAC enabled (D_CTRL's DMAE): the console's kernel and browser use DMA before a game starts, and
  ;; games start channels without writing D_CTRL
  (setf (d-ctrl) 1)
  (dmac-cpcond0)
  (setq *iop-last-module* (stage-alloc 96) *iop-last-module-len* 0)
  ;; the IOP: its kernel, nothing of the game's on it yet
  (iop-cpu-reset)
  (iop-kernel-reset)
  (setq *iop-ee-mark* 0)
  nil)
