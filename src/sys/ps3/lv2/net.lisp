;;;; net.lisp - sys_net (libnet) and cellNetCtl: a console with no network.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine has no network interface: libnet initialises, cellNetCtl
;;;; reports the state CELL_NET_CTL_STATE_Disconnected and never calls a
;;;; handler back, as a console with its cable out does. Checks, codes and
;;;; the place of libnet's errno (the thread's TLS system area, +0x2C) as
;;;; RPCS3's sys_net_.cpp, sys_net_.h, cellNetCtl.cpp and cellNetCtl.h read
;;;; them [RPCS3] (facts only); RPCS3 does not check libnet's
;;;; initialisation, nor does this.

(in-package :sys.ps3.lv2)

;;; ---- sys_net ----------------------------------------------------------------------------

(declaim (type (unsigned-byte 32) *net-init*))
(defparameter *net-init* 0)            ; sys_net_initialize_network_ex was called

(defhle "sys_net" "sys_net_initialize_network_ex" ((param u32))
  (setq *net-init* 1)
  cell_ok)

(defhle "sys_net" "sys_net_finalize_network" ()
  (setq *net-init* 0)
  cell_ok)

(defhle "sys_net" "_sys_net_errno_loc" ()
  (:returns u32)
  (wrap 32 (+ (- (hle-gpr cpu 13) tls-system-area tls-r13-bias) #x2C)))

;;; ---- cellNetCtl ---------------------------------------------------------------------------

(defconstant cell_net_ctl_error_not_initialized #x80130101)
(defconstant cell_net_ctl_error_not_terminated #x80130102)
(defconstant cell_net_ctl_error_invalid_addr #x80130107)
(defconstant cell_net_ctl_error_handler_max #x80130103)
(defconstant cell_net_ctl_state_disconnected 0)
(defconstant net-ctl-handler-max 4)            ; handler ids are 0..3

(declaim (type (unsigned-byte 32) *netctl-init*)
         (type (simple-array (unsigned-byte 32) (4)) *netctl-handler*))
(defparameter *netctl-init* 0)
;; the handlers' OPDs, 0 for a free id: kept, never called with no network
(defparameter *netctl-handler* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))

(defun netctl-reset ()
  (setq *netctl-init* 0)
  (dotimes (i net-ctl-handler-max) (setf (aref *netctl-handler* i) 0)))

(defun net-reset ()
  (setq *net-init* 0)
  (netctl-reset))

(defhle "cellNetCtl" "cellNetCtlInit" ()
  (cond ((= *netctl-init* 1) cell_net_ctl_error_not_terminated)
        (t (setq *netctl-init* 1) cell_ok)))

(defhle "cellNetCtl" "cellNetCtlTerm" ()
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        (t (netctl-reset) cell_ok)))

(defhle "cellNetCtl" "cellNetCtlGetState" ((state u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= state 0) cell_net_ctl_error_invalid_addr)
        (t (mem-write 32 state cell_net_ctl_state_disconnected) cell_ok)))

(defhle "cellNetCtl" "cellNetCtlAddHandler" ((handler u32) (arg u32) (hid u32))
  (cond ((= *netctl-init* 0) cell_net_ctl_error_not_initialized)
        ((= hid 0) cell_net_ctl_error_invalid_addr)
        (t (dotimes (i net-ctl-handler-max cell_net_ctl_error_handler_max)
             (when (= (aref *netctl-handler* i) 0)
               (setf (aref *netctl-handler* i) handler)
               (mem-write 32 hid i)
               (return cell_ok))))))
