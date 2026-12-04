;;;; sp.lisp - the RSP's interface: DMEM and IMEM, the SP registers, their DMA, status, signals, semaphore; the RSP's runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/rsp/rsp.c (the SP interface and its DMA) and
;;;; src/rsp/rsp_core.c (rsp_run, rsp_sync, the BREAK), include/aether64/
;;;; rsp.h and n64.h (n64_advance) ([N64BREW] "Reality Signal Processor").
;;;;
;;;; DMEM and IMEM are 4 KiB each at 0400_0000h and 0400_1000h of the core's
;;;; guest memory, mirrored through 0400_0000h-0403_FFFFh for the CPU. The
;;;; registers at 0404_0000h:
;;;;
;;;;   00h SP_MEM_ADDR   the DMEM/IMEM address (bit 12 selects IMEM)
;;;;   04h SP_DRAM_ADDR  the RDRAM address
;;;;   08h SP_RD_LEN     written: a DMA RDRAM -> SP memory
;;;;   0Ch SP_WR_LEN     written: a DMA SP memory -> RDRAM
;;;;   10h SP_STATUS     read: halt (0), broke (1), DMA busy (2) and full (3),
;;;;                     IO full (4), single step (5), interrupt on break (6),
;;;;                     the signals 0-7 (7-14); written: clear/set pairs
;;;;   14h SP_DMA_FULL, 18h SP_DMA_BUSY
;;;;   1Ch SP_SEMAPHORE  read: the value, then it is set; written: cleared
;;;;   0408_0000h SP_PC  (12 bits), 0408_0004h SP_IBIST
;;;;
;;;; A DMA length register packs three fields: bits 11:0 the bytes of a row
;;;; less one (rounded up to 8), 19:12 the rows less one, 31:20 the RDRAM
;;;; bytes skipped between rows. The SP side wraps in its 4 KiB bank. The
;;;; DMA is done at once (a gap: its time, and DMA_BUSY while it runs, are
;;;; not described); then the address registers point past it and the
;;;; length reads FF8h with the count 0.
;;;;
;;;; The RSP (src/isa/mips, model rsp) runs at the RCP's clock, 2/3 of the
;;;; CPU's: after each CPU step of N PClocks it gets 2N/3 RCP cycles, one
;;;; instruction a cycle (its pipeline's stalls are not described), so the
;;;; two processors run in step. Its own accesses to these registers (its
;;;; COP0, RSP-COP0-READ and -WRITE) and its DMEM and IMEM are the same
;;;; state the CPU sees. A BREAK (+exc-break+ in mips-exc) halts it, sets
;;;; BROKE and, with interrupt on break, raises the SP interrupt; an MTC0 of
;;;; its own that halts it leaves +rsp-halt+ (bus.lisp), which ends its
;;;; run. The machine clears mips-exc before the RSP runs again.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant +dmem+ #x04000000)
(defconstant +imem+ #x04001000)

(defconstant sp-halt #x1)
(defconstant sp-broke #x2)
(defconstant sp-dma-busy #x4)
(defconstant sp-dma-full #x8)
(defconstant sp-intr-break #x40)

(declaim (type u32 *sp-mem-addr* *sp-dram-addr* *sp-rd-len* *sp-wr-len* *sp-status* *sp-semaphore*
               *rsp-budget*)
         (type u64 *rsp-insns*))
(defparameter *sp-mem-addr* 0)
(defparameter *sp-dram-addr* 0)
(defparameter *sp-rd-len* 0)
(defparameter *sp-wr-len* 0)
(defparameter *sp-status* sp-halt)
(defparameter *sp-semaphore* 0)
(defparameter *rsp-budget* 0)          ; RCP cycles owed, in thirds of a PClock
(defparameter *rsp-insns* 0)

(defun sp-reset ()
  (setq *sp-mem-addr* 0 *sp-dram-addr* 0 *sp-rd-len* 0 *sp-wr-len* 0 *sp-status* sp-halt *sp-semaphore* 0
        *rsp-budget* 0 *rsp-insns* 0)
  (dotimes (i 1024) (mem-write 64 (+ +dmem+ (* 8 i)) 0))
  (rsp-set-pc *rsp* 0)
  nil)

;;; ---- the RSP's runs ------------------------------------------------------------------------------

(defun rsp-break ()
  "the RSP ran BREAK"
  (setq *sp-status* (logior *sp-status* sp-halt sp-broke))
  (when (/= (logand *sp-status* sp-intr-break) 0) (mi-raise +mi-sp+))
  nil)

(defun rsp-run-cycles (cycles)
  "the RSP on by CYCLES PClocks (two RCP cycles for three), or nothing while halted"
  (declare (type u32 cycles))
  (if (/= (logand *sp-status* sp-halt) 0)
      (setq *rsp-budget* 0)
      (progn
        (setq *rsp-budget* (+ *rsp-budget* (* cycles 2)))
        (loop while (>= *rsp-budget* 3) do
          (setq *rsp-budget* (- *rsp-budget* 3) *rsp-insns* (+ *rsp-insns* 1))
          (rsp-step *rsp*)
          ;; a stop request: BREAK, or its own MTC0 that halted it (+rsp-halt+, rsp-cop0-write)
          (let ((e (mips-exc *rsp*)))
            (when (/= e 0)
              (setf (mips-exc *rsp*) 0)
              (when (= e +exc-break+) (rsp-break))))
          (when (/= (logand *sp-status* sp-halt) 0)
            (setq *rsp-budget* 0)))))
  nil)

(defmacro rsp-advance (cycles)
  "the CPU spent CYCLES PClocks: the RSP runs as many RCP cycles, unless halted"
  `(when (= (logand *sp-status* sp-halt) 0)
     (rsp-run-cycles ,cycles)))

;;; ---- the memories, the registers, DMA ------------------------------------------------------------

(defun sp-mem-read (p)
  "the CPU's word of DMEM or IMEM (mirrored)"
  (declare (type u32 p))
  (mem-read 32 (+ +dmem+ (logand p #x1FFC))))

(defun sp-mem-write (p v mask)
  (declare (type u32 p v mask))
  (let ((a (+ +dmem+ (logand p #x1FFC))))
    (mem-write 32 a (logior (logand (mem-read 32 a) (lognot mask)) (logand v mask))))
  nil)

(defun sp-dma (len-reg to-rdram)
  "a DMA of LEN-REG's rows between SP memory and RDRAM"
  (declare (type u32 len-reg) (type u8 to-rdram))
  (let* ((length (logior (logand len-reg #xFFF) 7))           ; a row's bytes less one
         (count (+ (logand (ash len-reg -12) #xFF) 1))
         (skip (logand (ash len-reg -20) #xFFF))
         (bank (+ +dmem+ (logand *sp-mem-addr* #x1000)))
         (mem (logand *sp-mem-addr* #xFF8))
         (dram (logand *sp-dram-addr* #x00FFFFF8)))
    (declare (type u32 length count skip bank mem dram))
    (dotimes (row count)
      ;; 8 bytes at a time: both sides are 8-aligned and a row is a multiple of 8
      (dotimes (k (ash (+ length 1) -3))
        (let ((m (+ bank (logand (+ mem (* 8 k)) #xFFF))) (d (+ dram (* 8 k))))
          (if (= to-rdram 1)
              (when (< d *rdram-size*) (mem-write 64 d (mem-read 64 m)) (code-write d))
              (mem-write 64 m (if (< d *rdram-size*) (mem-read 64 d) 0)))))
      (setq mem (logand (+ mem length 1) #xFFF) dram (+ dram length 1 skip)))
    (setq *sp-mem-addr* (logior (logand *sp-mem-addr* #x1000) mem)
          *sp-dram-addr* (logand dram #x00FFFFF8))
    (if (= to-rdram 1)
        (setq *sp-wr-len* (logior (ash skip 20) #xFF8))
        (setq *sp-rd-len* (logior (ash skip 20) #xFF8))))
  nil)

(defmacro clear-set (v clr set flag)
  "status bit FLAG cleared by V's bit CLR, set by its bit SET; both: nothing"
  `(let ((c (logbitp ,clr ,v)) (s (logbitp ,set ,v)))
     (when (and c (not s)) (setq *sp-status* (logand *sp-status* (lognot ,flag))))
     (when (and s (not c)) (setq *sp-status* (logior *sp-status* ,flag)))))

(defun sp-status-write (v)
  (declare (type u32 v))
  (clear-set v 0 1 sp-halt)
  (when (logbitp 2 v) (setq *sp-status* (logand *sp-status* (lognot sp-broke))))
  (let ((c (logbitp 3 v)) (s (logbitp 4 v)))
    (when (and c (not s)) (mi-clear +mi-sp+))
    (when (and s (not c)) (mi-raise +mi-sp+)))
  (clear-set v 5 6 #x20)                  ; single step
  (clear-set v 7 8 sp-intr-break)
  (dotimes (k 8)
    (clear-set v (+ 9 (* 2 k)) (+ 10 (* 2 k)) (ash #x80 k)))
  nil)

(defun sp-reg-read (p)
  (declare (type u32 p))
  (if (>= p #x04080000)
      (if (logbitp 2 p) 0 (logand (mips-pc *rsp*) #xFFC))     ; SP_PC, SP_IBIST
      (case (ash (logand p #x1F) -2)
        (0 *sp-mem-addr*)
        (1 *sp-dram-addr*)
        (2 *sp-rd-len*)
        (3 *sp-wr-len*)
        (4 *sp-status*)
        (5 (if (/= (logand *sp-status* sp-dma-full) 0) 1 0))
        (6 (if (/= (logand *sp-status* sp-dma-busy) 0) 1 0))
        (t (let ((v *sp-semaphore*)) (setq *sp-semaphore* 1) v)))))

(defun sp-reg-write (p v)
  (declare (type u32 p v))
  (if (>= p #x04080000)
      (unless (logbitp 2 p) (rsp-set-pc *rsp* (logand v #xFFC)))
      (case (ash (logand p #x1F) -2)
        (0 (setq *sp-mem-addr* (logand v #x1FF8)))
        (1 (setq *sp-dram-addr* (logand v #x00FFFFF8)))
        (2 (setq *sp-rd-len* v) (sp-dma v 0))
        (3 (setq *sp-wr-len* v) (sp-dma v 1))
        (4 (sp-status-write v))
        (7 (setq *sp-semaphore* 0))
        (t nil)))
  nil)
