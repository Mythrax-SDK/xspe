;;;; sync.lisp - LV2 synchronization objects: the ID table, lwmutex, lwcond, mutex, cond, semaphore, rwlock, event flag.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every LV2 object (these, event queues and ports, timers) is a slot of
;;;; one table: a kind, a protocol, an attribute word and six generic words
;;;; A..F that each kind names with its own accessor macros. Its id is
;;;; (tag << 24) | (slot + 1), the tag telling the kind as LV2's ids do
;;;; (0x85 mutex, 0x86 cond, ...). Waiters are not queued: a blocked thread
;;;; records (kind, object slot) in the thread table, and waking picks the
;;;; first waiter in the object's protocol order (thread.lisp).
;;;;
;;;; Ownership is handed over: unlocking a mutex (or lwmutex) with waiters
;;;; makes the first waiter the owner, with the lock count it asked for, and
;;;; wakes it with its result. A condition waiter, when signalled, goes on to
;;;; wait for its mutex (SCHED-REQUEUE) and gets its lock count back with it.
;;;; Priority inheritance is not modelled (treated as priority order).

(in-package :sys.ps3.lv2)

;;; ---- the object table ---------------------------------------------------------------------

(defconstant obj-max 512)

(defconstant obj-free 0)
(defconstant obj-mutex 1)
(defconstant obj-cond 2)
(defconstant obj-rwlock 3)
(defconstant obj-sema 4)
(defconstant obj-lwmutex 5)
(defconstant obj-lwcond 6)
(defconstant obj-eflag 7)
(defconstant obj-equeue 8)
(defconstant obj-eport 9)
(defconstant obj-timer 10)
(defconstant obj-mem 11)                ; an mmapper memory object (mmapper.lisp)
(defconstant obj-kinds 12)

(declaim (type (simple-array (unsigned-byte 8) (512)) *obj-kind*)
         (type (simple-array (unsigned-byte 32) (512)) *obj-proto* *obj-attr*)
         (type (simple-array (unsigned-byte 64) (512)) *obj-a* *obj-b* *obj-c* *obj-d* *obj-e* *obj-f*
               *obj-name* *obj-key*))
(defparameter *obj-kind* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *obj-proto* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *obj-attr* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *obj-a* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-b* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-c* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-d* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-e* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-f* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-name* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *obj-key* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0))

(defun obj-reset ()
  (dotimes (i obj-max)
    (setf (aref *obj-kind* i) obj-free (aref *obj-proto* i) 0 (aref *obj-attr* i) 0
          (aref *obj-a* i) 0 (aref *obj-b* i) 0 (aref *obj-c* i) 0 (aref *obj-d* i) 0
          (aref *obj-e* i) 0 (aref *obj-f* i) 0 (aref *obj-name* i) 0 (aref *obj-key* i) 0)))

