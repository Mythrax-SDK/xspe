;;;; dmac.lisp - the EE's DMA controller: channels, source and destination chains, tags, interrupts; the GIF's paths.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EEUM] ch. 6 "DMA Controller", ps2tek "EE DMAC" [PS2TEK]. Ten
;;;; channels: 0 VIF0, 1 VIF1, 2 GIF, 3 fromIPU, 4 toIPU, 5 SIF0, 6 SIF1,
;;;; 7 SIF2, 8 fromSPR, 9 toSPR, each with CHCR (DIR 0, MOD 2-3: 0 normal,
;;;; 1 chain, 2 interleave; ASP 4-5, TTE 6, TIE 7, STR 8, TAG 16-31), MADR,
;;;; QWC, TADR, ASR0/1 and SADR (the scratchpad address of 8 and 9). A
;;;; write that sets STR starts the channel when D_CTRL.DMAE is set (it is
;;;; at boot, as the console's kernel leaves it: sys.lisp's KERN-BOOT) and
;;;; D_ENABLER.CPND (bit 16) clear; a channel started while they are not
;;;; waits for them.
;;;;
;;;; Transfers run to their end at once (the EE sees them done when it
;;;; next looks: TODO, bus timing), then STR clears and D_STAT's CIS bit of
;;;; the channel is set; the EE's INT1 (Cause.IP3) is CIS & CIM /= 0
;;;; (D_STAT bits 0-9 and 16-25; writing 1 to a CIS bit clears it, to a CIM
;;;; bit toggles it). Source chain tags (128 bits; QWC 0-15, PCE 26-27, ID
;;;; 28-30, IRQ 31, ADDR 32-62, SPR 63) [EEUM] "Source Chain Tag":
;;;;
;;;;   0 refe  ADDR, QWC; then end        4 refs  as ref (stall control)
;;;;   1 cnt   after the tag; next follows 5 call  after the tag; push, next at ADDR
;;;;   2 next  after the tag; next at ADDR 6 ret   after the tag; pop, or end
;;;;   3 ref   ADDR; next follows the tag  7 end   after the tag; then end
;;;;
;;;; With TTE a VIF channel sends the tag's upper 64 bits to the VIF
;;;; first (the GIF never takes tags). IRQ with TIE stops the chain. An
;;;; address with bit 31 (SPR) is the scratchpad. Stall control and the
;;;; MFIFO (D_CTRL STS, STD, MFD) are not modelled yet.

(in-package :sys.ps2)

