;;;; sio2.lisp - tests of the IOP's SIO2 and its DMA channels 11 and 12, through their registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The test does what sio2man does (its send_td and recv_td, [PS2SDK]
;;;; sio2man.c): CTRL's resets, the queue in SEND3, the bytes by DATA_OUT or by
;;;; SIO2in's DMA, the start, then the interrupt, RECV1-3 and the answers by
;;;; DATA_IN or SIO2out's DMA. With no device on the ports every byte comes
;;;; back FFh and RECV1 says none answered; then a device of the test's own
;;;; (SIO2-DEVICE defined again) answers each byte plus one and keeps what it
;;;; was sent, to see which bytes reach it and where its answers go.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun wr (a v) (iop-io-write32 a v))
(defun rd (a) (iop-io-read32 a))
(defun slot (port tx rx &optional (dma-tx 0) (dma-rx 0))
  (logior port (ash dma-tx 4) (ash dma-rx 5) (ash tx 8) (ash rx 18)))
(defun data-in (n) (loop repeat n collect (rd #x1F808264)))
(defun iop-bytes (a n) (loop for i below n collect (ram-read8 (+ +iop-flat+ a i))))

(defun sio2-test-main ()
  (stage-reset)
  (setq *kern-log* 0)
  (iop-cpu-reset)
  ;; ---- CTRL: sio2man's #x3BC at its start; bits 0, 2 and 3 read back clear
  (wr #x1F808268 #x3BC)
  (check "CTRL #x3BC reads back #x3B0" (rd #x1F808268) #x3B0)
  ;; ---- one transfer by PIO to port 2 (a card's), nothing there
  (wr #x1F808268 (logior (rd #x1F808268) #xC))
  (wr #x1F808200 (slot 2 3 3))
  (dolist (b '(1 #x42 0)) (wr #x1F808260 b))
  (check "RECV3: 3 bytes to send" (logand (rd #x1F808274) #x1FF) 3)
  (setq *iop-istat* 0)
  (wr #x1F808268 (logior (rd #x1F808268) 1))
  (check "done: ISTAT bit 0, line 17" (list (logand (rd #x1F808280) 1) (logbitp 17 *iop-istat*)) '(1 t))
  (check "RECV1 #x1D100: none answered; RECV2 #xF" (list (rd #x1F80826C) (rd #x1F808270)) '(#x1D100 #xF))
  (check "RECV3: 3 bytes of answer, none left to send" (rd #x1F808274) #x30000)
  (check "the answer: FF FF FF" (data-in 3) '(#xFF #xFF #xFF))
  (wr #x1F808280 (rd #x1F808280))
  (check "ISTAT written back: clear" (rd #x1F808280) 0)
  ;; ---- two transfers, ports 2 and 3, nothing there
  (wr #x1F808268 (logior (rd #x1F808268) #xC))
  (wr #x1F808200 (slot 2 2 2)) (wr #x1F808204 (slot 3 1 1)) (wr #x1F808208 0)
  (dolist (b '(1 2 3)) (wr #x1F808260 b))
  (wr #x1F808268 (logior (rd #x1F808268) 1))
  (check "two, none answered: RECV1 #x3D200" (rd #x1F80826C) #x3D200)
  ;; ---- a device of the test's own on port 1: each byte plus one; it keeps what came
  (defparameter *seen* nil)
  (defun sio2-device (port n)
    (declare (type (unsigned-byte 32) port n))
    (if (= port 1)
        (progn (push (loop for k below n collect (aref *sio2-cmd* k)) *seen*)
               (dotimes (k n) (setf (aref *sio2-ans* k) (logand (+ 1 (aref *sio2-cmd* k)) #xFF)))
               1)
        (progn (dotimes (k n) (setf (aref *sio2-ans* k) #xFF)) 0)))
  (wr #x1F808268 (logior (rd #x1F808268) #xC))
  (wr #x1F808200 (slot 1 5 5)) (wr #x1F808204 0)
  (dolist (b '(7 7 7 7 7)) (wr #x1F808260 b))
  (wr #x1F808268 (logior (rd #x1F808268) 1))
  (data-in 5)
  (wr #x1F808268 (logior (rd #x1F808268) #xC))
  (wr #x1F808200 (slot 1 3 5)) (wr #x1F808204 0)
  (dolist (b '(10 20 30)) (wr #x1F808260 b))
  (wr #x1F808268 (logior (rd #x1F808268) 1))
  (check "its 3 bytes, zeros past them to the 5 it answers" (car *seen*) '(10 20 30 0 0))
  (check "RECV1 #x1100: it answered" (rd #x1F80826C) #x1100)
  (check "its answer" (data-in 5) '(11 21 31 1 1))
  ;; ---- by DMA: SIO2in's blocks one a transfer (4 words each), SIO2out's the same
  (iop-alloc 2 #x1000 #x60000)
  (dotimes (i 32) (ram-write8 (+ +iop-flat+ #x60000 i) (+ 100 i)))
  (wr #x1F808268 (logior (rd #x1F808268) #xC))
  (wr #x1F808200 (slot 1 5 5 1 1)) (wr #x1F808204 (slot 1 3 3 1 1)) (wr #x1F808208 0)
  (wr #x1F801570 (logior (rd #x1F801570) #x880000))         ; DPCR2: channels 11 and 12 enabled
  (wr #x1F801574 (ash 1 21))                                ; DICR2: channel 12's interrupt enabled
  (wr #x1F8010F4 (ash 1 23))                                ; DICR: the master enable
  (wr #x1F801540 #x60000) (wr #x1F801544 (logior 4 (ash 2 16))) (wr #x1F801548 #x01000201)
  (check "SIO2in done at once: CHCR's start clear, MADR on by 32" (list (rd #x1F801548) (rd #x1F801540))
         '(#x00000201 #x60020))
  (wr #x1F801550 #x60100) (wr #x1F801554 (logior 4 (ash 2 16))) (wr #x1F801558 #x40000200)
  (wr #x1F801558 #x41000200)
  (check "SIO2out waits for the answers" (logbitp 24 (rd #x1F801558)) t)
  (setq *iop-istat* 0 *seen* nil)
  (wr #x1F808268 (logior (rd #x1F808268) 1))
  (check "each transfer's bytes from its own block" (reverse *seen*) '((100 101 102 103 104) (116 117 118)))
  (check "each answer in its own block" (list (iop-bytes #x60100 5) (iop-bytes #x60110 3))
         '((101 102 103 104 105) (117 118 119)))
  (check "SIO2out done; its flag in DICR2, DICR's master, line 3"
         (list (logbitp 24 (rd #x1F801558)) (logbitp 29 (rd #x1F801574)) (logbitp 31 (rd #x1F8010F4))
               (logbitp 3 *iop-istat*))
         '(nil t t t))
  (wr #x1F801574 (logior (ash 1 21) (ash 1 29)))
  (check "a 1 written to the flag clears it, and DICR's master" (list (logbitp 29 (rd #x1F801574))
                                                                    (logbitp 31 (rd #x1F8010F4)))
         '(nil nil))
  nil)

(sio2-test-main)
