;;;; vu.lisp - the PS2's two vector units and VIFs in the machine: memories, PATH1 and PATH2, VU0's sharing with the EE's COP2.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; VU0 and VU1 (src/isa/vu) with their memories at their physical
;;;; addresses (mem.lisp); VIF0 and VIF1 fed by DMA channels 0 and 1 or
;;;; their FIFOs, their registers at #x10003800 and #x10003C00. The hooks
;;;; the ISA leaves to the machine:
;;;;
;;;;  - DIRECT/DIRECTHL quadwords go to the GIF's PATH2 (dmac.lisp);
;;;;  - XGKICK sends the GIF packet at a VU1 data memory address to PATH1,
;;;;    tags and data until a tag with EOP;
;;;;  - XTOP/XITOP read VIF1's TOP and ITOP;
;;;;  - a VIF code with the interrupt bit raises INTC line 4 (VIF0) or 5
;;;;    (VIF1); the VIF does not stall (TODO: STAT.INT and FBRST.STC);
;;;;  - MSCAL starts the program, which runs to its end at once.
;;;;
;;;; VU0's registers are also the EE's COP2 (src/isa/mips/vu0.lisp keeps
;;;; them in the MIPS state): a VU0 micro program (VIF0's MSCAL, or the
;;;; EE's VCALLMS, which leaves VPU-STAT bit 0 set) runs on a copy that is
;;;; taken from the EE's registers before and given back after. The EE's
;;;; VCALLMS is seen at the next instruction fetch (MIPS-BUS-READ32 checks
;;;; VPU-STAT), so the program has run before the EE's next instruction.

(in-package :sys.ps2)

(defvar *vu0* (isa.vu:make-vu :id 0 :micro-base +vu0-micro+ :micro-mask #xFFF :data-base +vu0-data+ :data-mask #xFFF))
(defvar *vu1* (isa.vu:make-vu :id 1 :micro-base +vu1-micro+ :micro-mask #x3FFF :data-base +vu1-data+ :data-mask #x3FFF))
(defvar *vif0* (isa.vu:make-vif :id 0))
(defvar *vif1* (isa.vu:make-vif :id 1))

(defun vif-fifo-word (n w)
  "a word of VIF N's stream"
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 32) w))
  (if (= n 0)
      (isa.vu:vif-word *vif0* *vu0* w)
      (isa.vu:vif-word *vif1* *vu1* w))
  nil)

(defun vif-fifo-qword (n lo hi)
  (declare (type (unsigned-byte 8) n) (type (unsigned-byte 64) lo hi))
  (vif-fifo-word n (ldb (byte 32 0) lo)) (vif-fifo-word n (ldb (byte 32 32) lo))
  (vif-fifo-word n (ldb (byte 32 0) hi)) (vif-fifo-word n (ldb (byte 32 32) hi))
  nil)

(defun vif1-fifo-read64 ()
  "a read of the VIF1 FIFO: the GS's local -> host transfer"
  (gs-xfer-read *gsm*))

(defun vif-reg-read (p)
  (declare (type (unsigned-byte 32) p))
  (let ((i (isa.vu:vif-reg-index (logand p #x3FF))))
    (if (< p #x10003C00)
        (aref (isa.vu:vif-regs *vif0*) i)
        (aref (isa.vu:vif-regs *vif1*) i))))

(defun vif-reg-write (p v)
  "VIF registers: FBRST's RST (bit 0) resets the VIF; STC (bit 3) clears its stall; MARK,
   the row and column registers are writable"
  (declare (type (unsigned-byte 32) p v))
  (let* ((i (isa.vu:vif-reg-index (logand p #x3FF))) (vif (if (< p #x10003C00) *vif0* *vif1*)))
    (cond ((= i 1) (when (logbitp 0 v) (isa.vu:vif-reset vif)))
          ((or (= i 3) (>= i 16)) (setf (aref (isa.vu:vif-regs vif) i) v))
          (t nil)))
  nil)

;;; ---- the ISA's hooks ----------------------------------------------------------------------

(defun isa.vu:vif-direct-qword (v lo hi)
  (declare (type isa.vu:vif v) (type (unsigned-byte 64) lo hi) (ignore v))
  (gif-path-qword 2 lo hi)
  nil)

(defun isa.vu:vif-raise (v)
  (declare (type isa.vu:vif v))
  (intc-raise (if (= (isa.vu:vif-id v) 0) 4 5))
  nil)

(defun isa.vu:vif-mskpath3 (v on)
  "VIF1's MSKPATH3 masks PATH3 or lets it go (dmac.lisp: a GIF channel that waited starts once VIF1's transfer
   ends); VIF0 has no such command"
  (declare (type isa.vu:vif v) (type (unsigned-byte 1) on))
  (when (= (isa.vu:vif-id v) 1)
    (setq *m3p* on))
  nil)

(defun isa.vu:vu-xtop (cpu which)
  (declare (type isa.vu:vu cpu) (type (unsigned-byte 8) which) (ignore cpu))
  (aref (isa.vu:vif-regs *vif1*) (if (= which 0) 14 13)))

(defun isa.vu:vu-xgkick (cpu addr)
  "the GIF packet at quadword ADDR of VU1's data memory to PATH1, to its EOP tag"
  (declare (type isa.vu:vu cpu) (type (unsigned-byte 16) addr))
  (let ((q (logand addr #x3FF)) (n 0))
    (declare (type (unsigned-byte 32) q n))
    (loop
      (let ((a (+ (isa.vu:vu-data-base cpu) (* 16 q))))
        (gif-path-qword 1 (bswap 64 (mem-read 64 a)) (bswap 64 (mem-read 64 (+ a 8)))))
      (setq q (logand (+ q 1) #x3FF) n (+ n 1))
      (when (or (gif-idle-p *gif1*) (>= n 1024)) (return))))
  nil)

(defun vu0-sync-in ()
  "VU0's registers from the EE's COP2 (src/isa/mips/vu0.lisp's layout)"
  (let ((u *vu0*) (c (mips-cop2c *ee*)))
    (dotimes (i 128) (setf (aref (isa.vu:vu-vf u) i) (aref (mips-vf *ee*) i)))
    (dotimes (i 4) (setf (aref (isa.vu:vu-acc u) i) (aref (mips-vacc *ee*) i)))
    (dotimes (i 16) (setf (aref (isa.vu:vu-vi u) i) (ldb (byte 16 0) (aref c i))))
    (setf (isa.vu:vu-status u) (aref c 16) (isa.vu:vu-mac u) (aref c 17) (isa.vu:vu-clip u) (aref c 18)
          (isa.vu:vu-r u) (aref c 20) (isa.vu:vu-i u) (aref c 21) (isa.vu:vu-q u) (aref c 22)))
  nil)

(defun vu0-sync-out ()
  (let ((u *vu0*) (c (mips-cop2c *ee*)))
    (dotimes (i 128) (setf (aref (mips-vf *ee*) i) (aref (isa.vu:vu-vf u) i)))
    (dotimes (i 4) (setf (aref (mips-vacc *ee*) i) (aref (isa.vu:vu-acc u) i)))
    (dotimes (i 16) (setf (aref c i) (aref (isa.vu:vu-vi u) i)))
    (setf (aref c 16) (isa.vu:vu-status u) (aref c 17) (isa.vu:vu-mac u) (aref c 18) (isa.vu:vu-clip u)
          (aref c 20) (isa.vu:vu-r u) (aref c 21) (isa.vu:vu-i u) (aref c 22) (isa.vu:vu-q u)
          (aref c 26) (isa.vu:vu-tpc u)))
  nil)

(defun vu0-run (pc)
  (declare (type (unsigned-byte 32) pc))
  (vu0-sync-in)
  (isa.vu:vu-run *vu0* pc)
  (vu0-sync-out)
  (setf (aref (mips-cop2c *ee*) 29) (logand (aref (mips-cop2c *ee*) 29) (lognot 1)))
  nil)

(defun isa.vu:vif-start-micro (v u pc)
  (declare (type isa.vu:vif v) (type isa.vu:vu u) (type (unsigned-byte 32) pc) (ignore v))
  (if (= (isa.vu:vu-id u) 0)
      (vu0-run pc)
      (isa.vu:vu-run u pc))
  nil)

(defun vu0-callms-pending ()
  "the EE's VCALLMS left VPU-STAT bit 0: run VU0's program from TPC"
  (vu0-run (* 8 (logand (aref (mips-cop2c *ee*) 26) #x1FF)))
  nil)
