;;;; proc.lisp - LV2 process syscalls that look at the whole process: ids, object counts, parameters.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after the object table (sync.lisp), the file descriptors
;;;; (fs.lisp, fsdir.lisp) and the game's PARAM.SFO (game.lisp), which
;;;; these read.

(in-package :sys.ps3.lv2)

;;; ---- ids -----------------------------------------------------------------------

;; a game is the process 0x01000500 of a retail console, started by the
;; system process 0x01000300
(defconstant process-pid #x01000500)
(defconstant process-ppid #x01000300)

(deflv2 1 "sys_process_getpid" ()
  process-pid)

(deflv2 18 "sys_process_getppid" ()
  process-ppid)

;;; ---- objects -------------------------------------------------------------------
;;;; The object types of sys_process_get_number_of_object are the tags of
;;;; the objects' ids (sync.lisp obj-tag), plus the ones the HLE has no
;;;; objects of.

(defconstant sys_mem_object #x08)
(defconstant sys_intr_tag_object #x0A)
(defconstant sys_intr_service_handle_object #x0B)
(defconstant sys_trace_object #x21)
(defconstant sys_spuimage_object #x22)
(defconstant sys_prx_object #x23)
(defconstant sys_spuport_object #x24)
(defconstant sys_overlay_object #x25)
(defconstant sys_fs_fd_object #x73)

(defun process-object-count (type)
  "the number of live objects of TYPE (an id tag), or -1 for an unknown type"
  (declare (type (unsigned-byte 32) type))
  (cond
    ((= type sys_fs_fd_object)
     (let ((n 0))
       (dotimes (i fs-fd-max) (when (>= (aref *fs-fd-host* i) 0) (setq n (+ n 1))))
       (dotimes (i fs-dir-max) (when (/= (aref *fs-dir-open* i) 0) (setq n (+ n 1))))
       n))
    ((or (= type sys_intr_tag_object) (= type sys_intr_service_handle_object)
         (= type sys_trace_object) (= type sys_spuimage_object) (= type sys_prx_object)
         (= type sys_spuport_object) (= type sys_overlay_object))
     0)
    (t
     (let ((n 0) (known 0))
       (dotimes (kind obj-kinds)
         (when (and (/= kind obj-free) (= (obj-tag kind) type)) (setq known 1)))
       (dotimes (i obj-max)
         (when (and (/= (aref *obj-kind* i) obj-free) (= (obj-tag (aref *obj-kind* i)) type))
           (setq n (+ n 1))))
       (if (= known 1) n -1)))))

(deflv2 12 "sys_process_get_number_of_object" ((type u32) (nump u32))
  (let ((n (process-object-count type)))
    (cond ((< n 0) cell_einval)
          ((= nump 0) cell_efault)
          (t (mem-write 32 nump n) cell_ok))))

;;; ---- parameters ----------------------------------------------------------------

;; the sdk_version of the executable's sys_process_param (the loader sets
;; it; 0xFFFFFFFF, SYS_PROCESS_PARAM_SDK_VERSION_UNKNOWN, without one)
(declaim (type (unsigned-byte 32) *process-sdk-version*))
(defparameter *process-sdk-version* #xFFFFFFFF)

(deflv2 25 "sys_process_get_sdk_version" ((pid u32) (version u32))
  (cond ((/= pid process-pid) cell_esrch)
        ((= version 0) cell_efault)
        (t (mem-write 32 version *process-sdk-version*) cell_ok)))

;; 64 bytes: 0, then the TITLE_ID of the game's PARAM.SFO; a process
;; started without one (from /app_home) has none to give
(defconstant process-paramsfo-size #x40)

(deflv2 30 "_sys_process_get_paramsfo" ((buf u32))
  (let ((i (if (= *game-sfo-size* 0) -1 (sfo-find *game-sfo* *game-sfo-size* "TITLE_ID"))))
    (cond ((< i 0) cell_enoent)
          ((= buf 0) cell_efault)
          (t (guest-fill buf process-paramsfo-size 0)
             (sfo-copy-string *game-sfo* i (+ buf 1) 10)
             cell_ok))))
