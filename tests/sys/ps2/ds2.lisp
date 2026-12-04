;;;; ds2.lisp - tests of the DualShock 2 on the SIO2's pad ports, through the SIO2's registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each transfer is one queue entry by PIO, as padman's are: its bytes by
;;;; DATA_OUT, its answer by DATA_IN after the start. The host's pad is the
;;;; test's own (host-pad-state and host-pad-axes defined again): port 0 a
;;;; pad, port 1 none. The answers are [PS2TEK]'s "SIO2 Controller
;;;; Commands": the header (FFh, the mode, 5Ah), the data in each mode, config
;;;; mode and its commands, the rumble's bytes, and nothing from an empty port
;;;; or for a byte that is not a controller's.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defparameter *buttons* 0)
(defparameter *axes* #x80808080)
(defun host-pad-state (port) (if (= port 0) (logior (ash 1 32) *buttons*) 0))
(defun host-pad-axes (port) (declare (ignore port)) *axes*)

(defun xfer (port bytes rx)
  "one transfer to PORT of BYTES, RX bytes kept -> the answer's bytes and RECV1"
  (iop-io-write32 #x1F808268 (logior (iop-io-read32 #x1F808268) #xC))
  (iop-io-write32 #x1F808200 (logior port (ash (length bytes) 8) (ash rx 18)))
  (iop-io-write32 #x1F808204 0)
  (dolist (b bytes) (iop-io-write32 #x1F808260 b))
  (iop-io-write32 #x1F808268 (logior (iop-io-read32 #x1F808268) 1))
  (list (loop repeat rx collect (iop-io-read32 #x1F808264)) (iop-io-read32 #x1F80826C)))

(defun pad (bytes &optional (rx (length bytes))) (first (xfer 0 bytes rx)))

(defun ds2-main ()
  (stage-reset)
  (setq *kern-log* 0)
  (iop-cpu-reset)
  (iop-io-write32 #x1F808268 #x3BC)
  ;; ---- digital, at power on
  (check "42h, nothing pressed: FF 41 5A, the buttons FF FF; RECV1 #x1100"
         (xfer 0 '(1 #x42 0 0 0) 5) '((#xFF #x41 #x5A #xFF #xFF) #x1100))
  (setq *buttons* (logior (ash 1 4) (ash 1 14)))       ; up, cross
  (check "up and cross pressed: EF BF (active low)" (pad '(1 #x42 0 0 0)) '(#xFF #x41 #x5A #xEF #xBF))
  (check "digital, 9 kept: FF past its data" (pad '(1 #x42 0 0 0 0 0 0 0)) '(#xFF #x41 #x5A #xEF #xBF #xFF #xFF #xFF #xFF))
  ;; ---- config mode and its commands
  (check "43h 1 outside config: the data, then config" (pad '(1 #x43 0 1 0)) '(#xFF #x41 #x5A #xEF #xBF))
  (check "45h: F3, the model 03 02, digital 00, 02 01 00"
         (pad '(1 #x45 0 #x5A #x5A #x5A #x5A #x5A #x5A)) '(#xFF #xF3 #x5A 3 2 0 2 1 0))
  (check "44h 1 3: analog, locked; zeros" (pad '(1 #x44 0 1 3 0 0 0 0)) '(#xFF #xF3 #x5A 0 0 0 0 0 0))
  (check "45h now analog" (nth 5 (pad '(1 #x45 0 #x5A #x5A #x5A #x5A #x5A #x5A))) 1)
  (check "46h 0, 46h 1, 47h, 4Ch 0, 4Ch 1: ps2tek's constants"
         (list (nthcdr 3 (pad '(1 #x46 0 0 #x5A #x5A #x5A #x5A #x5A))) (nthcdr 3 (pad '(1 #x46 0 1 #x5A #x5A #x5A #x5A #x5A)))
               (nthcdr 3 (pad '(1 #x47 0 0 #x5A #x5A #x5A #x5A #x5A))) (nthcdr 3 (pad '(1 #x4C 0 0 #x5A #x5A #x5A #x5A #x5A)))
               (nthcdr 3 (pad '(1 #x4C 0 1 #x5A #x5A #x5A #x5A #x5A))))
         '((0 0 1 2 0 #x0A) (0 0 1 1 1 #x14) (0 0 2 0 1 0) (0 0 0 4 0 0) (0 0 0 7 0 0)))
  (check "4Dh: the old rumble bytes (FF), then the ones it was given"
         (list (nthcdr 3 (pad '(1 #x4D 0 0 1 #xFF #xFF #xFF #xFF))) (nthcdr 3 (pad '(1 #x4D 0 0 1 #xFF #xFF #xFF #xFF))))
         '((#xFF #xFF #xFF #xFF #xFF #xFF) (0 1 #xFF #xFF #xFF #xFF)))
  (check "4Fh FF FF 03: the pressures on; 00 x5 5A" (pad '(1 #x4F 0 #xFF #xFF 3 0 0 0)) '(#xFF #xF3 #x5A 0 0 0 0 0 #x5A))
  (check "41h: its mask, 0 0 5A" (nthcdr 3 (pad '(1 #x41 0 #x5A #x5A #x5A #x5A #x5A #x5A))) '(#xFF #xFF 3 0 0 #x5A))
  (check "43h 0 in config: zeros, then out" (pad '(1 #x43 0 0 0 0 0 0 0)) '(#xFF #xF3 #x5A 0 0 0 0 0 0))
  ;; ---- the data with the sticks and the pressures (79h)
  (setq *axes* #x10203040)
  (check "42h in 79h: buttons, sticks RX RY LX LY, pressures (up and cross FF)"
         (pad (list* 1 #x42 0 (loop repeat 18 collect 0)))
         '(#xFF #x79 #x5A #xEF #xBF #x10 #x20 #x30 #x40 0 0 #xFF 0 0 0 #xFF 0 0 0 0 0))
  ;; ---- no pad, not a controller's byte
  (check "port 1, no pad: FF, RECV1 #x1D100" (xfer 1 '(1 #x42 0 0 0) 5) '((#xFF #xFF #xFF #xFF #xFF) #x1D100))
  (check "a card's byte (81h) to the pad: no answer" (xfer 0 '(#x81 #x11 0) 3) '((#xFF #xFF #xFF) #x1D100))
  nil)

(ds2-main)
