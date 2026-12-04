;;;; mcard.lisp - tests of the memory cards on the SIO2's card ports, through the SIO2's registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each transfer is one queue entry by PIO to port 2 (the card in slot 0),
;;;; its answer read back by DATA_IN. First no card (no --cards), then one
;;;; made erased (the evaluator's file functions open no file): the probe,
;;;; the terminators, the card's size, a sector written and read with their
;;;; xors, a write that only clears bits, a block's erase and not the others',
;;;; F3h and F0h, and a pad's byte on the card's port.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun xfer (port bytes n)
  "one transfer of N bytes to PORT, BYTES first and zeros after -> the answer's bytes and RECV1"
  (iop-io-write32 #x1F808268 (logior (iop-io-read32 #x1F808268) #xC))
  (iop-io-write32 #x1F808200 (logior port (ash n 8) (ash n 18)))
  (iop-io-write32 #x1F808204 0)
  (dotimes (k n) (iop-io-write32 #x1F808260 (if (< k (length bytes)) (nth k bytes) 0)))
  (iop-io-write32 #x1F808268 (logior (iop-io-read32 #x1F808268) 1))
  (list (loop repeat n collect (iop-io-read32 #x1F808264)) (iop-io-read32 #x1F80826C)))

(defun mc (bytes n) (first (xfer 2 bytes n)))
(defun sector (cmd s) (mc (list #x81 cmd (ldb (byte 8 0) s) (ldb (byte 8 8) s) 0 0 (ldb (byte 8 0) s) 0 0) 9))
(defun write-bytes (data) (mc (append (list #x81 #x42 (length data)) data) (+ 6 (length data))))
(defun read-bytes (n) (mc (list #x81 #x43 n) (+ 6 n)))

(defun mcard-main ()
  (stage-reset)
  (setq *kern-log* 0)
  (iop-cpu-reset)
  (iop-io-write32 #x1F808268 #x3BC)
  (mc-reset)
  (check "no card: FF, RECV1 #x1D100" (xfer 2 '(#x81 #x11) 4) '((#xFF #xFF #xFF #xFF) #x1D100))
  (mc-open 0)
  (check "11h probe: 00 00 2B 55, RECV1 #x1100" (xfer 2 '(#x81 #x11) 4) '((0 0 #x2B #x55) #x1100))
  (check "28h: 2B, the terminator twice" (mc '(#x81 #x28) 5) '(0 0 #x2B #x55 #x55))
  (check "27h 5A: 00 2B 5A" (mc '(#x81 #x27 #x5A) 5) '(0 0 0 #x2B #x5A))
  (check "28h then: 5A" (mc '(#x81 #x28) 5) '(0 0 #x2B #x5A #x5A))
  (check "26h: 512, 16, 16384, their xor 52, the terminator" (mc '(#x81 #x26) 13)
         '(0 0 #x2B 0 2 16 0 0 #x40 0 0 #x52 #x5A))
  (check "22h sector 3: 2B 5A at its end" (sector #x22 3) '(0 0 0 0 0 0 0 #x2B #x5A))
  (check "42h AA BB CC DE: zeros, their xor 03, 5A" (write-bytes '(#xAA #xBB #xCC #xDE)) '(0 0 0 #x2B 0 0 0 0 3 #x5A))
  (sector #x23 3)
  (check "23h, 43h 4: the bytes, their xor" (read-bytes 4) '(0 0 0 #x2B #xAA #xBB #xCC #xDE 3 #x5A))
  (check "the 16 spare bytes after the sector's 512 are FF" (progn (sector #x23 3) (read-bytes 4) (nth 4 (read-bytes 1))) #xFF)
  (sector #x22 3) (write-bytes '(#x0F))
  (sector #x23 3)
  (check "a write only clears bits: AA and 0F, 0A" (nth 4 (read-bytes 1)) #x0A)
  (sector #x22 17) (write-bytes '(#x12))
  (check "82h through sector 20: 2B 5A" (progn (sector #x21 20) (mc '(#x81 #x82) 4)) '(0 0 #x2B #x5A))
  (check "sector 17 (its block) erased, sector 3 not"
         (list (progn (sector #x23 17) (nth 4 (read-bytes 1))) (progn (sector #x23 3) (nth 4 (read-bytes 1)))) '(#xFF #x0A))
  (check "F3h: the terminator back to 55" (mc '(#x81 #xF3) 5) '(0 0 0 #x2B #x55))
  (check "F0h 01 with 8 bytes: zeros, their xor, the terminator" (mc '(#x81 #xF0 1 1 2 4 8 16 32 64 128) 14)
         '(0 0 0 #x2B 0 0 0 0 0 0 0 0 #xFF #x55))
  (check "a pad's byte on the card's port: no answer" (xfer 2 '(1 #x42) 5) '((#xFF #xFF #xFF #xFF #xFF) #x1D100))
  nil)

(mcard-main)
