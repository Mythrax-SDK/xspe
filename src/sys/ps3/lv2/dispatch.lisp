;;;; dispatch.lisp - the generated HLE and syscall dispatchers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Load last: DEFINE-HLE-DISPATCH reads the finished tables of nid.lisp.
;;;;   (hle-call cpu module nid)    call MODULE's function NID -> 0 done,
;;;;                                1 a TODO stub ran, 2 unknown NID
;;;;   (hle-call-index cpu index)   the same by function index (the trap)
;;;;   (hle-resolve module nid)     -> the function index, or -1
;;;;   (hle-find-module ea len)     the module named by the LEN guest bytes
;;;;                                at EA -> its index, or -1
;;;;   (hle-install-thunks)         write every known function's thunk + OPD
;;;;   (hle-bind-unknown module nid) -> an index for an unresolved import
;;;;   (lv2-syscall cpu)            the syscall in r11 -> 0 done, 1 TODO,
;;;;                                2 unknown (r3 = CELL_ENOSYS)
;;;; Unknown and TODO calls log through host-hle-log and leave
;;;; *HLE-UNIMPLEMENTED-RESULT* in r3.

(in-package :sys.ps3.lv2)

(defun hle-fail (cpu)
  (declare (type ppu cpu))
  (setf (aref (ppu-gpr cpu) 3) (wrap 64 (sext 32 *hle-unimplemented-result*)))
  (hle-return cpu))

(defconstant hle-unbound-max 1024)

(declaim (type (simple-array (unsigned-byte 16) (1024)) *hle-unbound-module*)
         (type (simple-array (unsigned-byte 32) (1024)) *hle-unbound-nid*)
         (type (unsigned-byte 32) *hle-unbound-count*))
(defparameter *hle-unbound-module* (make-array 1024 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *hle-unbound-nid* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *hle-unbound-count* 0)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun hle-leaf (f)
    "the form running function F (an hle-fn-info) with CPU, -> 0 or 1"
    (if (hfn-todo f)
        `(progn (host-hle-log hle-log-todo ,(hfn-module f) ,(hfn-name f) ,(hfn-nid f))
                (hle-fail cpu)
                1)
        `(progn (,(hfn-sym f) cpu) 0)))

  (defun hle-unknown-form (module-name)
    `(progn (host-hle-log hle-log-unknown-nid ,module-name "" nid)
            (hle-fail cpu)
            2))

  (defun hle-module-case (leaf unknown)
    "a CASE over MODULE, then NID, choosing LEAF of each function"
    `(case module
       ,@(mapcar (lambda (m)
                   `(,(hmod-index m)
                     (case nid
                       ,@(mapcar (lambda (f) `(,(hfn-nid f) ,(funcall leaf f)))
                                 (sort (copy-list (hmod-fns m)) #'< :key #'hfn-nid))
                       (otherwise ,(funcall unknown (hmod-name m))))))
                 (hle-module-list))
       (otherwise ,(funcall unknown "?")))))

