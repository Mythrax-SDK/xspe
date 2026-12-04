;;;; ds2.lisp - the DualShock 2 on the SIO2's pad ports (0 and 1).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PS2TEK] "SIO2 Controller Commands": a transfer to a pad starts with
;;;; 01h (the controller's byte), its command and 00h; the pad answers FFh,
;;;; its mode byte, 5Ah, then the command's bytes, one for each byte sent. The
;;;; mode byte's high nibble is the mode (4 digital, 7 analog, F config), its
;;;; low one the 16-bit words of data that follow: 41h digital, 73h analog,
;;;; 79h analog with the buttons' pressures (a DualShock 2), F3h in config
;;;; mode, which every command but 42h and 43h answers with. The commands:
;;;;   42h  the data: the buttons, active low, the first byte bits 0-7 of
;;;;        the switch halfword ([PSXSPX] "Controllers"); with analog, the
;;;;        sticks (right x, right y, left x, left y, 80h centred); with 79h,
;;;;        the pressures of right, left, up, down, triangle, circle, cross,
;;;;        square, L1, R1, L2, R2 (FFh pressed: the host gives no pressure)
;;;;   43h  config mode on (its byte 1) or off (0); outside config mode it
;;;;        answers the data as 42h does, without the pressures
;;;;   44h  the mode: its byte 1 analog, 0 digital (the lock byte kept)
;;;;   45h  the model: 03h (a DualShock 2), 02h, analog, 02h, 01h, 00h
;;;;   46h, 47h, 4Ch  the constants ps2tek gives
;;;;   4Dh  the rumble's bytes: the old ones answered (FFh after reset), the
;;;;        new ones kept
;;;;   4Fh  the poll mask: the pressures on (79h); answers 00h x5, 5Ah
;;;;   41h  the poll mask: zeros in digital mode, else its 3 bytes, 0, 0, 5Ah
;;;;   40h  00h, 00h, 02h, 00h, 00h, 5Ah ([PLAY] Iop_Sio2.cpp)
;;;; The buttons and sticks are the host's (src/lib's host-pad-state and
;;;; host-pad-axes, the same as the PS1's pads); a port the host has no pad on
;;;; answers nothing. A pad starts in digital mode. Bytes past what a command
;;;; answers come back FFh, as from no device.

(in-package :sys.ps2)

(declaim (type (simple-array (unsigned-byte 32) (2)) *ds2-mode* *ds2-config* *ds2-mask*)
         (type (simple-array (unsigned-byte 8) (12)) *ds2-rumble*))
(defparameter *ds2-mode* (make-array 2 :element-type '(unsigned-byte 32) :initial-element #x41))
(defparameter *ds2-config* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ds2-mask* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))   ; 41h's 3 bytes
(defparameter *ds2-rumble* (make-array 12 :element-type '(unsigned-byte 8) :initial-element #xFF))  ; 6 a pad

(defun ds2-reset ()
  (dotimes (p 2) (setf (aref *ds2-mode* p) #x41 (aref *ds2-config* p) 0 (aref *ds2-mask* p) 0))
  (dotimes (i 12) (setf (aref *ds2-rumble* i) #xFF))
  nil)

(defun ds2-put (k v)
  "byte K of the answer, when the transfer has room for it"
  (declare (type (unsigned-byte 32) k v))
  (when (< k 512) (setf (aref *sio2-ans* k) (logand v #xFF)))
  nil)

(defun ds2-data (port pressures)
  "42h's data from byte 3: the buttons, then the sticks in analog modes, then the pressures with PRESSURES 1"
  (declare (type (unsigned-byte 32) port pressures))
  (let* ((st (host-pad-state port)) (b (ldb (byte 16 0) st)) (axes (host-pad-axes port))
         (mode (aref *ds2-mode* port)))
    (declare (type (unsigned-byte 64) st) (type (unsigned-byte 32) b axes mode))
    (ds2-put 3 (logxor #xFF (ldb (byte 8 0) b)))
    (ds2-put 4 (logxor #xFF (ldb (byte 8 8) b)))
    (unless (= mode #x41)
      (dotimes (k 4) (ds2-put (+ 5 k) (ldb (byte 8 (- 24 (* 8 k))) axes)))
      (when (and (= pressures 1) (= mode #x79))
        ;; right, left, up, down (the halfword's bits 5, 7, 4, 6), then triangle, circle, cross, square (12-15),
        ;; L1, R1 (10, 11), L2, R2 (8, 9)
        (dotimes (k 12)
          (let ((bit (case k (0 5) (1 7) (2 4) (3 6) (4 12) (5 13) (6 14) (7 15) (8 10) (9 11) (10 8) (t 9))))
            (ds2-put (+ 9 k) (if (logbitp bit b) #xFF 0)))))))
  nil)

(defun ds2-answer (port n)
  "the pad on PORT (0 or 1) answers the N bytes of *SIO2-CMD* in *SIO2-ANS* (already FFh) -> 1, or 0 with no pad
   there or a transfer that is not a controller's"
  (declare (type (unsigned-byte 32) port n))
  (if (or (< n 3) (not (logbitp 32 (host-pad-state port))) (/= (aref *sio2-cmd* 0) 1))
      0
      (let ((cmd (aref *sio2-cmd* 1)) (a3 (aref *sio2-cmd* 3)) (config (aref *ds2-config* port)))
        (declare (type (unsigned-byte 32) cmd a3 config))
        (ds2-put 0 #xFF)
        (ds2-put 1 (if (or (= config 1) (and (/= cmd #x42) (/= cmd #x43))) #xF3 (aref *ds2-mode* port)))
        (ds2-put 2 #x5A)
        (ds2-command port cmd a3 config)
        1)))

(defun ds2-bytes (b3 b4 b5 b6 b7 b8)
  "a command's six bytes after the header"
  (declare (type (unsigned-byte 32) b3 b4 b5 b6 b7 b8))
  (ds2-put 3 b3) (ds2-put 4 b4) (ds2-put 5 b5) (ds2-put 6 b6) (ds2-put 7 b7) (ds2-put 8 b8)
  nil)

(defun ds2-command (port cmd a3 config)
  "the command CMD's bytes, and what it changes on the pad"
  (declare (type (unsigned-byte 32) port cmd a3 config))
  (let ((m (aref *ds2-mask* port)))
    (case cmd
      (#x40 (ds2-bytes 0 0 2 0 0 #x5A))
      (#x41 (if (= (aref *ds2-mode* port) #x41)
                (ds2-bytes 0 0 0 0 0 0)
                (ds2-bytes (ldb (byte 8 0) m) (ldb (byte 8 8) m) (ldb (byte 8 16) m) 0 0 #x5A)))
      (#x42 (ds2-data port 1))
      (#x43 (if (= config 1) (ds2-bytes 0 0 0 0 0 0) (ds2-data port 0))
            (setf (aref *ds2-config* port) (if (= a3 1) 1 0)))
      (#x44 (ds2-bytes 0 0 0 0 0 0)
            (setf (aref *ds2-mode* port) (if (= a3 1) #x73 #x41)))
      (#x45 (ds2-bytes 3 2 (if (= (aref *ds2-mode* port) #x41) 0 1) 2 1 0))
      (#x46 (if (= a3 0) (ds2-bytes 0 0 1 2 0 #x0A) (ds2-bytes 0 0 1 1 1 #x14)))
      (#x47 (ds2-bytes 0 0 2 0 1 0))
      (#x4C (if (= a3 0) (ds2-bytes 0 0 0 4 0 0) (ds2-bytes 0 0 0 7 0 0)))
      (#x4D (dotimes (k 6)
              (ds2-put (+ 3 k) (aref *ds2-rumble* (+ (* 6 port) k)))
              (setf (aref *ds2-rumble* (+ (* 6 port) k)) (aref *sio2-cmd* (+ 3 k)))))
      (#x4F (ds2-bytes 0 0 0 0 0 #x5A)
            (setf (aref *ds2-mask* port) (logior a3 (ash (aref *sio2-cmd* 4) 8) (ash (aref *sio2-cmd* 5) 16))
                  (aref *ds2-mode* port) #x79))
      (t nil)))
  nil)
