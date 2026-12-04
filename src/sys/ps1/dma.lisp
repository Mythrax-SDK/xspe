;;;; dma.lisp - the DMA controller: seven channels between RAM and the devices, at 1F801080h.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "DMA Channels": channel n has MADR (1F801080h + 10h n), BCR and
;;;; CHCR; DPCR (1F8010F0h, a master enable bit per channel, bit 4n+3) and
;;;; DICR (1F8010F4h) are shared. Channels: 0 MDEC in, 1 MDEC out, 2 GPU,
;;;; 3 CD-ROM, 4 SPU, 5 PIO, 6 OTC (the GPU's ordering table, cleared
;;;; backwards). A transfer starts when CHCR.24 is set (SyncMode 0 also
;;;; needs bit 28, which then clears), with its channel enabled in DPCR:
;;;; SyncMode 0 moves BCR words (0 = 10000h), 1 BS x BA words in blocks, 2
;;;; a linked list (a node's header: the next node in bits 0-23, its word
;;;; count in 24-31; the end marker has bit 23 set).
;;;;
;;;; Here a transfer moves its words at once (the devices are always ready:
;;;; no DREQ is modelled), and completes after one cycle per word (at least
;;;; *DMA-MIN-CYCLES*): then CHCR.24 clears and, when DICR enables it
;;;; (bits 16+n and 23), flag 24+n sets; DICR.31 = bit 15 OR (bit 23 AND
;;;; flags), and its 0-to-1 transition raises IRQ3. MADR ends as the
;;;; manual says: unchanged in SyncMode 0, past the data in 1, the end
;;;; marker in 2.
;;;;
;;;; Who waits for the completion ("CPU Operation during DMA"): "Any read
;;;; access from RAM or I/O registers ... will stall the CPU until the DMA
;;;; is finished", and "the CPU operation resumes during periods when DMA
;;;; gets interrupted (ie. after SyncMode 1 blocks, after SyncMode 2 list
;;;; entries) (or in SyncMode 0 with Chopping enabled)". So a burst
;;;; (SyncMode 0 without chopping, CHCR.8) has no such period: the CPU's
;;;; next fetch from RAM waits for its end, the machine's clock is moved
;;;; on by the transfer's cycles when it starts, and the transfer is
;;;; complete before the next instruction. A console reads CHCR 00000002h
;;;; in the instruction after it started an OTC transfer of 8000h words
;;;; ([PS1TESTS] dma/otc-test, testOtcControlBitsAfterTransfer). The
;;;; instructions that a console can run from its cache during a burst
;;;; are not described (the machine has no instruction cache). The other
;;;; transfers complete at an event, with the CPU running: their periods
;;;; are not described either.

(in-package :sys.ps1)

(declaim (type (simple-array (unsigned-byte 32) (7)) *dma-madr* *dma-bcr* *dma-chcr*)
         (type (simple-array (unsigned-byte 64) (7)) *dma-done-at*)
         (type u32 *dpcr* *dicr* *dma-min-cycles*))