(defmacro define-hle-dispatch ()
  (let ((fns (hle-fn-list)) (mods (hle-module-list)))
    `(progn
       (defconstant hle-function-count ,(length fns))
       (defconstant hle-module-count ,(length mods))

       (defun hle-call (cpu module nid)
         (declare (type ppu cpu) (type (unsigned-byte 32) module nid))
         ,(hle-module-case #'hle-leaf #'hle-unknown-form))

       ;; calls per function since the reset, for profiles and hang reports
       (declaim (type (simple-array (unsigned-byte 64) (,(max 1 (length fns)))) *hle-calls*)
                (type (simple-array (unsigned-byte 64) (1024)) *lv2-calls*))
       (defparameter *hle-calls* (make-array ,(max 1 (length fns)) :element-type '(unsigned-byte 64) :initial-element 0))
       (defparameter *lv2-calls* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0))

       (defun hle-calls-reset ()
         (dotimes (i ,(max 1 (length fns))) (setf (aref *hle-calls* i) 0))
         (dotimes (i 1024) (setf (aref *lv2-calls* i) 0)))

       (defun hle-write-calls (least)
         "print every HLE function and syscall called at least LEAST times, with its count"
         (declare (type (unsigned-byte 64) least))
         ,@(mapcar (lambda (f)
                     `(let ((n (aref *hle-calls* ,(hfn-index f))))
                        (when (and (> n 0) (>= n least))
                          (host-write-string "calls ")
                          (host-write-udec n)
                          (host-write-string ,(format nil " ~A::~A~%" (hfn-module f) (hfn-name f))))))
                   fns)
         (dotimes (i 1024)
           (let ((n (aref *lv2-calls* i)))
             (when (and (> n 0) (>= n least))
               (host-write-string "calls ")
               (host-write-udec n)
               (host-write-string " syscall ")
               (host-write-udec i)
               (host-newline)))))

       (defun hle-call-index (cpu index)
         (declare (type ppu cpu) (type (unsigned-byte 32) index))
         (when (< index hle-function-count)
           (setf (aref *hle-calls* index) (wrap 64 (+ (aref *hle-calls* index) 1))))
         (case index
           ,@(mapcar (lambda (f) `(,(hfn-index f) ,(hle-leaf f))) fns)
           (otherwise
            (let ((j (- index hle-function-count)))
              (if (and (>= index hle-function-count) (< j *hle-unbound-count*))
                  (hle-call cpu (aref *hle-unbound-module* j) (aref *hle-unbound-nid* j))
                  (let ((nid index))
                    ,(hle-unknown-form "?")))))))

       (defun hle-resolve (module nid)
         (declare (type (unsigned-byte 32) module nid))
         ,(hle-module-case (lambda (f) (hfn-index f)) (lambda (m) (declare (ignore m)) -1)))

       (defun hle-find-module (ea len)
         (declare (type (unsigned-byte 32) ea len))
         (cond
           ,@(mapcar (lambda (m)
                       `((and (= len ,(length (hmod-name m))) (guest-bytes= ea ,(hmod-name m)))
                         ,(hmod-index m)))
                     mods)
           (t -1)))

       (defun lv2-syscall (cpu)
         (declare (type ppu cpu))
         (let ((n (aref (ppu-gpr cpu) 11)))
           (when (< n 1024)
             (setf (aref *lv2-calls* n) (wrap 64 (+ (aref *lv2-calls* n) 1))))
           (case n
             ,@(mapcar (lambda (s)
                         `(,(lv2-number s)
                           ,(if (lv2-todo s)
                                `(progn (host-hle-log hle-log-todo-syscall "lv2" ,(lv2-name s) ,(lv2-number s))
                                        (setf (aref (ppu-gpr cpu) 3)
                                              (wrap 64 (sext 32 *hle-unimplemented-result*)))
                                        1)
                                `(progn (,(lv2-sym s) cpu) 0))))
                       (lv2-list))
             (otherwise
              (host-hle-log hle-log-unknown-syscall "lv2" "" (wrap 32 n))
              (setf (aref (ppu-gpr cpu) 3) (wrap 64 (sext 32 cell_enosys)))
              2)))))))

(define-hle-dispatch)

(defun hle-write-thunk (index)
  (declare (type (unsigned-byte 26) index))
  (mem-write 32 (hle-thunk-address index) (hle-trap-word index))
  (mem-write 32 (+ (hle-thunk-address index) 4) #x4E800020)   ; blr
  (mem-write 32 (hle-opd-address index) (hle-thunk-address index))
  (mem-write 32 (+ (hle-opd-address index) 4) 0))

(defun hle-install-thunks ()
  (dotimes (i hle-function-count) (hle-write-thunk i)))

(defun hle-bind-unknown (module nid)
  "an index whose thunk reports MODULE's unknown NID when called; -1 when full"
  (declare (type (unsigned-byte 32) module nid))
  (let ((found -1))
    (declare (type (signed-byte 32) found))
    (dotimes (j *hle-unbound-count*)
      (when (and (= (aref *hle-unbound-module* j) module) (= (aref *hle-unbound-nid* j) nid))
        (setq found j)))
    (cond ((>= found 0) (+ hle-function-count found))
          ((>= *hle-unbound-count* hle-unbound-max) -1)
          (t (let ((j *hle-unbound-count*))
               (setf (aref *hle-unbound-module* j) (wrap 16 module)
                     (aref *hle-unbound-nid* j) nid)
               (setq *hle-unbound-count* (+ j 1))
               (hle-write-thunk (+ hle-function-count j))
               (+ hle-function-count j))))))

(defun hle-reset ()
  "Forget all HLE state (a new process)."
  (hle-calls-reset)
  (setq *hle-stop* hle-stop-none
        *hle-unbound-count* 0
        *prx-scratch* 0
        *pad-max-connect* 0
        *process-sdk-version* #xFFFFFFFF)
  (arena-reset *user-arena*)
  (arena-reset *sys-arena*)
  (arena-reset *stack-arena*)
  (ppu-thread-reset)
  (obj-reset)
  (mm-reset)
  (timer-recompute)
  (sched-reset)
  (prx-thread-reset)
  (tls-reset)
  (sysutil-reset)
  (msgdlg-reset)
  (gcm-reset)
  (plat-reset)
  (fs-reset)
  (kbmouse-reset)
  (net-reset)
  (np-reset)
  (fsdir-reset) (game-reset) (audio-reset) (avconf-reset) (savedata-reset) (trophy-reset))

;; the PPU's opcode-1 trap (isa.ppc:hle-trap) lands here
(defun hle-trap (cpu index)
  (declare (type ppu cpu) (type (unsigned-byte 26) index))
  (hle-call-index cpu index)
  nil)
