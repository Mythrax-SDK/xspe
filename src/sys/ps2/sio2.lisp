;;;; sio2.lisp - the IOP's SIO2, the serial port of the pads and the memory cards, at 1F808200h.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PS2TEK] "SIO2 Registers", [PS2SDK] sio2man.c and mx4sio's sio2regs.h:
;;;;   1F808200h+4*N  SEND3, a queue of 16 transfers: bits 0-1 the port, 4
;;;;                  the bytes sent from DMA (SIO2in), 5 the bytes received
;;;;                  to DMA (SIO2out), 8-16 the bytes sent, 18-26 the bytes
;;;;                  kept of the answer; the queue ends at the first 0
;;;;   1F808240h+8*P  SEND1 and SEND2 (+4), each port's timing: kept
;;;;   1F808260h      DATA_OUT: a byte to send, in the order the queue takes
;;;;                  them (PIO)
;;;;   1F808264h      DATA_IN: a byte of the answers, in order (PIO)
;;;;   1F808268h      CTRL: bit 0 starts the queue, bits 2 and 3 reset the
;;;;                  state and the FIFOs; the three read back clear (sio2man
;;;;                  writes CTRL | #xC, then CTRL | 1, from what it reads)
;;;;   1F80826Ch      RECV1: after a transfer, bit 12 idle, bits 8-11 the
;;;;                  transfers done; a transfer no device answered sets bits
;;;;                  14-15 and its bit 16+N (#x1100 a device answered,
;;;;                  #x1D100 none, as ps2tek has them)
;;;;   1F808270h      RECV2: #xF (ps2tek: "Always equal to 0xF?")
;;;;   1F808274h      RECV3: the bytes in the send FIFO, and in the answers'
;;;;                  at bit 16
;;;;   1F808278h, 1F80827Ch  kept
;;;;   1F808280h      ISTAT: bit 0 the queue done; a write clears its bits
;;;; A transfer sends its bytes to the device on its port and keeps the first
;;;; bytes of its answer: the device answers a byte for each one sent, as many
;;;; as the longer of the two counts (zeros sent past its own). Its bytes come
;;;; from the DATA_OUT FIFO, or from the next block of the SIO2in DMA (channel
;;;; 11), one block a transfer (mcman puts each transfer's bytes 144 bytes
;;;; apart, [PS2SDK] mcsio2.c); its answer goes to the DATA_IN FIFO, or to the
;;;; next block of the SIO2out DMA (channel 12). The queue runs at once when
;;;; CTRL's bit 0 is written, and its end raises the IOP's line 17. The ports:
;;;; 0 and 1 the pads, 2 and 3 the memory cards (sio2man's callers: padman's
;;;; ports 0-1, mcman's port + 2). The pads are DualShock 2s (ds2.lisp),
;;;; the cards 8 MB memory cards (mcard.lisp); with none there, every byte
;;;; comes back FFh.
;;;; Not modelled: the time a transfer takes.

(in-package :sys.ps2)

(defconstant +sio2-line+ 17)
(defconstant +sio2-fifo+ 4096)

(declaim (type (simple-array (unsigned-byte 32) (16)) *sio2-send3*)
         (type (simple-array (unsigned-byte 32) (8)) *sio2-sendp*)
         (type (simple-array (unsigned-byte 8) (4096)) *sio2-tx* *sio2-rx* *sio2-din* *sio2-dout*)
         (type (simple-array (unsigned-byte 8) (512)) *sio2-cmd* *sio2-ans*)
         (type (unsigned-byte 32) *sio2-ctrl* *sio2-recv1* *sio2-r78* *sio2-r7c* *sio2-istat* *sio2-tx-n*
               *sio2-tx-at* *sio2-rx-n* *sio2-rx-at* *sio2-din-n* *sio2-din-block* *sio2-dout-n*
               *sio2-dout-slots* *sio2-out-wait*))
(defparameter *sio2-send3* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sio2-sendp* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sio2-tx* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))   ; DATA_OUT's
(defparameter *sio2-rx* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))   ; DATA_IN's
(defparameter *sio2-din* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))  ; SIO2in's blocks
(defparameter *sio2-dout* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)) ; for SIO2out
(defparameter *sio2-cmd* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))   ; a transfer's bytes
(defparameter *sio2-ans* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))   ; and its answer
(defparameter *sio2-ctrl* 0)
(defparameter *sio2-recv1* 0)
(defparameter *sio2-r78* 0)
(defparameter *sio2-r7c* 0)
(defparameter *sio2-istat* 0)
(defparameter *sio2-tx-n* 0)              ; bytes in DATA_OUT's FIFO, the next one's place
(defparameter *sio2-tx-at* 0)
(defparameter *sio2-rx-n* 0)              ; bytes in DATA_IN's FIFO, the next one's place
(defparameter *sio2-rx-at* 0)
(defparameter *sio2-din-n* 0)             ; SIO2in's bytes, the size of its blocks
(defparameter *sio2-din-block* 0)
(defparameter *sio2-dout-n* 0)            ; the answers for SIO2out, one block each, 512 bytes apart
(defparameter *sio2-dout-slots* 0)
(defparameter *sio2-out-wait* 0)          ; 1: SIO2out started before the answers came