(defun obj-tag (kind)
  "the top byte of the ids of objects of KIND"
  (declare (type (unsigned-byte 8) kind))
  (cond ((= kind obj-mutex) #x85) ((= kind obj-cond) #x86) ((= kind obj-rwlock) #x88)
        ((= kind obj-sema) #x96) ((= kind obj-lwmutex) #x95) ((= kind obj-lwcond) #x97)
        ((= kind obj-eflag) #x98) ((= kind obj-equeue) #x8D) ((= kind obj-eport) #x0E)
        ((= kind obj-timer) #x11) ((= kind obj-mem) #x08) (t 0)))

(defun obj-id (slot)
  (declare (type (unsigned-byte 32) slot))
  (logior (ash (obj-tag (aref *obj-kind* slot)) 24) (+ slot 1)))

(defun obj-find (id kind)
  "the slot of the live object of KIND whose id is ID, or OBJ-MAX"
  (declare (type (unsigned-byte 64) id) (type (unsigned-byte 8) kind))
  (let ((slot (- (ldb (byte 24 0) id) 1)))
    (if (and (= (ash id -24) (obj-tag kind)) (>= slot 0) (< slot obj-max)
             (= (aref *obj-kind* slot) kind))
        slot
        obj-max)))

(defun obj-new (kind protocol)
  "a fresh object of KIND with PROTOCOL, all words 0 -> its slot, or OBJ-MAX when full"
  (declare (type (unsigned-byte 8) kind) (type (unsigned-byte 32) protocol))
  (dotimes (i obj-max obj-max)
    (when (= (aref *obj-kind* i) obj-free)
      (setf (aref *obj-kind* i) kind (aref *obj-proto* i) protocol (aref *obj-attr* i) 0
            (aref *obj-a* i) 0 (aref *obj-b* i) 0 (aref *obj-c* i) 0 (aref *obj-d* i) 0
            (aref *obj-e* i) 0 (aref *obj-f* i) 0 (aref *obj-name* i) 0 (aref *obj-key* i) 0)
      (return i))))

(defun obj-delete (slot)
  (declare (type (unsigned-byte 32) slot))
  (setf (aref *obj-kind* slot) obj-free))

(defmacro obj-create (kind protocol out &body init)
  "allocate an object of KIND, run INIT with SLOT bound, store its id at
   the guest address OUT -> CELL_OK, or CELL_EAGAIN when the table is full"
  `(let ((slot (obj-new ,kind ,protocol)))
     (cond ((= slot obj-max) cell_eagain)
           (t ,@init
              (mem-write 32 ,out (obj-id slot))
              cell_ok))))

(defun sync-protocol-p (protocol)
  "a protocol a queue can wake its waiters in"
  (declare (type (unsigned-byte 32) protocol))
  (or (= protocol sys_sync_fifo) (= protocol sys_sync_priority)))

;;; ---- lwmutex (the kernel side) ----------------------------------------------------------------
;;;; The sys_lwmutex_t lives in guest memory; sysPrxForUser (prx4user.lisp)
;;;; enters the kernel only when it is contended. A blocked locker waits
;;;; for WAIT-LWMUTEX on the kernel object named by the struct's
;;;; sleep_queue. The kernel words: A = signalled (an unlock without
;;;; waiters, for the raw syscalls), C = the control struct.

(define-guest-struct sys-lwmutex
  (owner u32) (waiter u32) (attribute u32) (recursive-count u32) (sleep-queue u32) (pad u32))

(define-guest-struct sys-lwmutex-attribute
  (protocol u32) (recursive u32) (name u64))

(defconstant lwmutex-free #xFFFFFFFF)
(defconstant lwmutex-dead #xFFFFFFFE)
(defconstant lwmutex-reserved #xFFFFFFFD)

(defmacro lwm-signaled (s) `(aref *obj-a* ,s))
(defmacro lwm-control (s) `(aref *obj-c* ,s))

(deflv2 95 "_sys_lwmutex_create"
    ;; has-name is a flag word (sysPrxForUser passes #x80000001), not a count
    ((lwmutex-id u32) (protocol u32) (control u32) (has-name u32) (name u64))
  (cond ((not (or (sync-protocol-p protocol) (= protocol sys_sync_retry))) cell_einval)
        ((= lwmutex-id 0) cell_efault)
        (t (obj-create obj-lwmutex (if (= protocol sys_sync_fifo) sys_sync_fifo sys_sync_priority) lwmutex-id
             (setf (lwm-control slot) control (aref *obj-name* slot) name)))))

(deflv2 96 "_sys_lwmutex_destroy" ((lwmutex-id u32))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-lwmutex s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(defun lwmutex-waiter-decrement (ctl)
  (declare (type (unsigned-byte 32) ctl))
  (let ((n (guest-ref sys-lwmutex waiter ctl)))
    (when (> n 0) (guest-set sys-lwmutex waiter ctl (- n 1)))))

(defun lwmutex-grant (w ctl)
  "the waiter W gets the lwmutex at CTL and wakes"
  (declare (type (unsigned-byte 32) w ctl))
  (cond ((= (aref *thr-warg0* w) 1)
         ;; a sysPrxForUser locker: it owns the lwmutex when it wakes
         (guest-set sys-lwmutex owner ctl (ppu-thread-id w))
         (guest-set sys-lwmutex recursive-count ctl (ldb (byte 32 0) (aref *thr-warg1* w)))
         (lwmutex-waiter-decrement ctl))
        ;; a raw _sys_lwmutex_lock caller takes it itself
        (t (guest-set sys-lwmutex owner ctl lwmutex-reserved)))
  (sched-wake w (ldb (byte 32 0) (aref *thr-warg2* w))))

(defun lwmutex-pass (ctl)
  "The owner of the lwmutex at CTL unlocks it for the last time: the first
   waiter gets it, or it is free."
  (declare (type (unsigned-byte 32) ctl))
  (let* ((s (obj-find (guest-ref sys-lwmutex sleep-queue ctl) obj-lwmutex))
         (w (if (= s obj-max) ppu-thread-max (sched-waiter wait-lwmutex s (aref *obj-proto* s)))))
    (if (< w ppu-thread-max)
        (lwmutex-grant w ctl)
        (guest-set sys-lwmutex owner ctl lwmutex-free))))

(defun lwmutex-sleep (slot ctl timeout count result)
  "thread SLOT (a sysPrxForUser locker) waits for the lwmutex at CTL, to
   own it COUNT times and return RESULT -> CELL_OK, or CELL_ESRCH when the
   kernel object is gone"
  (declare (type (unsigned-byte 32) slot ctl count result) (type (unsigned-byte 64) timeout))
  (let ((s (obj-find (guest-ref sys-lwmutex sleep-queue ctl) obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          (t (guest-set sys-lwmutex waiter ctl (wrap 32 (+ (guest-ref sys-lwmutex waiter ctl) 1)))
             (sched-block slot wait-lwmutex s timeout)
             (setf (aref *thr-warg0* slot) 1 (aref *thr-warg1* slot) count (aref *thr-warg2* slot) result)
             cell_ok))))

(defun lwmutex-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (when (= (aref *thr-warg0* w) 1)
    (lwmutex-waiter-decrement (ldb (byte 32 0) (lwm-control (aref *thr-wobj* w)))))
  (sched-wake w cell_etimedout))

(deflv2 97 "_sys_lwmutex_lock" ((lwmutex-id u32) (timeout u64))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          ((= (lwm-signaled s) 1) (setf (lwm-signaled s) 0) cell_ok)
          (t (sched-block *thr-current* wait-lwmutex s timeout)
             (setf (aref *thr-warg2* *thr-current*) cell_ok)
             cell_ok))))

(deflv2 98 "_sys_lwmutex_unlock" ((lwmutex-id u32))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (if (= s obj-max)
        cell_esrch
        (let ((w (sched-waiter wait-lwmutex s (aref *obj-proto* s))))
          (if (< w ppu-thread-max)
              (lwmutex-grant w (ldb (byte 32 0) (lwm-control s)))
              (setf (lwm-signaled s) 1))
          cell_ok))))

(deflv2 99 "_sys_lwmutex_trylock" ((lwmutex-id u32))
  (let ((s (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= s obj-max) cell_esrch)
          ((= (lwm-signaled s) 1) (setf (lwm-signaled s) 0) cell_ok)
          (t cell_ebusy))))

(deflv2-todo (117 "_sys_lwmutex_unlock2"))

;;; ---- lwcond -------------------------------------------------------------------------------------
;;;; sys_lwcond_t {lwmutex, lwcond_queue} in guest memory; the kernel words:
;;;; A = the lwmutex's guest address, C = the control struct. A waiter
;;;; waits for WAIT-LWCOND with WARG1 = the recursive count to restore.

(define-guest-struct sys-lwcond (lwmutex u32) (lwcond-queue u32))

(defmacro lwc-lwmutex (s) `(aref *obj-a* ,s))
(defmacro lwc-control (s) `(aref *obj-c* ,s))

(deflv2 111 "_sys_lwcond_create" ((lwcond-id u32) (lwmutex-id u32) (control u32) (name u64))
  (let ((m (obj-find lwmutex-id obj-lwmutex)))
    (cond ((= lwcond-id 0) cell_efault)
          ((= m obj-max) cell_esrch)
          (t (obj-create obj-lwcond (aref *obj-proto* m) lwcond-id
               (setf (lwc-lwmutex slot) (lwm-control m) (lwc-control slot) control
                     (aref *obj-name* slot) name))))))

(deflv2 112 "_sys_lwcond_destroy" ((lwcond-id u32))
  (let ((s (obj-find lwcond-id obj-lwcond)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-lwcond s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(deflv2-todo
  (113 "_sys_lwcond_queue_wait")
  (115 "_sys_lwcond_signal")
  (116 "_sys_lwcond_signal_all"))

(defun lwcond-requeue (w)
  "the lwcond waiter W was signalled (or timed out): it takes its lwmutex
   back, now or when the owner unlocks it"
  (declare (type (unsigned-byte 32) w))
  (let* ((ctl (ldb (byte 32 0) (lwc-lwmutex (aref *thr-wobj* w))))
         (m (obj-find (guest-ref sys-lwmutex sleep-queue ctl) obj-lwmutex)))
    (cond ((= (guest-ref sys-lwmutex owner ctl) lwmutex-free)
           (setf (aref *thr-warg0* w) 1)
           (lwmutex-grant w ctl))
          ((= m obj-max) (sched-wake w cell_esrch))
          (t (guest-set sys-lwmutex waiter ctl (wrap 32 (+ (guest-ref sys-lwmutex waiter ctl) 1)))
             (sched-requeue w wait-lwmutex m)))))

(defun lwcond-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (setf (aref *thr-warg2* w) cell_etimedout)
  (lwcond-requeue w))

;;; ---- mutex ----------------------------------------------------------------------------------------
;;;; A = the owner's thread id (0 free), B = its lock count, C = the conds on it.

(define-guest-struct sys-mutex-attribute
  (protocol u32) (recursive u32) (pshared u32) (adaptive u32) (ipc-key u64) (flags u32) (pad u32)
  (name u64))

(defmacro mutex-owner (s) `(aref *obj-a* ,s))
(defmacro mutex-count (s) `(aref *obj-b* ,s))
(defmacro mutex-conds (s) `(aref *obj-c* ,s))

(deflv2 100 "sys_mutex_create" ((mutex-id u32) (attr u32))
  (if (or (= mutex-id 0) (= attr 0))
      cell_efault
      (let ((protocol (guest-ref sys-mutex-attribute protocol attr))
            (recursive (guest-ref sys-mutex-attribute recursive attr)))
        (cond ((not (or (sync-protocol-p protocol) (= protocol sys_sync_priority_inherit))) cell_einval)
              ((not (or (= recursive sys_sync_recursive) (= recursive sys_sync_not_recursive))) cell_einval)
              (t (obj-create obj-mutex (if (= protocol sys_sync_fifo) sys_sync_fifo sys_sync_priority) mutex-id
                   (setf (aref *obj-attr* slot) recursive
                         (aref *obj-name* slot) (guest-ref sys-mutex-attribute name attr))))))))

(deflv2 101 "sys_mutex_destroy" ((mutex-id u32))
  (let ((s (obj-find mutex-id obj-mutex)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (mutex-owner s) 0) cell_ebusy)
          ((> (mutex-conds s) 0) cell_eperm)
          ((> (sched-waiters wait-mutex s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(defun mutex-take (s tid)
  "the thread TID tries to lock mutex S -> CELL_OK, CELL_EBUSY (held by
   another), or an error"
  (declare (type (unsigned-byte 32) s tid))
  (cond ((= (mutex-owner s) 0) (setf (mutex-owner s) tid (mutex-count s) 1) cell_ok)
        ((/= (mutex-owner s) tid) cell_ebusy)
        ((/= (aref *obj-attr* s) sys_sync_recursive) cell_edeadlk)
        ((= (mutex-count s) #xFFFFFFFF) cell_ekresource)
        (t (setf (mutex-count s) (+ (mutex-count s) 1)) cell_ok)))

(defun mutex-release (s)
  "mutex S is unlocked for the last time: the first waiter gets it"
  (declare (type (unsigned-byte 32) s))
  (let ((w (sched-waiter wait-mutex s (aref *obj-proto* s))))
    (cond ((< w ppu-thread-max)
           (setf (mutex-owner s) (ppu-thread-id w) (mutex-count s) (aref *thr-warg1* w))
           (sched-wake w (ldb (byte 32 0) (aref *thr-warg2* w))))
          (t (setf (mutex-owner s) 0 (mutex-count s) 0)))))

(deflv2 102 "sys_mutex_lock" ((mutex-id u32) (timeout u64))
  (let ((s (obj-find mutex-id obj-mutex)))
    (if (= s obj-max)
        cell_esrch
        (let ((r (mutex-take s (ppu-thread-current-id))))
          (cond ((/= r cell_ebusy) r)
                (t (sched-block *thr-current* wait-mutex s timeout)
                   (setf (aref *thr-warg1* *thr-current*) 1 (aref *thr-warg2* *thr-current*) cell_ok)
                   cell_ok))))))

(deflv2 103 "sys_mutex_trylock" ((mutex-id u32))
  (let ((s (obj-find mutex-id obj-mutex)))
    (if (= s obj-max) cell_esrch (mutex-take s (ppu-thread-current-id)))))

(deflv2 104 "sys_mutex_unlock" ((mutex-id u32))
  (let ((s (obj-find mutex-id obj-mutex)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (mutex-owner s) (ppu-thread-current-id)) cell_eperm)
          ((> (mutex-count s) 1) (setf (mutex-count s) (- (mutex-count s) 1)) cell_ok)
          (t (mutex-release s) cell_ok))))

;;; ---- cond -----------------------------------------------------------------------------------------
;;;; A = the mutex slot. A waiter waits for WAIT-COND with WARG1 = the lock
;;;; count to restore, WARG2 = its result once it has the mutex back.

(define-guest-struct sys-cond-attribute (pshared u32) (flags u32) (ipc-key u64) (name u64))

(defmacro cond-mutex (s) `(aref *obj-a* ,s))

(deflv2 105 "sys_cond_create" ((cond-id u32) (mutex-id u32) (attr u32))
  (let ((m (obj-find mutex-id obj-mutex)))
    (cond ((or (= cond-id 0) (= attr 0)) cell_efault)
          ((= m obj-max) cell_esrch)
          (t (let ((r (obj-create obj-cond (aref *obj-proto* m) cond-id
                        (setf (cond-mutex slot) m
                              (aref *obj-name* slot) (guest-ref sys-cond-attribute name attr)))))
               (when (= r cell_ok) (setf (mutex-conds m) (+ (mutex-conds m) 1)))
               r)))))

(deflv2 106 "sys_cond_destroy" ((cond-id u32))
  (let ((s (obj-find cond-id obj-cond)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-cond s) 0) cell_ebusy)
          (t (let ((m (cond-mutex s)))
               (when (> (mutex-conds m) 0) (setf (mutex-conds m) (- (mutex-conds m) 1))))
             (obj-delete s)
             cell_ok))))

(deflv2 107 "sys_cond_wait" ((cond-id u32) (timeout u64))
  (let ((s (obj-find cond-id obj-cond)))
    (if (= s obj-max)
        cell_esrch
        (let ((m (ldb (byte 32 0) (cond-mutex s))))
          (cond ((/= (mutex-owner m) (ppu-thread-current-id)) cell_eperm)
                (t (let ((count (mutex-count m)))
                     (mutex-release m)
                     (sched-block *thr-current* wait-cond s timeout)
                     (setf (aref *thr-warg1* *thr-current*) count (aref *thr-warg2* *thr-current*) cell_ok)
                     cell_ok)))))))

(defun cond-requeue (w)
  "the cond waiter W was signalled (or timed out): it takes the mutex back"
  (declare (type (unsigned-byte 32) w))
  (let ((m (ldb (byte 32 0) (cond-mutex (aref *thr-wobj* w)))))
    (cond ((= (mutex-owner m) 0)
           (setf (mutex-owner m) (ppu-thread-id w) (mutex-count m) (aref *thr-warg1* w))
           (sched-wake w (ldb (byte 32 0) (aref *thr-warg2* w))))
          (t (sched-requeue w wait-mutex m)))))

(defun cond-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (setf (aref *thr-warg2* w) cell_etimedout)
  (cond-requeue w))

(deflv2 108 "sys_cond_signal" ((cond-id u32))
  (let ((s (obj-find cond-id obj-cond)))
    (if (= s obj-max)
        cell_esrch
        (let ((w (sched-waiter wait-cond s (aref *obj-proto* s))))
          (when (< w ppu-thread-max) (cond-requeue w))
          cell_ok))))

(deflv2 109 "sys_cond_signal_all" ((cond-id u32))
  (let ((s (obj-find cond-id obj-cond)))
    (if (= s obj-max)
        cell_esrch
        (loop
          (let ((w (sched-waiter wait-cond s (aref *obj-proto* s))))
            (when (= w ppu-thread-max) (return cell_ok))
            (cond-requeue w))))))

(deflv2 110 "sys_cond_signal_to" ((cond-id u32) (thread-id u32))
  (let ((s (obj-find cond-id obj-cond)) (w (ppu-thread-slot thread-id)))
    (cond ((or (= s obj-max) (= w ppu-thread-max)) cell_esrch)
          ((not (and (= (aref *thr-state* w) thread-waiting) (= (aref *thr-wait* w) wait-cond)
                     (= (aref *thr-wobj* w) s)))
           cell_eperm)
          (t (cond-requeue w) cell_ok))))

;;; ---- semaphore ---------------------------------------------------------------------------------------
;;;; A = the value, B = the maximum.

(define-guest-struct sys-semaphore-attribute
  (protocol u32) (pshared u32) (ipc-key u64) (flags u32) (pad u32) (name u64))

(defmacro sema-value (s) `(aref *obj-a* ,s))
(defmacro sema-max (s) `(aref *obj-b* ,s))

(deflv2 90 "sys_semaphore_create" ((sem-id u32) (attr u32) (initial s32) (max s32))
  (cond ((or (= sem-id 0) (= attr 0)) cell_efault)
        ((or (<= max 0) (< initial 0) (> initial max)) cell_einval)
        ((not (sync-protocol-p (guest-ref sys-semaphore-attribute protocol attr))) cell_einval)
        (t (obj-create obj-sema (guest-ref sys-semaphore-attribute protocol attr) sem-id
             (setf (sema-value slot) initial (sema-max slot) max
                   (aref *obj-name* slot) (guest-ref sys-semaphore-attribute name attr))))))

(deflv2 91 "sys_semaphore_destroy" ((sem-id u32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-sema s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(deflv2 92 "sys_semaphore_wait" ((sem-id u32) (timeout u64))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sema-value s) 0) (setf (sema-value s) (- (sema-value s) 1)) cell_ok)
          (t (sched-block *thr-current* wait-sema s timeout) cell_ok))))

(deflv2 93 "sys_semaphore_trywait" ((sem-id u32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sema-value s) 0) (setf (sema-value s) (- (sema-value s) 1)) cell_ok)
          (t cell_ebusy))))

(deflv2 94 "sys_semaphore_post" ((sem-id u32) (count s32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((<= count 0) cell_einval)
          ;; waiters take their units at once, so they make room
          ((> (+ (sema-value s) count) (+ (sema-max s) (sched-waiters wait-sema s))) cell_ebusy)
          (t (let ((left count))
               (declare (type (signed-byte 32) left))
               (loop while (> left 0) do
                 (let ((w (sched-waiter wait-sema s (aref *obj-proto* s))))
                   (when (= w ppu-thread-max) (return))
                   (sched-wake w cell_ok)
                   (setq left (- left 1))))
               (setf (sema-value s) (+ (sema-value s) left))
               cell_ok)))))

(deflv2 114 "sys_semaphore_get_value" ((sem-id u32) (count u32))
  (let ((s (obj-find sem-id obj-sema)))
    (cond ((= s obj-max) cell_esrch)
          ((= count 0) cell_efault)
          (t (mem-write 32 count (sema-value s)) cell_ok))))

;;; ---- rwlock ------------------------------------------------------------------------------------------
;;;; A = the writer's thread id (0 none), B = the readers. Waiting writers
;;;; keep new readers out; a write unlock prefers a writer, else every reader.

(define-guest-struct sys-rwlock-attribute
  (protocol u32) (pshared u32) (ipc-key u64) (flags u32) (pad u32) (name u64))

(defmacro rw-writer (s) `(aref *obj-a* ,s))
(defmacro rw-readers (s) `(aref *obj-b* ,s))

(deflv2 120 "sys_rwlock_create" ((rwlock-id u32) (attr u32))
  (cond ((or (= rwlock-id 0) (= attr 0)) cell_efault)
        ((not (sync-protocol-p (guest-ref sys-rwlock-attribute protocol attr))) cell_einval)
        (t (obj-create obj-rwlock (guest-ref sys-rwlock-attribute protocol attr) rwlock-id
             (setf (aref *obj-name* slot) (guest-ref sys-rwlock-attribute name attr))))))

(deflv2 121 "sys_rwlock_destroy" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((or (/= (rw-writer s) 0) (> (rw-readers s) 0)
               (> (+ (sched-waiters wait-rlock s) (sched-waiters wait-wlock s)) 0))
           cell_ebusy)
          (t (obj-delete s) cell_ok))))

(defun rwlock-read-ok (s)
  (declare (type (unsigned-byte 32) s))
  (and (= (rw-writer s) 0) (= (sched-waiters wait-wlock s) 0)))

(deflv2 122 "sys_rwlock_rlock" ((rwlock-id u32) (timeout u64))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-writer s) (ppu-thread-current-id)) cell_edeadlk)
          ((rwlock-read-ok s) (setf (rw-readers s) (+ (rw-readers s) 1)) cell_ok)
          (t (sched-block *thr-current* wait-rlock s timeout) cell_ok))))

(deflv2 123 "sys_rwlock_tryrlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((rwlock-read-ok s) (setf (rw-readers s) (+ (rw-readers s) 1)) cell_ok)
          (t cell_ebusy))))

(defun rwlock-grant-writer (s)
  "the first waiting writer gets rwlock S -> T, or NIL when none waits"
  (declare (type (unsigned-byte 32) s))
  (let ((w (sched-waiter wait-wlock s (aref *obj-proto* s))))
    (when (< w ppu-thread-max)
      (setf (rw-writer s) (ppu-thread-id w))
      (sched-wake w cell_ok)
      t)))

(deflv2 124 "sys_rwlock_runlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-readers s) 0) cell_eperm)
          (t (setf (rw-readers s) (- (rw-readers s) 1))
             (when (= (rw-readers s) 0) (rwlock-grant-writer s))
             cell_ok))))

(deflv2 125 "sys_rwlock_wlock" ((rwlock-id u32) (timeout u64))
  (let ((s (obj-find rwlock-id obj-rwlock)) (tid (ppu-thread-current-id)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-writer s) tid) cell_edeadlk)
          ((and (= (rw-writer s) 0) (= (rw-readers s) 0)) (setf (rw-writer s) tid) cell_ok)
          (t (sched-block *thr-current* wait-wlock s timeout) cell_ok))))

(deflv2 126 "sys_rwlock_trywlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)) (tid (ppu-thread-current-id)))
    (cond ((= s obj-max) cell_esrch)
          ((= (rw-writer s) tid) cell_edeadlk)
          ((and (= (rw-writer s) 0) (= (rw-readers s) 0)) (setf (rw-writer s) tid) cell_ok)
          (t cell_ebusy))))

(deflv2 127 "sys_rwlock_wunlock" ((rwlock-id u32))
  (let ((s (obj-find rwlock-id obj-rwlock)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (rw-writer s) (ppu-thread-current-id)) cell_eperm)
          (t (setf (rw-writer s) 0)
             (unless (rwlock-grant-writer s)
               (loop
                 (let ((w (sched-waiter wait-rlock s (aref *obj-proto* s))))
                   (when (= w ppu-thread-max) (return))
                   (setf (rw-readers s) (+ (rw-readers s) 1))
                   (sched-wake w cell_ok))))
             cell_ok))))

(deflv2-todo (148 "_sys_rwlock_trywlock"))

;;; ---- event flag ----------------------------------------------------------------------------------------
;;;; A = the bit pattern; the attribute word is the waiter type. A waiter
;;;; waits for WAIT-EFLAG with WARG0 = its bits, WARG1 = its mode, WARG2 =
;;;; where to store the pattern it saw.

(define-guest-struct sys-event-flag-attribute
  (protocol u32) (pshared u32) (ipc-key u64) (flags u32) (type u32) (name u64))

(defconstant sys_sync_waiter_single #x10000)
(defconstant sys_sync_waiter_multiple #x20000)
(defconstant sys_event_flag_wait_and #x01)
(defconstant sys_event_flag_wait_or #x02)
(defconstant sys_event_flag_wait_clear #x10)
(defconstant sys_event_flag_wait_clear_all #x20)

(defmacro eflag-pattern (s) `(aref *obj-a* ,s))

(defun eflag-mode-p (mode)
  (declare (type (unsigned-byte 32) mode))
  (let ((test (logand mode #xF)) (clear (logand mode #xFFFFFFF0)))
    (and (or (= test sys_event_flag_wait_and) (= test sys_event_flag_wait_or))
         (or (= clear 0) (= clear sys_event_flag_wait_clear) (= clear sys_event_flag_wait_clear_all)))))

(defun eflag-match (pattern bits mode)
  (declare (type (unsigned-byte 64) pattern bits) (type (unsigned-byte 32) mode))
  (if (= (logand mode #xF) sys_event_flag_wait_and)
      (= (logand pattern bits) bits)
      (/= (logand pattern bits) 0)))

(defun eflag-after (pattern bits mode)
  "the pattern once a waiter with BITS and MODE has been satisfied"
  (declare (type (unsigned-byte 64) pattern bits) (type (unsigned-byte 32) mode))
  (let ((clear (logand mode #xFFFFFFF0)))
    (cond ((= clear sys_event_flag_wait_clear) (logxor pattern (logand pattern bits)))
          ((= clear sys_event_flag_wait_clear_all) 0)
          (t pattern))))

(deflv2 82 "sys_event_flag_create" ((id u32) (attr u32) (init u64))
  (if (or (= id 0) (= attr 0))
      cell_efault
      (let ((type (guest-ref sys-event-flag-attribute type attr)))
        (cond ((not (sync-protocol-p (guest-ref sys-event-flag-attribute protocol attr))) cell_einval)
              ((not (or (= type sys_sync_waiter_single) (= type sys_sync_waiter_multiple))) cell_einval)
              (t (obj-create obj-eflag (guest-ref sys-event-flag-attribute protocol attr) id
                   (setf (eflag-pattern slot) init (aref *obj-attr* slot) type
                         (aref *obj-name* slot) (guest-ref sys-event-flag-attribute name attr))))))))

(deflv2 83 "sys_event_flag_destroy" ((id u32))
  (let ((s (obj-find id obj-eflag)))
    (cond ((= s obj-max) cell_esrch)
          ((> (sched-waiters wait-eflag s) 0) cell_ebusy)
          (t (obj-delete s) cell_ok))))

(deflv2 85 "sys_event_flag_wait" ((id u32) (bitptn u64) (mode u32) (result u32) (timeout u64))
  (let ((s (obj-find id obj-eflag)))
    (cond ((not (eflag-mode-p mode)) cell_einval)
          ((= s obj-max) cell_esrch)
          ((eflag-match (eflag-pattern s) bitptn mode)
           (when (/= result 0) (mem-write 64 result (eflag-pattern s)))
           (setf (eflag-pattern s) (eflag-after (eflag-pattern s) bitptn mode))
           cell_ok)
          ((and (= (aref *obj-attr* s) sys_sync_waiter_single) (> (sched-waiters wait-eflag s) 0))
           cell_eperm)
          (t (sched-block *thr-current* wait-eflag s timeout)
             (setf (aref *thr-warg0* *thr-current*) bitptn (aref *thr-warg1* *thr-current*) mode
                   (aref *thr-warg2* *thr-current*) result)
             cell_ok))))

(deflv2 86 "sys_event_flag_trywait" ((id u32) (bitptn u64) (mode u32) (result u32))
  (let ((s (obj-find id obj-eflag)))
    (cond ((not (eflag-mode-p mode)) cell_einval)
          ((= s obj-max) cell_esrch)
          ((eflag-match (eflag-pattern s) bitptn mode)
           (when (/= result 0) (mem-write 64 result (eflag-pattern s)))
           (setf (eflag-pattern s) (eflag-after (eflag-pattern s) bitptn mode))
           cell_ok)
          (t cell_ebusy))))

(defun eflag-timeout (w)
  (declare (type (unsigned-byte 32) w))
  (let ((result (aref *thr-warg2* w)))
    (when (/= result 0) (mem-write 64 result (eflag-pattern (aref *thr-wobj* w))))
    (sched-wake w cell_etimedout)))

(deflv2 87 "sys_event_flag_set" ((id u32) (bitptn u64))
  (let ((s (obj-find id obj-eflag)))
    (if (= s obj-max)
        cell_esrch
        (progn
          (setf (eflag-pattern s) (logior (eflag-pattern s) bitptn))
          ;; every waiter in protocol order, each seeing what the earlier ones cleared
          (sched-clear-marks)
          (loop
            (let ((w (sched-waiter wait-eflag s (aref *obj-proto* s))))
              (when (= w ppu-thread-max) (return))
              (setf (aref *thr-mark* w) 1)
              (let ((bits (aref *thr-warg0* w)) (mode (ldb (byte 32 0) (aref *thr-warg1* w))))
                (when (eflag-match (eflag-pattern s) bits mode)
                  (when (/= (aref *thr-warg2* w) 0) (mem-write 64 (aref *thr-warg2* w) (eflag-pattern s)))
                  (setf (eflag-pattern s) (eflag-after (eflag-pattern s) bits mode))
                  (sched-wake w cell_ok)))))
          (sched-clear-marks)
          cell_ok))))

(deflv2 118 "sys_event_flag_clear" ((id u32) (bitptn u64))
  (let ((s (obj-find id obj-eflag)))
    (cond ((= s obj-max) cell_esrch)
          (t (setf (eflag-pattern s) (logand (eflag-pattern s) bitptn)) cell_ok))))

(deflv2 132 "sys_event_flag_cancel" ((id u32) (num u32))
  (let ((s (obj-find id obj-eflag)) (n 0))
    (declare (type (unsigned-byte 32) n))
    (cond ((= s obj-max) cell_esrch)
          (t (loop
               (let ((w (sched-waiter wait-eflag s (aref *obj-proto* s))))
                 (when (= w ppu-thread-max) (return))
                 (when (/= (aref *thr-warg2* w) 0) (mem-write 64 (aref *thr-warg2* w) (eflag-pattern s)))
                 (sched-wake w cell_ecanceled)
                 (setq n (+ n 1))))
             (when (/= num 0) (mem-write 32 num n))
             cell_ok))))

(deflv2 139 "sys_event_flag_get" ((id u32) (flags u32))
  (let ((s (obj-find id obj-eflag)))
    (cond ((= s obj-max) cell_esrch)
          ((= flags 0) cell_efault)
          (t (mem-write 64 flags (eflag-pattern s)) cell_ok))))
