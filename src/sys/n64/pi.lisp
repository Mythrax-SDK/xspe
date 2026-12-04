;;;; pi.lisp - the peripheral interface: the cartridge bus, its DMA both ways, its domains' timing, the IS-Viewer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/interfaces/pi.c ([N64BREW] "Peripheral
;;;; Interface"). At 0460_0000h:
;;;;
;;;;   00h PI_DRAM_ADDR   the RDRAM address of a DMA
;;;;   04h PI_CART_ADDR   its cartridge bus address
;;;;   08h PI_RD_LEN      written: a DMA RDRAM -> cartridge of (len + 1) bytes
;;;;   0Ch PI_WR_LEN      written: a DMA cartridge -> RDRAM of (len + 1) bytes
;;;;   10h PI_STATUS      read: DMA busy (0), IO busy (1), error (2),
;;;;                      interrupt (3); written: bit 0 resets (aborts the
;;;;                      DMA), bit 1 acknowledges the interrupt
;;;;   14h-20h, 24h-30h   domains 1 and 2: latency, pulse width, page size,
;;;;                      release
;;;;
;;;; The cartridge bus is 16 bits at the RCP's 62.5 MHz: each halfword
;;;; costs (PWD + 1) + (RLS + 1) RCP cycles, plus (LAT + 1) for each page of
;;;; 2^(PGS + 2) bytes; a transfer also takes 34 PClocks to start and 42
;;;; for each block it delivers ([AETHER64]'s fit to hardware). The data
;;;; is copied at once, the end (the PI interrupt) comes after that time
;;;; (a gap: RDRAM filling block by block over that time is not described;
;;;; a reader that looks before the end sees all of it).
;;;;
;;;; Cartridge -> RDRAM goes in blocks of at most 128 bytes, each ending on
;;;; an 8-byte RDRAM boundary and never crossing a 2 KiB RDRAM row, and is
;;;; stored in pairs. What software sees: a destination not a multiple of
;;;; 8 makes the first block that much shorter (the bytes fetched for the
;;;; gap are dropped); an odd length rounds up to even except in a first
;;;; block shorter than 127 bytes; the address registers end past the last
;;;; block (RDRAM rounded up to 8); PI_WR_LEN reads 127 less the last
;;;; block's misalignment. RDRAM -> cartridge reaches only the save chip
;;;; (flash.lisp); to ROM it is dropped.
;;;;
;;;; The CPU's own accesses to the cartridge's space (0500_0000h up, except
;;;; the PIF's) come here as words (bus.lisp): the ROM (its image at
;;;; +ROM-BASE+), the save chip at 0800_0000h, the IS-Viewer 64's debug
;;;; port at 13FF_0000h (homebrew and test programs print through it: a
;;;; magic word at +0 read back, the text at +20h, its length written to
;;;; +14h prints it), else open bus: the address's low half on both halves.
;;;; A CPU write to the bus is slow: the PI latches the word and is IO busy
;;;; for about 200 PClocks; a read in that time ends the write and returns
;;;; the latch; a write in that time is dropped. The end of such a write
;;;; raises the PI interrupt as a DMA's end does (libdragon waits for it).
;;;;
;;;; LLE only: open bus (in HLE an empty address reads 0) and the bus
;;;; write's latch and IO busy (in HLE a write to ROM is dropped and
;;;; raises nothing): only test programs look at them.

(in-package :sys.n64)

