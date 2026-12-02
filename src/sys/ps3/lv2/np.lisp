;;;; np.lisp - sceNp and sceNpCommerce2: signed out of PSN.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; With no network there is no PSN: sceNp initialises with the game's
;;;; memory pool and its manager reports SCE_NP_MANAGER_STATUS_OFFLINE;
;;;; sceNpCommerce2 (the store) initialises over it. Checks and codes as
;;;; RPCS3's sceNp.cpp, sceNp.h, sceNpCommerce2.cpp and sceNpCommerce2.h
;;;; read them [RPCS3] (facts only).

(in-package :sys.ps3.lv2)

(defconstant sce_np_error_not_initialized #x8002AA01)
(defconstant sce_np_error_already_initialized #x8002AA02)
(defconstant sce_np_error_invalid_argument #x8002AA03)
(defconstant sce_np_error_insufficient_buffer #x8002AA0F)
(defconstant sce_np_min_pool_size (* 128 1024))
(defconstant sce_np_manager_status_offline -1)
(defconstant sce_np_commerce2_error_already_initialized #x80023002)

(declaim (type (unsigned-byte 32) *np-init* *np-commerce2-init*))
(defparameter *np-init* 0)
(defparameter *np-commerce2-init* 0)

(defun np-reset () (setq *np-init* 0 *np-commerce2-init* 0))

(defhle "sceNp" "sceNpInit" ((poolsize u32) (pool u32))
  (cond ((= *np-init* 1) sce_np_error_already_initialized)
        ((or (= poolsize 0) (= pool 0)) sce_np_error_invalid_argument)
        ((< poolsize sce_np_min_pool_size) sce_np_error_insufficient_buffer)
        (t (setq *np-init* 1) cell_ok)))

(defhle "sceNp" "sceNpTerm" ()
  (cond ((= *np-init* 0) sce_np_error_not_initialized)
        (t (setq *np-init* 0) cell_ok)))

(defhle "sceNp" "sceNpManagerGetStatus" ((status u32))
  (cond ((= *np-init* 0) sce_np_error_not_initialized)
        ((= status 0) sce_np_error_invalid_argument)
        (t (mem-write 32 status (wrap 32 sce_np_manager_status_offline)) cell_ok)))

(defhle "sceNpCommerce2" "sceNpCommerce2Init" ()
  (cond ((= *np-commerce2-init* 1) sce_np_commerce2_error_already_initialized)
        ((= *np-init* 0) sce_np_error_not_initialized)
        (t (setq *np-commerce2-init* 1) cell_ok)))

(defhle "sceNpCommerce2" "sceNpCommerce2Term" ()
  (setq *np-commerce2-init* 0)
  cell_ok)
