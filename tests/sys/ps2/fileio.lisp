;;;; fileio.lisp - tests of the HLE FILEIO's writes: the TTY's descriptors print, a disc file takes none.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; FILEIO's old protocol (iop.lisp's IOP-FILEIO) called as the EE's
;;;; library calls it, its arguments and its answer in RAM: a write to
;;;; descriptor 1 and to 2 prints its bytes as they are and answers their
;;;; count, as a console's TTY does; tty: opens a descriptor of its own whose
;;;; writes print too and whose reads give nothing; a write to a descriptor
;;;; no file has answers -9 (EBADF), one to a disc file -5 (EIO).

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defconstant +args+ #x50000)
(defconstant +ret+ #x51000)
(defconstant +text+ #x52000)

(defun put-text (a s) (dotimes (i (length s)) (ram-write8 (+ a i) (char-code (char s i)))) (ram-write8 (+ a (length s)) 0))

(defun fio (fn &rest words)
  "FILEIO's function FN with the argument WORDS -> its answer's first word, signed"
  (loop for w in words for i from 0 do (ram-write32 (+ +args+ (* 4 i)) (ldb (byte 32 0) w)))
  (ram-write32 +ret+ #xEEEEEEEE)
  (iop-fileio fn +args+ +ret+ 4)
  (let ((v (ram-read32 +ret+))) (if (logbitp 31 v) (- v #x100000000) v)))

(defun fileio-main ()
  (stage-reset)
  (setq *kern-log* 0)
  (dotimes (i 32) (setf (aref *fd-used* i) 0))
  (put-text +text+ (format nil "-- TEST END~%"))
  (check "a write to descriptor 1: its 12 bytes printed above, 12 answered" (fio 3 1 +text+ 12) 12)
  (put-text +text+ (format nil "to stderr~%"))
  (check "to descriptor 2: printed, 10" (fio 3 2 +text+ 10) 10)
  (check "nothing to write: 0" (fio 3 1 +text+ 0) 0)
  (put-text (+ +args+ 4) "tty:")
  (let ((fd (fio 0 0)))
    (check "tty: opens a descriptor of its own" (and (>= fd 3) (< fd 32)) t)
    (put-text +text+ (format nil "through tty:~%"))
    (check "its write printed, 13" (fio 3 fd +text+ 13) 13)
    (check "its read gives nothing" (fio 2 fd +text+ 8) 0)
    (check "closed: then a write to it is EBADF" (list (fio 1 fd) (fio 3 fd +text+ 4)) '(0 -9)))
  (setf (aref *fd-used* 5) 1)
  (check "a disc file takes no write: EIO" (fio 3 5 +text+ 4) -5)
  nil)

(fileio-main)