(defun sio2-fifos-reset ()
  (setq *sio2-tx-n* 0 *sio2-tx-at* 0 *sio2-rx-n* 0 *sio2-rx-at* 0 *sio2-din-n* 0 *sio2-dout-n* 0
        *sio2-dout-slots* 0)
  nil)

(defun sio2-reset ()
  (dotimes (i 16) (setf (aref *sio2-send3* i) 0))
  (dotimes (i 8) (setf (aref *sio2-sendp* i) 0))
  (setq *sio2-ctrl* 0 *sio2-recv1* 0 *sio2-r78* 0 *sio2-r7c* 0 *sio2-istat* 0 *sio2-din-block* 0 *sio2-out-wait* 0)
  (sio2-fifos-reset)
  (ds2-reset)
  nil)

(defun sio2-device (port n)
  "the device on PORT answers the N bytes of *SIO2-CMD* in *SIO2-ANS* -> 1, or 0 with no device there: the pads on
   ports 0 and 1 (ds2.lisp), the memory cards on 2 and 3 (mcard.lisp)"
  (declare (type (unsigned-byte 32) port n))
  (dotimes (k n) (setf (aref *sio2-ans* k) #xFF))
  (if (< port 2) (ds2-answer port n) (mc-answer (- port 2) n)))

(defun sio2-run ()
  "CTRL's bit 0: the queue's transfers, each with the device on its port; then the end's interrupt"
  (let ((slots 0) (failed 0) (din 0) (block-n 0))
    (declare (type (unsigned-byte 32) slots failed din block-n))
    (loop while (and (< slots 16) (/= (aref *sio2-send3* slots) 0)) do
      (let* ((w (aref *sio2-send3* slots)) (port (logand w 3)) (tx (ldb (byte 9 8) w)) (rx (ldb (byte 9 18) w))
             (n (max tx rx)))
        (declare (type (unsigned-byte 32) w port tx rx n))
        (dotimes (k n) (setf (aref *sio2-cmd* k) 0))
        (if (logbitp 4 w)
            (progn (dotimes (k (min tx *sio2-din-block*))
                     (when (< (+ din k) *sio2-din-n*) (setf (aref *sio2-cmd* k) (aref *sio2-din* (+ din k)))))
                   (setq din (+ din *sio2-din-block*)))
            (dotimes (k tx)
              (when (< *sio2-tx-at* *sio2-tx-n*)
                (setf (aref *sio2-cmd* k) (aref *sio2-tx* *sio2-tx-at*))
                (setq *sio2-tx-at* (+ *sio2-tx-at* 1)))))
        (when (= (sio2-device port n) 0)
          (setq failed (logior failed (ash 1 slots))))
        (if (logbitp 5 w)
            (when (< block-n 8)
              (dotimes (k rx) (setf (aref *sio2-dout* (+ (* 512 block-n) k)) (aref *sio2-ans* k)))
              (setq block-n (+ block-n 1)))
            (dotimes (k rx)
              (when (< *sio2-rx-n* +sio2-fifo+)
                (setf (aref *sio2-rx* *sio2-rx-n*) (aref *sio2-ans* k))
                (setq *sio2-rx-n* (+ *sio2-rx-n* 1)))))
        (setq slots (+ slots 1))))
    (setq *sio2-dout-slots* block-n
          *sio2-recv1* (logior #x1000 (ash (min slots 15) 8) (if (= failed 0) 0 (logior #xC000 (ash failed 16))))
          *sio2-istat* (logior *sio2-istat* 1))
    (when (= *sio2-out-wait* 1) (sio2-dma-out))
    (iop-intc-raise +sio2-line+))
  nil)

;;; ---- the DMA channels 11 (SIO2in) and 12 (SIO2out) ------------------------------------------

(defun sio2-dma-in ()
  "SIO2in started: its BCR's blocks (size words each) from IOP memory at MADR, one transfer's bytes a block"
  (let* ((madr (logand (aref *iop-dma* 48) #x1FFFFF)) (bcr (aref *iop-dma* 49))
         (size (* 4 (logand bcr #xFFFF))) (count (ash bcr -16)) (n (min +sio2-fifo+ (* size count))))
    (declare (type (unsigned-byte 32) madr bcr size count n))
    (dotimes (k n) (setf (aref *sio2-din* k) (ram-read8 (iop-flat (+ madr k)))))
    (setq *sio2-din-n* n *sio2-din-block* size)
    (setf (aref *iop-dma* 48) (+ madr n))
    (iop-dma-done 11))
  nil)

(defun sio2-dma-out ()
  "SIO2out started, or the answers came after it started: each DMA transfer's answer to its block at MADR"
  (if (= *sio2-dout-slots* 0)
      (setq *sio2-out-wait* 1)
      (let* ((madr (logand (aref *iop-dma* 52) #x1FFFFF)) (bcr (aref *iop-dma* 53))
             (size (* 4 (logand bcr #xFFFF))) (count (min (ash bcr -16) *sio2-dout-slots*)))
        (declare (type (unsigned-byte 32) madr bcr size count))
        (dotimes (b count)
          (dotimes (k (min size 512))
            (ram-write8 (iop-flat (+ madr (* b size) k)) (aref *sio2-dout* (+ (* 512 b) k)))))
        (setq *sio2-out-wait* 0 *sio2-dout-slots* 0)
        (setf (aref *iop-dma* 52) (+ madr (* size (ash bcr -16))))
        (iop-dma-done 12)))
  nil)

;;; ---- the registers ------------------------------------------------------------------------------

(defun sio2-read32 (p)
  (declare (type (unsigned-byte 32) p))
  (cond ((< p #x1F808240) (aref *sio2-send3* (ash (- p #x1F808200) -2)))
        ((< p #x1F808260) (aref *sio2-sendp* (ash (- p #x1F808240) -2)))
        (t (case p
             (#x1F808264 (if (< *sio2-rx-at* *sio2-rx-n*)
                             (let ((b (aref *sio2-rx* *sio2-rx-at*))) (setq *sio2-rx-at* (+ *sio2-rx-at* 1)) b)
                             0))
             (#x1F808268 *sio2-ctrl*)
             (#x1F80826C *sio2-recv1*)
             (#x1F808270 #xF)
             (#x1F808274 (wrap 32 (logior (- *sio2-tx-n* *sio2-tx-at*) (ash (- *sio2-rx-n* *sio2-rx-at*) 16))))
             (#x1F808278 *sio2-r78*)
             (#x1F80827C *sio2-r7c*)
             (#x1F808280 *sio2-istat*)
             (t 0)))))

(defun sio2-write32 (p v)
  (declare (type (unsigned-byte 32) p v))
  (cond ((< p #x1F808240) (setf (aref *sio2-send3* (ash (- p #x1F808200) -2)) v))
        ((< p #x1F808260) (setf (aref *sio2-sendp* (ash (- p #x1F808240) -2)) v))
        (t (case p
             (#x1F808260 (when (< *sio2-tx-n* +sio2-fifo+)
                           (setf (aref *sio2-tx* *sio2-tx-n*) (logand v #xFF))
                           (setq *sio2-tx-n* (+ *sio2-tx-n* 1))))
             (#x1F808268 (setq *sio2-ctrl* (logand v (lognot #xD)))
                         (unless (= (logand v #xC) 0) (sio2-fifos-reset))
                         (when (logbitp 0 v) (sio2-run)))
             (#x1F808278 (setq *sio2-r78* v))
             (#x1F80827C (setq *sio2-r7c* v))
             (#x1F808280 (setq *sio2-istat* (logand *sio2-istat* (lognot v))))
             (t nil))))
  nil)