(defun dma-ch-base (ch)
  "the physical address of channel CH's registers"
  (declare (type (unsigned-byte 8) ch))
  (case ch (0 #x10008000) (1 #x10009000) (2 #x1000A000) (3 #x1000B000) (4 #x1000B400)
        (5 #x1000C000) (6 #x1000C400) (7 #x1000C800) (8 #x1000D000) (t #x1000D400)))

(defun dma-ch-of (p)
  "the channel whose registers include physical P, or 255"
  (declare (type (unsigned-byte 32) p))
  (let ((b (logand p #xFFFFFC00)))
    (case b (#x10008000 0) (#x10009000 1) (#x1000A000 2) (#x1000B000 3) (#x1000B400 4)
          (#x1000C000 5) (#x1000C400 6) (#x1000C800 7) (#x1000D000 8) (#x1000D400 9) (t 255))))

(defmacro dreg (ch off) `(io-reg (+ (dma-ch-base ,ch) ,off)))
(defmacro d-chcr (ch) `(dreg ,ch #x00))
(defmacro d-madr (ch) `(dreg ,ch #x10))
(defmacro d-qwc (ch) `(dreg ,ch #x20))
(defmacro d-tadr (ch) `(dreg ,ch #x30))
(defmacro d-sadr (ch) `(dreg ,ch #x80))
(defmacro d-ctrl () `(io-reg #x1000E000))
(defmacro d-stat () `(io-reg #x1000E010))

(declaim (type (unsigned-byte 64) *dma-qwords*) (type (unsigned-byte 32) *dma-busy*))
(defparameter *dma-qwords* 0)          ; quadwords moved, for the summary
(defparameter *dma-busy* 0)            ; channels running (bits): a write of STR then does not start again

(defun dma-flat (addr)
  "the flat address of DMA address ADDR: the scratchpad (bit 31) or RAM"
  (declare (type (unsigned-byte 32) addr))
  (if (logbitp 31 addr)
      (+ +spr-flat+ (logand addr #x3FF0))
      (logand addr (- +ram-size+ 16))))

(defmacro qword-lo (a) `(bswap 64 (mem-read 64 ,a)))
(defmacro qword-hi (a) `(bswap 64 (mem-read 64 (+ ,a 8))))

(defun dma-sink (ch lo hi)
  "a quadword to channel CH's peripheral"
  (declare (type (unsigned-byte 8) ch) (type (unsigned-byte 64) lo hi))
  (case ch
    (0 (vif-fifo-qword 0 lo hi))
    (1 (vif-fifo-qword 1 lo hi))
    (2 (gif-path-qword 3 lo hi))
    (9 (let ((a (+ +spr-flat+ (logand (d-sadr 9) #x3FF0))))
         (mem-write 64 a (bswap 64 lo)) (mem-write 64 (+ a 8) (bswap 64 hi))
         (setf (d-sadr 9) (logand (+ (d-sadr 9) 16) #x3FF0))))
    (t nil))
  nil)

(defun dma-feed (ch madr qwc)
  "QWC quadwords at MADR to channel CH's peripheral -> the address after them"
  (declare (type (unsigned-byte 8) ch) (type (unsigned-byte 32) madr qwc))
  (let ((a madr))
    (declare (type (unsigned-byte 32) a))
    (dotimes (i qwc)
      (let ((f (dma-flat a)))
        (dma-sink ch (qword-lo f) (qword-hi f)))
      (setq a (wrap 32 (+ a 16))))
    (setq *dma-qwords* (+ *dma-qwords* qwc))
    a))

(defun dma-source-chain (ch)
  "run channel CH's source chain from TADR to its end -> 1 when it ended at an IRQ tag"
  (declare (type (unsigned-byte 8) ch))
  (let ((tte (logbitp 6 (d-chcr ch))) (tie (logbitp 7 (d-chcr ch))) (n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (> n 1000000) (return 0))
      (setq n (+ n 1))
      (let* ((tadr (d-tadr ch)) (f (dma-flat tadr)) (lo (qword-lo f)) (hi (qword-hi f))
             (qwc (ldb (byte 16 0) lo)) (id (ldb (byte 3 28) lo)) (irq (logbitp 31 lo))
             (addr (ldb (byte 32 32) lo)) (after (wrap 32 (+ tadr 16))) (end nil))
        (setf (d-chcr ch) (dpb (ldb (byte 16 16) lo) (byte 16 16) (d-chcr ch)))
        (when (and tte (<= ch 1))
          (vif-fifo-word ch (ldb (byte 32 0) hi))
          (vif-fifo-word ch (ldb (byte 32 32) hi)))
        (when (and tte (= ch 9))
          (dma-sink 9 lo hi))
        (case id
          (0 (dma-feed ch addr qwc) (setf (d-tadr ch) after) (setq end t))
          (1 (setf (d-tadr ch) (dma-feed ch after qwc)))
          (2 (dma-feed ch after qwc) (setf (d-tadr ch) addr))
          ((3 4) (dma-feed ch addr qwc) (setf (d-tadr ch) after))
          (5 (let ((ret (dma-feed ch after qwc)) (asp (ldb (byte 2 4) (d-chcr ch))))
               (if (>= asp 2)
                   (setq end t)
                   (progn
                     (setf (dreg ch (+ #x40 (* #x10 asp))) ret
                           (d-chcr ch) (dpb (+ asp 1) (byte 2 4) (d-chcr ch))
                           (d-tadr ch) addr)))))
          (6 (dma-feed ch after qwc)
             (let ((asp (ldb (byte 2 4) (d-chcr ch))))
               (if (= asp 0)
                   (setq end t)
                   (setf (d-chcr ch) (dpb (- asp 1) (byte 2 4) (d-chcr ch))
                         (d-tadr ch) (dreg ch (+ #x40 (* #x10 (- asp 1))))))))
          (t (dma-feed ch after qwc) (setq end t)))
        (setf (d-qwc ch) 0)
        (when (and irq tie) (return 1))
        (when end (return 0))))))

(defun dma-run (ch)
  "run channel CH to its end"
  (declare (type (unsigned-byte 8) ch))
  (let* ((chcr (d-chcr ch)) (mode (ldb (byte 2 2) chcr)) (from-memory (logbitp 0 chcr)))
    (case ch
      ((0 1 2 4 9)
       (if (and (= ch 1) (not from-memory))
           ;; VIF1 to memory: the GS's local -> host transfer through the VIF1 FIFO
           (let ((a (d-madr 1)))
             (dotimes (i (d-qwc 1))
               (let ((f (dma-flat a)))
                 (mem-write 64 f (bswap 64 (gs-xfer-read *gsm*)))
                 (mem-write 64 (+ f 8) (bswap 64 (gs-xfer-read *gsm*))))
               (setq a (wrap 32 (+ a 16))))
             (setf (d-madr 1) a (d-qwc 1) 0))
           (progn
             ;; the quadwords left at MADR (normal mode, or a chain's current tag)
             (when (> (d-qwc ch) 0)
               (setf (d-madr ch) (dma-feed ch (d-madr ch) (d-qwc ch)) (d-qwc ch) 0))
             (when (= mode 1)
               (dma-source-chain ch)))))
      (8 ;; fromSPR, normal mode: SADR to MADR
       (let ((a (d-madr 8)))
         (dotimes (i (d-qwc 8))
           (let ((s (+ +spr-flat+ (logand (d-sadr 8) #x3FF0))) (f (dma-flat a)))
             (mem-write 64 f (mem-read 64 s)) (mem-write 64 (+ f 8) (mem-read 64 (+ s 8)))
             (setf (d-sadr 8) (logand (+ (d-sadr 8) 16) #x3FF0)))
           (setq a (wrap 32 (+ a 16))))
         (setf (d-madr 8) a (d-qwc 8) 0)))
      (t (setf (d-qwc ch) 0))))
  nil)

(defun dma-enabled-p ()
  (and (logbitp 0 (d-ctrl)) (not (logbitp 16 (io-reg #x1000F590)))))

(defun dma-start (ch)
  "start channel CH if the DMAC lets it, and the GIF's channel if PATH3 is not masked: run it, then STR clears
   and its CIS is set"
  (declare (type (unsigned-byte 8) ch))
  (when (and (dma-enabled-p) (not (logbitp ch *dma-busy*)) (not (and (= ch 2) (path3-masked-p))))
    (setq *dma-busy* (logior *dma-busy* (ash 1 ch)))
    (dma-run ch)
    (setq *dma-busy* (logand *dma-busy* (lognot (ash 1 ch))))
    (setf (d-chcr ch) (logand (d-chcr ch) (lognot #x100)))
    (setf (d-stat) (logior (d-stat) (ash 1 ch)))
    (dmac-cpcond0)
    (when (= ch 1) (path3-unmasked)))
  nil)

(defun dmac-kick-all ()
  "start the channels whose STR is set and that waited for the DMAC"
  (dotimes (ch 10)
    (when (logbitp 8 (d-chcr ch))
      (dma-start ch)))
  nil)

(defun dmac-reg-read (p)
  (declare (type (unsigned-byte 32) p))
  (io-reg p))

(defun dmac-reg-write (p v)
  (declare (type (unsigned-byte 32) p v))
  (cond ((= p #x1000E010)              ; D_STAT: CIS write 1 clears, CIM write 1 toggles
         (setf (d-stat) (logxor (logand (d-stat) (lognot (logand v #xFFFF))) (logand v #xFFFF0000))))
        ((= p #x1000E000)
         (setf (d-ctrl) v)
         (dmac-kick-all))
        (t
         (setf (io-reg p) v)
         (let ((ch (dma-ch-of p)))
           (when (and (/= ch 255) (= (logand p #xFF) 0) (logbitp 8 v))
             (dma-start ch)))))
  (dmac-cpcond0)
  nil)

(defun dmac-cpcond0 ()
  "the EE's CPCOND0, which BC0T and BC0F test, from the DMAC: 1 when every channel D_PCR's CPC selects (bits
   0-9) has its D_STAT CIS set ([EEUM] \"D_PCR\"; PCSX2's COP0.cpp)"
  (setf (mips-cpcond0 *ee*)
        (if (= (logand (logior (d-stat) (lognot (io-reg #x1000E020))) #x3FF) #x3FF) 1 0))
  nil)

(defun dmac-interrupt-p ()
  "the DMAC's INT1: a channel's CIS with its CIM (or the bus error, BEIS bit 15)"
  (/= (logand (d-stat) (ash (d-stat) -16) #x63FF) 0))

;;; ---- the GIF: three paths into the GS ------------------------------------------------------
;;; PATH1 (VU1's XGKICK), PATH2 (VIF1's DIRECT/DIRECTHL) and PATH3 (DMA
;;; channel 2, or the GIF FIFO) each have their packet state; as transfers
;;; run to their end, one path's packets are never cut by another's.
;;; PATH3 is masked by GIF_MODE's M3R (bit 0) or by VIF1's MSKPATH3 (GIF_STAT's
;;; M3P, bit 1) [EEUM] "GIF_STAT", "MSKPATH3": the GIF takes no PATH3 data
;;; while masked, so a GIF channel started then waits, and starts when the mask
;;; goes: at GIF_MODE's write, or for MSKPATH3 once the VIF1 transfer (or the
;;; EE's write to VIF1's FIFO) that carried it ends, as the GIF serves PATH2
;;; and PATH1 before PATH3. Meanwhile the DMAC fills the GIF's FIFO (16
;;; quadwords) and stalls: GIF_STAT says the waiting request (P3Q, bit 6) and
;;; the FIFO's count (FQC, bits 24-28), the quadwords the channel has to send
;;; up to 16 (games wait for it before they start VIF1's side). On the console
;;; the mask takes effect at the end of the PATH3 packet in progress; here none
;;; is ever in progress. The EE's own writes to the GIF FIFO still go through
;;; while masked (TODO: they wait on the console).

(declaim (type (unsigned-byte 1) *m3p*))
(defparameter *m3p* 0)                  ; VIF1's MSKPATH3

(defun path3-masked-p ()
  (or (logbitp 0 (io-reg #x10003010)) (= *m3p* 1)))

(defun path3-unmasked ()
  "the mask went: the GIF channel that waited for it starts"
  (when (and (not (path3-masked-p)) (logbitp 8 (d-chcr 2)))
    (dma-start 2))
  nil)

(declaim (type (simple-array (unsigned-byte 8) (1)) *gif-dummy*))
(defparameter *gif-dummy* (make-array 1 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *gif1* (make-gif))
(defvar *gif2* (make-gif))
(defvar *gif3* (make-gif))

(defun gif-path-qword (path lo hi)
  "a quadword on PATH (1, 2, 3) into the GS"
  (declare (type (unsigned-byte 8) path) (type (unsigned-byte 64) lo hi))
  (case path
    (1 (gif-qword *gif1* *gsm* lo hi))
    (2 (gif-qword *gif2* *gsm* lo hi))
    (t (gif-qword *gif3* *gsm* lo hi)))
  nil)

(defun gif-channel-qwords (limit)
  "the quadwords the GIF channel has still to send, up to LIMIT: those left at MADR, then in chain mode its
   tags' from TADR on (cnt, next, ref, refs, call and ret followed, refe and end the last, an IRQ tag with TIE
   too), read without running it"
  (declare (type (unsigned-byte 32) limit))
  (let ((n (d-qwc 2)) (tadr (d-tadr 2)) (ret0 0) (ret1 0) (depth 0) (tags 0))
    (declare (type (unsigned-byte 32) n tadr ret0 ret1 depth tags))
    (when (= (ldb (byte 2 2) (d-chcr 2)) 1)
      (loop while (and (< n limit) (< tags 64)) do
        (let* ((lo (qword-lo (dma-flat tadr))) (qwc (ldb (byte 16 0) lo)) (id (ldb (byte 3 28) lo))
               (addr (ldb (byte 31 32) lo)) (after (wrap 32 (+ tadr 16 (* 16 qwc)))))
          (setq n (+ n qwc) tags (+ tags 1))
          (when (and (logbitp 31 lo) (logbitp 7 (d-chcr 2))) (return))
          (case id
            (1 (setq tadr after))
            (2 (setq tadr addr))
            ((3 4) (setq tadr (wrap 32 (+ tadr 16))))
            (5 (if (= depth 0) (setq ret0 after) (setq ret1 after))
               (setq depth (min 2 (+ depth 1)) tadr addr))
            (6 (if (= depth 0)
                   (return)
                   (progn (setq tadr (if (= depth 2) ret1 ret0) depth (- depth 1)))))
            (t (return))))))
    (min n limit)))

(defun gif-stat ()
  "GIF_STAT: M3R from GIF_MODE, M3P from VIF1's MSKPATH3; with the GIF channel waiting for the mask, P3Q and
   the FIFO's count (FQC); else idle (transfers run to their end)"
  (logior (logand (io-reg #x10003010) 1) (ash *m3p* 1)
          (if (and (path3-masked-p) (logbitp 8 (d-chcr 2)))
              (logior #x40 (ash (gif-channel-qwords 16) 24))
              0)))

(defun gif-reg-write (p v)
  (declare (type (unsigned-byte 32) p v))
  (setf (io-reg p) v)
  (when (and (= p #x10003000) (logbitp 0 v))
    (gif-reset *gif1*) (gif-reset *gif2*) (gif-reset *gif3*))
  (when (= p #x10003010) (path3-unmasked))
  nil)