(defconstant +isv-base+ #x13FF0000)     ; the IS-Viewer's window
(defconstant +isv-mem+ #x20450000)      ; its 4 KiB (machine-private guest memory)
(defconstant +pi-io-cycles+ 200)
(defconstant +pi-dma-setup+ 34)
(defconstant +pi-dma-block+ 42)

(declaim (type u32 *pi-dram* *pi-cart* *pi-rd-len* *pi-wr-len* *pi-status* *pi-latch*)
         (type u64 *pi-io-until*)
         (type (simple-array (unsigned-byte 8) (8)) *pi-timing*))
(defparameter *pi-dram* 0)
(defparameter *pi-cart* 0)
(defparameter *pi-rd-len* 0)
(defparameter *pi-wr-len* #x7F)
(defparameter *pi-status* 0)
(defparameter *pi-latch* 0)            ; the last word a CPU write drove on the bus
(defparameter *pi-io-until* 0)         ; that write is going out until this cycle
;; LAT PWD PGS RLS of domain 1, then of domain 2
(defparameter *pi-timing* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))

(defun pi-reset ()
  (setq *pi-dram* 0 *pi-cart* 0 *pi-rd-len* 0 *pi-wr-len* #x7F *pi-status* 0 *pi-latch* 0 *pi-io-until* 0)
  (dotimes (i 8) (setf (aref *pi-timing* i) 0))
  (dotimes (i 512) (mem-write 64 (+ +isv-mem+ (* 8 i)) 0))
  (flash-reset))

(defun open-bus (p)
  "what an address with nothing attached reads: its low half on both halves"
  (declare (type u32 p))
  ;; LLE: open bus (no game reads where nothing is)
  (build-case (:hle 0) (t (wrap 32 (logior (logand p #xFFFF) (ash p 16))))))

(defun in-rom-p (p) (declare (type u32 p)) (and (>= p +rom-base+) (< p #x1FC00000)))
(defun in-save-p (p) (declare (type u32 p)) (and (>= p #x08000000) (< p +rom-base+)))
(defun in-isv-p (p) (declare (type u32 p)) (and (>= p +isv-base+) (< p (+ +isv-base+ #x1000))))

(defun pi-io-busy-p () (< *now* *pi-io-until*))

(defun isv-write (off v mask)
  (declare (type u32 off v mask))
  (let ((a (+ +isv-mem+ (logand off #xFFC))))
    (mem-write 32 a (logior (logand (mem-read 32 a) (lognot mask)) (logand v mask)))
    (when (= (logand off #xFFC) #x14)
      (host-write-bytes (+ +isv-mem+ #x20) (min (mem-read 32 a) (- #x1000 #x20)))))
  nil)

(defun pi-cart-read (p)
  "the CPU's read of the cartridge's word at P"
  (declare (type u32 p))
  (cond ((in-isv-p p) (mem-read 32 (+ +isv-mem+ (logand (- p +isv-base+) #xFFC))))
        ((pi-io-busy-p) (setq *pi-io-until* 0) *pi-latch*)
        ((and (in-rom-p p) (< (- p +rom-base+) *rom-size*) (>= (- *rom-size* (- p +rom-base+)) 4))
         (mem-read 32 p))
        ((in-save-p p) (flash-read32 (- p #x08000000)))
        (t (open-bus p))))

(defun pi-cart-write (p v mask)
  (declare (type u32 p v mask))
  (cond ((in-isv-p p) (isv-write (- p +isv-base+) v mask))
        ((in-save-p p) (flash-write32 (- p #x08000000) v))
        ((pi-io-busy-p) nil)              ; a write during a write is dropped
        (t
         ;; LLE: the bus write's latch and IO busy (nothing is writable there; only test programs read it back)
         (build-case
           (:hle nil)
           (t (setq *pi-latch* (logior (logand *pi-latch* (lognot mask)) (logand v mask))
                    *pi-io-until* (+ *now* +pi-io-cycles+))
              (sched-in ev-pi-io +pi-io-cycles+)))))
  nil)

(defun cart-byte (a)
  "the cartridge's byte at bus address A, as a DMA fetches it"
  (declare (type u32 a))
  (if (and (in-rom-p a) (< (- a +rom-base+) *rom-size*))
      (mem-read 8 a)
      (logand (ash (open-bus (logand a #xFFFFFFFC)) (- (* 8 (- 3 (logand a 3))))) #xFF)))

(defun pi-dma-cycles (cart len blocks)
  "a DMA's duration in PClocks"
  (declare (type u32 cart len blocks))
  (let* ((d (if (or (and (>= cart #x05000000) (< cart #x06000000)) (in-save-p cart)) 4 0))
         (page (ash 1 (+ (aref *pi-timing* (+ d 2)) 2)))
         (pages (ceiling len page))
         (halfwords (ash (+ len 1) -1))
         (rcp (+ (* pages (+ (aref *pi-timing* d) 1))
                 (* halfwords (+ (aref *pi-timing* (+ d 1)) 1 (aref *pi-timing* (+ d 3)) 1)))))
    (declare (type u64 page pages halfwords rcp))
    (+ +pi-dma-setup+ (* blocks +pi-dma-block+) (floor (* rcp 3) 2))))

(defun pi-dma-to-rdram (len)
  "cartridge -> RDRAM, LEN bytes, block by block as the PI delivers them -> the blocks"
  (declare (type u32 len))
  (let ((dram (logand *pi-dram* #x00FFFFFE)) (cart (logand *pi-cart* #xFFFFFFFE)))
    (declare (type u32 dram cart))
    (let ((remaining len) (max-block 128) (blocks 0) (first 1))
      (declare (type (signed-byte 32) remaining max-block) (type u32 blocks) (type u8 first))
      (loop while (> remaining 0) do
        (let* ((gap (logand dram 7)) (row-left (- #x800 (logand dram #x7FF)))
               (fetched (min remaining (min (- max-block gap) row-left)))
               (pairs (logand (+ fetched 1) -2))          ; fetched in halfwords
               (stored (- fetched gap)))                  ; the last GAP bytes are dropped
          (declare (type (signed-byte 32) gap row-left fetched pairs stored))
          (unless (and (= first 1) (< fetched (- 127 gap)))
            (setq stored (logand (+ stored 1) -2)))       ; whole pairs
          (dotimes (i stored)
            (when (< dram *rdram-size*) (mem-write 8 dram (cart-byte (+ cart i))) (code-write dram))
            (setq dram (+ dram 1)))
          (setq cart (wrap 32 (+ cart pairs)) remaining (- remaining pairs)
                dram (logand (+ dram 7) #xFFFFFFF8)
                *pi-wr-len* (if (<= fetched 8) (- 127 gap) 127)
                first 0 max-block (if (< row-left 8) (- 128 gap) 128) blocks (+ blocks 1))))
      (setq *pi-dram* (logand dram #x00FFFFFF) *pi-cart* cart)
      blocks)))

(defun pi-start-dma (to-rdram len-reg)
  (declare (type u8 to-rdram) (type u32 len-reg))
  (if (logbitp 0 *pi-status*)
      (progn (say 2 "pi: a DMA started while busy, ignored")
             (setq *pi-status* (logior *pi-status* 4)))
      (let ((len (+ (logand len-reg #x00FFFFFF) 1))
            (dram (logand *pi-dram* #x00FFFFFE)) (cart (logand *pi-cart* #xFFFFFFFE)))
        (declare (type u32 len dram cart))
        (cond ((and (= to-rdram 1) (not (in-save-p cart)))
               (let ((blocks (pi-dma-to-rdram len)))
                 (setq *pi-status* (logior *pi-status* 1))
                 (sched-in ev-pi-dma (pi-dma-cycles cart len blocks))))
              (t
               (when (and (in-save-p cart) (<= (+ dram len) *rdram-size*))
                 (if (= to-rdram 1)
                     (flash-dma-read (- cart #x08000000) dram len)
                     (flash-dma-write (- cart #x08000000) dram len)))
               (setq *pi-dram* (logand (logand (+ dram len 7) #xFFFFFFF8) #x00FFFFFF)
                     *pi-cart* (logand (+ cart len 1) #xFFFFFFFE))
               (when (= to-rdram 1) (setq *pi-wr-len* #x7F))
               (setq *pi-status* (logior *pi-status* 1))
               (sched-in ev-pi-dma (pi-dma-cycles cart len 1))))))
  nil)

(defun pi-io-event ()
  "a bus write went out"
  (mi-raise +mi-pi+))

(defun pi-dma-event ()
  (setq *pi-status* (logand *pi-status* (lognot 3)))
  (mi-raise +mi-pi+))

(defun pi-read (p)
  (declare (type u32 p))
  (let ((i (ash (logand p #x3F) -2)))
    (cond ((= i 0) *pi-dram*)
          ((= i 1) *pi-cart*)
          ((= i 2) #x7F)
          ((= i 3) (logand *pi-wr-len* #x7F))
          ((= i 4) (logior *pi-status* (if (logbitp +mi-pi+ *mi-intr*) 8 0) (if (pi-io-busy-p) 2 0)))
          ((<= i 12) (aref *pi-timing* (+ (if (>= i 9) 4 0) (mod (- i 5) 4))))
          (t 0))))

(defun pi-write (p v)
  (declare (type u32 p v))
  (let ((i (ash (logand p #x3F) -2)))
    (cond ((= i 0) (setq *pi-dram* (logand v #x00FFFFFE)))
          ((= i 1) (setq *pi-cart* (logand v #xFFFFFFFE)))
          ((= i 2) (setq *pi-rd-len* v) (pi-start-dma 0 v))
          ((= i 3) (setq *pi-wr-len* v) (pi-start-dma 1 v))
          ((= i 4)
           (when (logbitp 0 v)            ; reset: abort the DMA
             (sched-cancel ev-pi-dma)
             (setq *pi-status* 0))
           (when (logbitp 1 v) (mi-clear +mi-pi+)))
          ((<= i 12)
           (let ((k (mod (- i 5) 4)))
             (setf (aref *pi-timing* (+ (if (>= i 9) 4 0) k))
                   (logand v (case k (0 #xFF) (1 #xFF) (2 #x0F) (t #x03))))))
          (t nil)))
  nil)