(defparameter *dma-madr* (make-array 7 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *dma-bcr* (make-array 7 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *dma-chcr* (make-array 7 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *dma-done-at* (make-array 7 :element-type '(unsigned-byte 64) :initial-element #xFFFFFFFFFFFFFFFF))
(defparameter *dpcr* #x07654321)
(defparameter *dicr* 0)
(defparameter *dma-min-cycles* 64)

;; the devices' ends of the channels (defined in their files)
(declaim (notinline cdrom-dma-read mdec-dma-write mdec-dma-read spu-dma-write spu-dma-read))
(defun cdrom-dma-read () 0)            ; a word of the CD-ROM's data FIFO
(defun mdec-dma-write (w) (declare (type u32 w) (ignore w)) nil)
(defun mdec-dma-read () 0)
(defun spu-dma-write (w) (declare (type u32 w) (ignore w)) nil)
(defun spu-dma-read () 0)

(defun dicr-master ()
  (let ((d *dicr*))
    (if (or (logbitp 15 d) (and (logbitp 23 d) (/= (logand d #x7F000000) 0))) 1 0)))

(defun dicr-write (v)
  (declare (type u32 v))
  (let ((old (dicr-master)))
    (setq *dicr* (logand (logior (logand v #x00FF807F)
                                 (logand *dicr* (logand (lognot v) #x7F000000)))
                         #x7FFFFFFF))
    (setq *dicr* (logior *dicr* (ash (dicr-master) 31)))
    (when (and (= old 0) (= (dicr-master) 1)) (irq-raise +irq-dma+)))
  nil)

(defun dma-finish (ch)
  "channel CH's transfer completes"
  (declare (type u8 ch))
  (setf (aref *dma-chcr* ch) (logand (aref *dma-chcr* ch) (lognot #x11000000)))
  (when (and (logbitp (+ 16 ch) *dicr*) (logbitp 23 *dicr*))
    (let ((old (dicr-master)))
      (setq *dicr* (logior *dicr* (ash 1 (+ 24 ch))))
      (setq *dicr* (logior (logand *dicr* #x7FFFFFFF) (ash (dicr-master) 31)))
      (when (and (= old 0) (= (dicr-master) 1)) (irq-raise +irq-dma+))))
  nil)

(declaim (type u32 *dma-retry*))
(defparameter *dma-retry* 0)            ; channels whose device became ready: tried again at the event

(defun dma-schedule ()
  (let ((m (if (= *dma-retry* 0) ev-never *now*)))
    (declare (type u64 m))
    (dotimes (ch 7) (setq m (min m (aref *dma-done-at* ch))))
    (sched-at ev-dma m))
  nil)

(defun dma-retry (ch)
  "channel CH's device can now serve a transfer that waited (the MDEC's output)"
  (declare (type u8 ch))
  (setq *dma-retry* (logior *dma-retry* (ash 1 ch)))
  (dma-schedule))

(defun dma-event ()
  (dotimes (ch 7)
    (when (<= (aref *dma-done-at* ch) *now*)
      (setf (aref *dma-done-at* ch) ev-never)
      (dma-finish ch)))
  (let ((r *dma-retry*))
    (setq *dma-retry* 0)
    (dotimes (ch 7)
      (when (logbitp ch r) (dma-kick ch))))
  (dma-schedule))

(defmacro ram-word (a) `(ram-read32 (logand ,a #x1FFFFC)))

(defun dma-device-write (ch w)
  "word W from RAM to channel CH's device"
  (declare (type u8 ch) (type u32 w))
  (case ch
    (0 (mdec-dma-write w))
    (2 (host-ps1-gpu-record 0 w) (gp0-write *gpu* w))
    (4 (spu-dma-write w))
    (t nil))
  nil)

(defun dma-device-read (ch)
  "a word from channel CH's device to RAM"
  (declare (type u8 ch))
  (case ch
    (1 (mdec-dma-read))
    (2 (gpu-read *gpu*))
    (3 (cdrom-dma-read))
    (4 (spu-dma-read))
    (t 0)))

(defun dma-run (ch)
  "channel CH's transfer, all of it -> the words moved"
  (declare (type u8 ch))
  (let* ((chcr (aref *dma-chcr* ch)) (to-dev (logbitp 0 chcr))
         (step (if (logbitp 1 chcr) -4 4)) (sync (bit-field chcr 9 2))
         (addr (logand (aref *dma-madr* ch) #xFFFFFC)) (bcr (aref *dma-bcr* ch)) (moved 0))
    (declare (type u32 addr) (type u64 moved) (type s32 step))
    (if (= sync 2)
        ;; a linked list: nodes until the end marker (bit 23 of the next pointer)
        (let ((guard 0))
          (declare (type u32 guard))
          (loop
            (let* ((hdr (ram-word addr)) (n (ash hdr -24)))
              (dotimes (k n)
                (dma-device-write ch (ram-word (+ addr 4 (* 4 k)))))
              (setq moved (+ moved n 1) guard (+ guard 1))
              (when (or (logbitp 23 hdr) (> guard #x100000))
                (setf (aref *dma-madr* ch) (logand hdr #xFFFFFF))
                (return))
              (setq addr (logand hdr #x1FFFFC)))))
        (let ((words (if (= sync 0)
                         (if (= (logand bcr #xFFFF) 0) #x10000 (logand bcr #xFFFF))
                         (* (if (= (logand bcr #xFFFF) 0) #x10000 (logand bcr #xFFFF))
                            (if (= (ash bcr -16) 0) #x10000 (ash bcr -16))))))
          (declare (type u32 words))
          (if (= ch 6)
              ;; OTC: each entry links to the one before it; the last holds the end marker
              (dotimes (k words)
                (ram-write32 (logand addr #x1FFFFC) (if (= k (- words 1)) #xFFFFFF (logand (- addr 4) #xFFFFFF)))
                (setq addr (wrap 24 (- addr 4))))
              (dotimes (k words)
                (if to-dev
                    (dma-device-write ch (ram-word addr))
                    (ram-write32 (logand addr #x1FFFFC) (dma-device-read ch)))
                (setq addr (wrap 24 (+ addr step)))))
          (setq moved words)
          (when (= sync 1)
            (setf (aref *dma-madr* ch) addr (aref *dma-bcr* ch) (logand bcr #xFFFF)))))
    moved))

(declaim (notinline mdec-dma-ready))
(defun mdec-dma-ready (words) (declare (type u32 words) (ignore words)) t)   ; mdec.lisp

(defun dma-words (ch)
  "the words channel CH's block transfer moves"
  (declare (type u8 ch))
  (let ((bcr (aref *dma-bcr* ch)))
    (* (if (= (logand bcr #xFFFF) 0) #x10000 (logand bcr #xFFFF))
       (if (= (bit-field (aref *dma-chcr* ch) 9 2) 0) 1 (if (= (ash bcr -16) 0) #x10000 (ash bcr -16))))))

(defun dma-start-p (ch)
  "channel CH's transfer can start: enabled, started, and its device asks
   for it (MDEC out: its FIFO holds the whole transfer)"
  (declare (type u8 ch))
  (let ((c (aref *dma-chcr* ch)))
    (and (logbitp (+ 3 (* 4 ch)) *dpcr*) (logbitp 24 c)
         (or (/= (bit-field c 9 2) 0) (logbitp 28 c))
         (= (aref *dma-done-at* ch) ev-never)
         (or (/= ch 1) (mdec-dma-ready (dma-words 1))))))

(defun dma-burst-p (ch)
  "channel CH's transfer is a burst that nothing interrupts: SyncMode 0 without chopping (CHCR.8)"
  (declare (type u8 ch))
  (let ((c (aref *dma-chcr* ch)))
    (and (= (bit-field c 9 2) 0) (not (logbitp 8 c)))))

(defun dma-kick (ch)
  "start channel CH's transfer if it is due. The CPU waits for the end of a burst: the clock moves on by its
   cycles, and it completes here. Another transfer completes at its event"
  (declare (type u8 ch))
  (when (dma-start-p ch)
    (setf (aref *dma-chcr* ch) (logand (aref *dma-chcr* ch) (lognot #x10000000)))
    (let* ((burst (dma-burst-p ch)) (n (dma-run ch)) (cycles (max *dma-min-cycles* n)))
      (declare (type u64 n cycles))
      (if burst
          (progn
            (setq *now* (+ *now* cycles))
            (dma-finish ch))
          (progn
            (setf (aref *dma-done-at* ch) (+ *now* cycles))
            (dma-schedule)))))
  nil)

(defun dma-read (a)
  "the register at A (1F801080h-1F8010FFh)"
  (declare (type u32 a))
  (let ((ch (logand (ash a -4) 7)) (r (logand a 15)))
    (if (= ch 7)
        (case r (0 *dpcr*) (4 *dicr*) (8 #x7FFAC68B) (t #x00FFFFF7))
        (case r
          (0 (aref *dma-madr* ch))
          (4 (aref *dma-bcr* ch))
          (8 (aref *dma-chcr* ch))
          (t 0)))))

(defun dma-write (a v)
  (declare (type u32 a v))
  (let ((ch (logand (ash a -4) 7)) (r (logand a 15)))
    (if (= ch 7)
        (case r
          (0 (setq *dpcr* v) (dotimes (c 7) (dma-kick c)))
          (4 (dicr-write v)))
        (case r
          (0 (setf (aref *dma-madr* ch) (logand v #xFFFFFF)))
          (4 (setf (aref *dma-bcr* ch) v))
          (8 (setf (aref *dma-chcr* ch)
                   (if (= ch 6) (logior (logand v #x51000000) 2) (logand v #x717F0703)))
             (dma-kick ch)))))
  nil)
