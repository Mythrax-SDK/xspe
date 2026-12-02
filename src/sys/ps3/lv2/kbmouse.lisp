;;;; kbmouse.lisp - cellKb and cellMouse (exported by the sys_io library): no keyboard, no mouse.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host has no USB keyboard or mouse to give the guest, so every port
;;;; is empty: the libraries initialise, report nothing connected and answer
;;;; CELL_KB_ERROR_NO_DEVICE / CELL_MOUSE_ERROR_NO_DEVICE for a port's data,
;;;; as the console does with none plugged in. The checks and codes follow
;;;; RPCS3's cellKb.cpp, cellMouse.cpp, cellKb.h, cellMouse.h and
;;;; Io/Keyboard.h [RPCS3] (facts only); the libraries serve at most 7
;;;; devices whatever the maximum asked.

(in-package :sys.ps3.lv2)

(defconstant cell_kb_error_invalid_parameter #x80121002)
(defconstant cell_kb_error_already_initialized #x80121003)
(defconstant cell_kb_error_uninitialized #x80121004)
(defconstant cell_kb_error_no_device #x80121007)
(defconstant cell_kb_max_keyboards 127)
(defconstant cell_kb_codetype_ascii 1)
(defconstant cell_kb_rmode_packet 1)

(defconstant cell_mouse_error_invalid_parameter #x80121202)
(defconstant cell_mouse_error_already_initialized #x80121203)
(defconstant cell_mouse_error_uninitialized #x80121204)
(defconstant cell_mouse_error_no_device #x80121207)
(defconstant cell_max_mice 127)

(define-guest-struct cell-kb-info
  (max-connect u32) (now-connect u32) (info u32) (status u8 127))

(define-guest-struct cell-mouse-info
  (max-connect u32) (now-connect u32) (info u32)
  (vendor-id u16 127) (product-id u16 127) (status u8 127))

(declaim (type (unsigned-byte 32) *kb-max-connect* *mouse-max-connect*))
(defparameter *kb-max-connect* 0)      ; 0: cellKb not initialised
(defparameter *mouse-max-connect* 0)   ; 0: cellMouse not initialised

(defun kbmouse-reset () (setq *kb-max-connect* 0 *mouse-max-connect* 0))

;;; ---- cellKb ------------------------------------------------------------------------

(defhle "sys_io" "cellKbInit" ((max-connect u32))
  (cond ((/= *kb-max-connect* 0) cell_kb_error_already_initialized)
        ((or (= max-connect 0) (> max-connect cell_kb_max_keyboards)) cell_kb_error_invalid_parameter)
        (t (setq *kb-max-connect* (min max-connect 7)) cell_ok)))

(defhle "sys_io" "cellKbEnd" ()
  (cond ((= *kb-max-connect* 0) cell_kb_error_uninitialized)
        (t (setq *kb-max-connect* 0) cell_ok)))

(defhle "sys_io" "cellKbClearBuf" ((port u32))
  (cond ((= *kb-max-connect* 0) cell_kb_error_uninitialized)
        ((>= port cell_kb_max_keyboards) cell_kb_error_invalid_parameter)
        (t cell_kb_error_no_device)))

(defhle "sys_io" "cellKbGetInfo" ((info u32))
  (cond ((= *kb-max-connect* 0) cell_kb_error_uninitialized)
        ((= info 0) cell_kb_error_invalid_parameter)
        (t (guest-fill info (guest-sizeof cell-kb-info) 0)
           (guest-set cell-kb-info max-connect info *kb-max-connect*)
           cell_ok)))

(defhle "sys_io" "cellKbRead" ((port u32) (data u32))
  (cond ((= *kb-max-connect* 0) cell_kb_error_uninitialized)
        ((or (>= port cell_kb_max_keyboards) (= data 0)) cell_kb_error_invalid_parameter)
        (t cell_kb_error_no_device)))

(defhle "sys_io" "cellKbSetCodeType" ((port u32) (type u32))
  (cond ((= *kb-max-connect* 0) cell_kb_error_uninitialized)
        ((or (>= port cell_kb_max_keyboards) (> type cell_kb_codetype_ascii)) cell_kb_error_invalid_parameter)
        (t cell_ok)))

(defhle "sys_io" "cellKbSetReadMode" ((port u32) (rmode u32))
  (cond ((= *kb-max-connect* 0) cell_kb_error_uninitialized)
        ((or (>= port cell_kb_max_keyboards) (> rmode cell_kb_rmode_packet)) cell_kb_error_invalid_parameter)
        (t cell_ok)))

;;; ---- cellMouse ---------------------------------------------------------------------

(defhle "sys_io" "cellMouseInit" ((max-connect u32))
  (cond ((/= *mouse-max-connect* 0) cell_mouse_error_already_initialized)
        ((or (= max-connect 0) (> max-connect cell_max_mice)) cell_mouse_error_invalid_parameter)
        (t (setq *mouse-max-connect* (min max-connect 7)) cell_ok)))

(defhle "sys_io" "cellMouseEnd" ()
  (cond ((= *mouse-max-connect* 0) cell_mouse_error_uninitialized)
        (t (setq *mouse-max-connect* 0) cell_ok)))

(defhle "sys_io" "cellMouseClearBuf" ((port u32))
  (cond ((= *mouse-max-connect* 0) cell_mouse_error_uninitialized)
        ((>= port cell_max_mice) cell_mouse_error_invalid_parameter)
        (t cell_mouse_error_no_device)))

(defhle "sys_io" "cellMouseGetInfo" ((info u32))
  (cond ((= *mouse-max-connect* 0) cell_mouse_error_uninitialized)
        ((= info 0) cell_mouse_error_invalid_parameter)
        (t (guest-fill info (guest-sizeof cell-mouse-info) 0)
           (guest-set cell-mouse-info max-connect info *mouse-max-connect*)
           cell_ok)))

(defhle "sys_io" "cellMouseGetDataList" ((port u32) (data u32))
  (cond ((= *mouse-max-connect* 0) cell_mouse_error_uninitialized)
        ((or (>= port cell_max_mice) (= data 0)) cell_mouse_error_invalid_parameter)
        (t cell_mouse_error_no_device)))
