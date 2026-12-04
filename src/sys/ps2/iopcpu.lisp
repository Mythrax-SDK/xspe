;;;; iopcpu.lisp - the IOP's R3000A in the machine: its memory map, its interrupt controller, the kernel's call traps, its exceptions, its run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The IOP is the PS1's CPU family: the r3000a model of src/isa/mips (its
;;;; load delay, cop0r3k.lisp's coprocessor 0), which the PS1 machine runs
;;;; too, at 36.864 MHz, an eighth of the EE's clock [PS2TEK] "IOP". It has
;;;; no GTE. Its memory map [PS2TEK] "IOP Memory Map", physical (kseg0 and
;;;; kseg1 mirror it, the top three bits dropped):
;;;;
;;;;   #x00000000  2 MiB RAM, mirrored up to #x007FFFFF (flat: +IOP-FLAT+,
;;;;               where the EE sees it at #x1C000000)
;;;;   #x1F800000  1 KiB scratchpad (flat: +IOP-SPR-FLAT+)
;;;;   #x1F801000  I/O; here the interrupt controller [PS2TEK] "IOP
;;;;               Interrupts": #x1F801070 I_STAT (a write of 0 to a bit
;;;;               clears it, as the PS1's), #x1F801074 I_MASK, #x1F801078
;;;;               I_CTRL (bit 0 lets the controller interrupt the CPU; a read
;;;;               gives it and clears it). The CPU's Cause.IP2 is
;;;;               I_STAT & I_MASK /= 0 with I_CTRL set. The DMA controller's
;;;;               registers, kept (IOP-DMA-WRITE); the root counters
;;;;               (iopcnt.lisp); the SIO2 (sio2.lisp). Other registers read 0
;;;;               and keep nothing: counted, and said at --log 1 (TODO: SIF,
;;;;               SPU2, CDVD, each with its step)
;;;;   #x1FC00000  the boot ROM: absent (the kernel is HLE), reads 0
;;;;
;;;; Both CPUs use src/isa/mips's one bus: *IOP-BUS* (mem.lisp) is 1 while
;;;; the IOP runs, and mem.lisp's bus functions then turn to IOP-BUS-READ and
;;;; IOP-BUS-WRITE.
;;;;
;;;; The kernel is HLE, called through traps, as the PS1's HLE BIOS
;;;; (src/sys/ps1/bios/kernel.lisp): a pc in #x00001000-#x00008FFF, the
;;;; kernel's own RAM below the modules, is a call into it, one word per
;;;; trap (IOP-TRAP):
;;;;
;;;;   #x1000  the exception handler: the vector #x80000080 jumps there
;;;;   #x1004  a guest function the kernel called returned (IOP-CALL-GUEST)
;;;;   #x1008  a thread's function returned: it exits (iopthr.lisp)
;;;;   #x100C  a module's entry returned (iopk.lisp)
;;;;   #x1010  an RPC server's func returned in sceSifRpcLoop, #x1014 in
;;;;           sceSifExecRequest (iopsif.lisp)
;;;;   #x1018  cdvdman's interrupt handler of the CDVD line (iopk2.lisp)
;;;;   #x101C  timrman's interrupt handler of a counter (iopk2.lisp)
;;;;   #x1020  intrman's handler of the DMA line, which calls the channels'
;;;;           handlers (iopk.lisp)
;;;;   #x1024  sifman's handler of SIF0's channel, #x1028 sifcmd's of SIF1's
;;;;           (iopsif.lisp)
;;;;   #x1040  on: the kernel's library functions, a slot each: 16 + 128
;;;;           (library - 1) + function (iopk.lisp)
;;;;
;;;; A trap runs its function in Lisp, with a load in flight landed first, and
;;;; goes on where the function says: a library function returns to ra with
;;;; its result in v0. Exceptions: an interrupt acknowledges each pending
;;;; line in I_STAT and calls its handler (*IOP-INTR-FUNC*, what intrman's
;;;; RegisterIntrHandler sets) as a guest function, its argument in a0, on the
;;;; kernel's interrupt stack, as Play!'s IopBios.cpp does (a line with no
;;;; handler is counted, said once); then the interrupted code goes on with
;;;; its registers as they were, unless a handler readied a thread of a
;;;; higher priority, which then runs (iopthr.lisp). A syscall returns after
;;;; itself with its code noted (no IOP library calls the kernel that way
;;;; here).
;;;;
;;;; Time: the IOP's clock (*IOP-CYCLES*) counts a cycle a step (an
;;;; approximation, as the EE's: the R3000A's stalls are not modelled). With
;;;; no thread to run the IOP idles: its clock goes on to the next thing due
;;;; (a delay, iopthr.lisp), and an interrupt runs its handlers from there.

(in-package :sys.ps2)

(defconstant +iop-spr-flat+ #x1C200000)  ; the IOP's scratchpad in the flat memory
(defconstant +iop-trap-base+ #x1000)
(defconstant +iop-trap-end+ #x9000)
(defconstant +iop-trap-exception+ #x1000)
(defconstant +iop-trap-return+ #x1004)
(defconstant +iop-trap-thread-exit+ #x1008) ; a thread's function returned (ExitThread)
(defconstant +iop-trap-start-return+ #x100C) ; a module's entry returned (iopk.lisp)
(defconstant +iop-trap-cdvdman+ #x1018)  ; cdvdman's interrupt handler of the CDVD line (iopk2.lisp)
(defconstant +iop-trap-timrman+ #x101C)  ; timrman's interrupt handler of a counter (iopk2.lisp)
(defconstant +iop-trap-intrman-dma+ #x1020) ; intrman's handler of the DMA line (iopk.lisp)
(defconstant +iop-trap-sifman+ #x1024)  ; sifman's handler of SIF0's channel (iopsif.lisp)
(defconstant +iop-trap-sifcmd+ #x1028)  ; sifcmd's handler of SIF1's channel (iopsif.lisp)
(defconstant +iop-trap-first-lib+ 16)    ; the first slot of the libraries' functions
(defconstant +iop-intr-stack+ #x0000F000) ; the kernel's stack while an interrupt handler runs

(declaim (type mips *iop*))
(defvar *iop* (make-mips) "the IOP's R3000A")

(declaim (type (unsigned-byte 32) *iop-istat* *iop-imask* *iop-ictrl* *iop-io-unknown* *iop-io-said*
               *iop-syscalls* *iop-last-syscall* *iop-intrs*)
         (type (unsigned-byte 64) *iop-insns*))
(defparameter *iop-istat* 0)
(defparameter *iop-imask* 0)
(defparameter *iop-ictrl* 0)
(defparameter *iop-io-unknown* 0)        ; accesses to registers not modelled yet
(defparameter *iop-io-said* 0)           ; how many of them were said (the first 16, --log 1)
(defparameter *iop-syscalls* 0)
(defparameter *iop-last-syscall* 0)      ; the code of the last syscall
(defparameter *iop-intrs* 0)             ; interrupts taken
(defparameter *iop-insns* 0)
(declaim (type (unsigned-byte 64) *iop-ee-mark*))
(defparameter *iop-ee-mark* 0)           ; the EE's clock the IOP has caught up to (run.lisp)

;;; ---- the memory map ----------------------------------------------------------------------------

(defun iop-flat (p)
  "the flat address of the IOP's physical P when it is memory (RAM or scratchpad), else 0"
  (declare (type (unsigned-byte 32) p))
  (cond ((< p #x00800000) (+ +iop-flat+ (logand p (- +iop-size+ 1))))
        ((and (>= p #x1F800000) (< p #x1F800400)) (+ +iop-spr-flat+ (- p #x1F800000)))
        (t 0)))

(defun iop-bus-read (bits va)
  "a read of BITS (8, 16, 32) at the IOP's VA, little-endian"
  (declare (type (unsigned-byte 8) bits) (type (unsigned-byte 32) va))
  (let* ((p (logand va #x1FFFFFFF)) (f (iop-flat p)))
    (cond ((/= f 0) (case bits (8 (mem-read 8 f)) (16 (bswap 16 (mem-read 16 f))) (t (bswap 32 (mem-read 32 f)))))
          ((and (>= p #x1F801000) (< p #x1F810000))
           (ldb (byte bits (* 8 (logand p 3))) (iop-io-read32 (logand p #xFFFFFFFC))))
          ((and (>= p #x1F900000) (< p #x1F900800))
           (case bits
             (16 (iop-spu2-read16 (- p #x1F900000)))
             (8 (ldb (byte 8 (* 8 (logand p 1))) (iop-spu2-read16 (- (logand p #xFFFFFFFE) #x1F900000))))
             (t (logior (iop-spu2-read16 (- p #x1F900000)) (ash (iop-spu2-read16 (- (+ p 2) #x1F900000)) 16)))))
          ;; outside the RAM and the registers described: said and counted as a register not modelled
          (t (iop-io-unmodelled p 0) 0))))

(defun iop-bus-write (bits va v)
  "a write of BITS of V at the IOP's VA"
  (declare (type (unsigned-byte 8) bits) (type (unsigned-byte 32) va v))
  (let* ((p (logand va #x1FFFFFFF)) (f (iop-flat p)))
    (cond ((/= f 0) (case bits
                      (8 (mem-write 8 f (logand v #xFF)))
                      (16 (mem-write 16 f (bswap 16 (logand v #xFFFF))))
                      (t (mem-write 32 f (bswap 32 v)))))
          ((and (>= p #x1F801000) (< p #x1F810000))
           (if (= bits 32)
               (iop-io-write32 p v)
               (let* ((a (logand p #xFFFFFFFC)) (sh (* 8 (logand p 3))))
                 (iop-io-write32 a (dpb (ldb (byte bits 0) v) (byte bits sh) (iop-io-read32 a))))))
          ((and (>= p #x1F900000) (< p #x1F900800))
           (case bits
             (16 (iop-spu2-write16 (- p #x1F900000) v))
             (8 (let* ((a (- (logand p #xFFFFFFFE) #x1F900000)) (old (iop-spu2-read16 a)))
                  (iop-spu2-write16 a (dpb (logand v #xFF) (byte 8 (* 8 (logand p 1))) old))))
             (t (iop-spu2-write16 (- p #x1F900000) (logand v #xFFFF))
                (iop-spu2-write16 (- (+ p 2) #x1F900000) (ash v -16)))))
          (t (iop-io-unmodelled p 1))))
  nil)

;;; ---- the interrupt controller and the other registers ------------------------------------------

(defun iop-intc-update ()
  "the CPU's Cause.IP2 from the controller"
  (let ((cause (aref (mips-cop0 *iop*) 13)))
    (setf (aref (mips-cop0 *iop*) 13)
          (if (and (logbitp 0 *iop-ictrl*) (/= (logand *iop-istat* *iop-imask*) 0))
              (logior cause #x400)
              (logand cause (lognot #x400)))))
  nil)

(defun iop-intc-raise (line)
  "the IOP's interrupt line LINE is asserted: its I_STAT bit"
  (declare (type (unsigned-byte 8) line))
  (setq *iop-istat* (logior *iop-istat* (ash 1 line)))
  (iop-intc-update)
  nil)

(defun iop-io-unmodelled (p write)
  (declare (type (unsigned-byte 32) p) (type (unsigned-byte 1) write))
  (setq *iop-io-unknown* (+ *iop-io-unknown* 1))
  (when (< *iop-io-said* 16)
    (setq *iop-io-said* (+ *iop-io-said* 1))
    (if (= write 1)
        (say 1 "iop: a write to the register " (hex p 8) ", not modelled: kept nowhere")
        (say 1 "iop: a read of the register " (hex p 8) ", not modelled: it reads 0")))
  nil)

;; the DMA controller's registers [PS2TEK] "IOP DMA": channels 0-6 at #x1F801080 (MADR, BCR, CHCR, TADR every 16
;; bytes), DPCR #x1F8010F0, DICR #x1F8010F4; channels 7-12 at #x1F801500, DPCR2 #x1F801570, DICR2 #x1F801574,
;; #x1F801578 and #x1F80157C; DPCR3 #x1F8015F0. Kept as written: no device takes a transfer yet (a started
;; channel stays started, said once a channel at --log 1; SIO2 and the others with their steps)
(declaim (type (simple-array (unsigned-byte 32) (65)) *iop-dma*)
         (type (unsigned-byte 32) *iop-dma-said*))
(defparameter *iop-dma* (make-array 65 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-dma-said* 0)

(defun iop-dma-index (p)
  "the register file's index of DMA register P, or 65 when P is none"
  (declare (type (unsigned-byte 32) p))
  (cond ((and (>= p #x1F801080) (< p #x1F801100)) (ash (- p #x1F801080) -2))
        ((and (>= p #x1F801500) (< p #x1F801580)) (+ 32 (ash (- p #x1F801500) -2)))
        ((= p #x1F8015F0) 64)
        (t 65)))

(defun iop-dma-irq-update ()
  "DICR's master flag (bit 31): its bus error, or its master enable (23) with a channel's flag in DICR or DICR2; its
   rise sends line 3 to the interrupt controller, unless DMACINTEN's bit 1 holds DMA interrupts back"
  (let* ((d (aref *iop-dma* 29)) (was (logbitp 31 d))
         (m (or (logbitp 15 d)
                (and (logbitp 23 d)
                     (or (/= (logand d #x7F000000) 0) (/= (logand (aref *iop-dma* 61) #x3F000000) 0))))))
    (setf (aref *iop-dma* 29) (if m (logior d #x80000000) (logand d #x7FFFFFFF)))
    (when (and m (not was) (not (logbitp 1 (aref *iop-dma* 63))))
      (iop-intc-raise 3)))
  nil)

(defun iop-dma-done (ch)
  "channel CH's transfer done: its CHCR's start bit clear, its flag raised in DICR or DICR2 when its interrupt is
   enabled there"
  (declare (type (unsigned-byte 32) ch))
  (let ((c (if (< ch 7) (+ (* 4 ch) 2) (+ 32 (* 4 (- ch 7)) 2))))
    (setf (aref *iop-dma* c) (logand (aref *iop-dma* c) (lognot #x1000000)))
    (if (< ch 7)
        (when (logbitp (+ 16 ch) (aref *iop-dma* 29))
          (setf (aref *iop-dma* 29) (logior (aref *iop-dma* 29) (ash 1 (+ 24 ch)))))
        (when (logbitp (+ 16 (- ch 7)) (aref *iop-dma* 61))
          (setf (aref *iop-dma* 61) (logior (aref *iop-dma* 61) (ash 1 (+ 24 (- ch 7))))))))
  (iop-dma-irq-update)
  nil)

(defun iop-dma-write (i v)
  (declare (type (unsigned-byte 32) i v))
  (case i
    ;; DICR, DICR2: a 1 written to a channel's flag clears it ([PS2TEK] "IOP DMA"); DICR.31 is computed
    (29 (setf (aref *iop-dma* 29) (logior (logand v #x00FFFFFF) (logand (aref *iop-dma* 29) #x7F000000 (lognot v))))
        (iop-dma-irq-update))
    (61 (setf (aref *iop-dma* 61) (logior (logand v #xC0FFFFFF) (logand (aref *iop-dma* 61) #x3F000000 (lognot v))))
        (iop-dma-irq-update))
    (t (setf (aref *iop-dma* i) v)))
  ;; a CHCR with its start bit (24): channels 0-6 at words 2, 6 ... 26, 7-12 at 34, 38 ... 54
  (when (and (logbitp 24 v) (= (logand i 3) 2) (/= i 30) (< i 64))
    (let ((ch (if (< i 32) (ash i -2) (+ 7 (ash (- i 32) -2)))))
      (case ch
        (4 (iop-spu2-dma 0))
        (7 (iop-spu2-dma 1))
        (11 (sio2-dma-in))
        (12 (sio2-dma-out))
        (t (unless (logbitp ch *iop-dma-said*)
             (setq *iop-dma-said* (logior *iop-dma-said* (ash 1 ch)))
             (say 1 "iop: DMA channel " (udec ch) " started: no device takes it yet, it stays started (said once)"))))))
  nil)

(defun iop-io-read32 (p)
  "a word of the IOP's I/O register at physical P"
  (declare (type (unsigned-byte 32) p))
  (case p
    (#x1F801070 *iop-istat*)
    (#x1F801074 *iop-imask*)
    (#x1F801078 (let ((v *iop-ictrl*)) (setq *iop-ictrl* 0) (iop-intc-update) v))
    (t (let ((i (iop-dma-index p)) (c (icnt-index p)))
         (cond ((< i 65) (aref *iop-dma* i))
               ((< c 6) (icnt-read c (logand p 15)))
               ((and (>= p #x1F808200) (< p #x1F808284)) (sio2-read32 p))
               (t (iop-io-unmodelled p 0) 0))))))

(defun iop-io-write32 (p v)
  "a word V to the IOP's I/O register at physical P"
  (declare (type (unsigned-byte 32) p v))
  (case p
    (#x1F801070 (setq *iop-istat* (logand *iop-istat* v)) (iop-intc-update))
    (#x1F801074 (setq *iop-imask* v) (iop-intc-update))
    (#x1F801078 (setq *iop-ictrl* (logand v 1)) (iop-intc-update))
    (t (let ((i (iop-dma-index p)) (c (icnt-index p)))
         (cond ((< i 65) (iop-dma-write i v))
               ((< c 6) (icnt-write c (logand p 15) v))
               ((and (>= p #x1F808200) (< p #x1F808284)) (sio2-write32 p v))
               (t (iop-io-unmodelled p 1))))))
  nil)

;;; ---- traps and guest calls ---------------------------------------------------------------------

(defmacro iop-gpr (r) `(ldb (byte 32 0) (aref (mips-gpr *iop*) ,r)))

(defun iop-set-gpr (r v)
  (declare (type (unsigned-byte 8) r) (type (unsigned-byte 32) v))
  (unless (= r 0) (setf (aref (mips-gpr *iop*) r) v))
  nil)

(defun iop-land-load ()
  "a load in flight lands, as the next instruction would see it"
  (let ((r (mips-ldr *iop*)))
    (unless (= r 0)
      (setf (aref (mips-gpr *iop*) r) (mips-ldv *iop*) (mips-ldr *iop*) 0)))
  nil)

(defun iop-return (v)
  "a kernel function returns V to its caller: v0, then the pc at ra"
  (declare (type (unsigned-byte 32) v))
  (iop-set-gpr 2 v)
  (mips-reset *iop* (iop-gpr 31))
  nil)

;; the guest functions the kernel is calling, innermost last: what to do when each returns (IOP-GUEST-RETURNED)
(defconstant +iop-cont-intr+ 1)          ; an interrupt handler: the next line's, or back to the interrupted code
(defconstant +iop-cont-test+ 2)          ; a call of a test or of IOP-CALL: the IOP stops (*IOP-HALT*)
(defconstant +iop-cont-timer+ 4)         ; a hard timer's handler, called by timrman's (iopk2.lisp)
(defconstant +iop-cont-cdcb+ 5)          ; the CD callback, called by cdvdman's handler (iopk2.lisp)
(defconstant +iop-cont-alarm+ 6)         ; an alarm's handler, called by the kernel's timer (iopthr.lisp)
(defconstant +iop-cont-dmach+ 7)         ; a DMA channel's handler, called by intrman's of the DMA line (iopk.lisp)
(defconstant +iop-cont-sifcmd+ 8)        ; a module's SIF command handler, called by sifcmd's (iopsif.lisp)
(defconstant +iop-cont-sifdma+ 9)        ; sceSifSetDmaIntr's function, called by sifman's (iopsif.lisp)
(declaim (type (simple-array (unsigned-byte 8) (8)) *iop-cont*)
         (type (unsigned-byte 8) *iop-cont-depth* *iop-halt* *iop-idle* *iop-intr-idle*)
         (type (unsigned-byte 32) *iop-result*))
(defparameter *iop-cont* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *iop-cont-depth* 0)
(defparameter *iop-halt* 0)              ; 1: the IOP stops (a test's call returned, or a fault): IOP-RUN returns
(defparameter *iop-idle* 1)              ; 1: no thread runs and no handler: the CPU waits for an interrupt
(defparameter *iop-intr-idle* 0)         ; 1: the interrupt being served came while the IOP idled
(defparameter *iop-result* 0)            ; what the last call of IOP-CALL returned

(defun iop-call-guest (addr a0 a1 sp kind)
  "the kernel calls the guest function at ADDR (a0, a1, its stack at SP; 0: the current one), returning to the
   return trap, where KIND says what follows"
  (declare (type (unsigned-byte 32) addr a0 a1 sp) (type (unsigned-byte 8) kind))
  (when (>= *iop-cont-depth* 8)
    (say 0 "iop: the kernel's guest calls nest deeper than 8: the call of " (hex addr 8) " is not made")
    (return-from iop-call-guest nil))
  (setf (aref *iop-cont* *iop-cont-depth*) kind)
  (setq *iop-cont-depth* (+ *iop-cont-depth* 1) *iop-idle* 0)
  (iop-set-gpr 4 a0) (iop-set-gpr 5 a1) (iop-set-gpr 31 +iop-trap-return+)
  (unless (= sp 0) (iop-set-gpr 29 sp))
  (mips-reset *iop* addr)
  nil)

;;; ---- exceptions --------------------------------------------------------------------------------

;; what an exception interrupted: the registers, hi and lo, EPC and SR as the exception left them
(declaim (type (simple-array (unsigned-byte 32) (36)) *iop-exc-ctx*)
         (type (simple-array (unsigned-byte 32) (48)) *iop-intr-func* *iop-intr-arg*)
         (type (unsigned-byte 32) *iop-intr-lines*))
(defparameter *iop-exc-ctx* (make-array 36 :element-type '(unsigned-byte 32) :initial-element 0))
;; by intrman's interrupt code: the lines 0-31, then the DMA channels' #x20-#x2D (IOP-DMA-IRQ)
(defparameter *iop-intr-func* (make-array 48 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-intr-arg* (make-array 48 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-intr-lines* 0)        ; the lines still to serve in this interrupt
(declaim (type (unsigned-byte 32) *iop-intr-line*))
(defparameter *iop-intr-line* 0)         ; the line whose handler runs
(declaim (type (unsigned-byte 32) *iop-intr-nohandler* *iop-intr-said*))
(defparameter *iop-intr-nohandler* 0)    ; interrupts of a line with no handler
(defparameter *iop-intr-said* 0)         ; the lines with no handler already said (a bit each)

(defun iop-exc-save ()
  (dotimes (r 32) (setf (aref *iop-exc-ctx* r) (iop-gpr r)))
  (setf (aref *iop-exc-ctx* 32) (ldb (byte 32 0) (mips-hi *iop*))
        (aref *iop-exc-ctx* 33) (ldb (byte 32 0) (mips-lo *iop*))
        (aref *iop-exc-ctx* 34) (aref (mips-cop0 *iop*) 14)
        (aref *iop-exc-ctx* 35) (aref (mips-cop0 *iop*) 12))
  nil)

(defun iop-exc-return (pc)
  "back from an exception to PC: the saved registers, and SR's mode stack popped (rfe)"
  (declare (type (unsigned-byte 32) pc))
  (dotimes (r 32) (iop-set-gpr r (aref *iop-exc-ctx* r)))
  (setf (mips-hi *iop*) (aref *iop-exc-ctx* 32) (mips-lo *iop*) (aref *iop-exc-ctx* 33))
  (let ((sr (aref (mips-cop0 *iop*) 12)))
    (setf (aref (mips-cop0 *iop*) 12) (logior (logand sr #xFFFFFFF0) (logand (ash sr -2) #xF))))
  (mips-reset *iop* pc)
  nil)

(defun iop-intr-end ()
  "the interrupt's handlers are done: a thread readied by them of a higher priority than the interrupted one runs
   (it goes on later from where it was), else the interrupted code goes on; from idle, the IOP idles again and
   the run loop takes the best ready thread"
  (setq *iop-in-intr* 0)
  (if (= *iop-intr-idle* 1)
      (setq *iop-intr-idle* 0 *iop-idle* 1 *iop-cur* 0)
      (let ((b (iop-best-ready)) (c *iop-cur*))
        (if (and (/= b 0) (/= c 0) (< (aref *ithr-prio* b) (aref *ithr-prio* c)))
            (progn (iop-thr-save-exc c) (iop-ready c 1) (iop-thr-load b))
            (iop-exc-return (aref *iop-exc-ctx* 34)))))
  nil)

(defun iop-intr-next ()
  "the next pending line of this interrupt: acknowledged in I_STAT, its handler called (the kernel's own, for its
   timer, in Lisp, which calls the alarms' handlers); with none left, the interrupt ends. A guest handler runs with its line masked, which its result
   0 leaves so ([PS2SDK] intrman.c's exception handler)"
  (loop
    (when (= *iop-intr-lines* 0)
      (iop-intr-end)
      (return))
    (let ((line 0))
      (declare (type (unsigned-byte 8) line))
      (loop while (not (logbitp line *iop-intr-lines*)) do (setq line (+ line 1)))
      (setq *iop-intr-lines* (logand *iop-intr-lines* (lognot (ash 1 line)))
            *iop-istat* (logand *iop-istat* (lognot (ash 1 line))))
      (iop-intc-update)
      (cond ((= line +iop-kernel-timer-line+)
             (when (= (iop-kernel-timer) 1) (return)))                ; an alarm's handler runs
            ((= line 0) (iop-vblank-edge 0))                 ; the VBLANK lines are the kernel's (vblank.irx's)
            ((= line 11) (iop-vblank-edge 1))
            ((= (aref *iop-intr-func* line) 0)
             (setq *iop-intr-nohandler* (+ *iop-intr-nohandler* 1))
             (unless (logbitp line *iop-intr-said*)
               (setq *iop-intr-said* (logior *iop-intr-said* (ash 1 line)))
               (say 0 "iop: interrupt line " (udec line) " has no handler: acknowledged, nothing called (said once)")))
            ;; intrman's dispatcher masks the line while its handler runs; the handler's result puts it back
            (t (setq *iop-in-intr* 1 *iop-intr-line* line *iop-imask* (logand *iop-imask* (lognot (ash 1 line))))
               (iop-intc-update)
               (iop-call-guest (aref *iop-intr-func* line) (aref *iop-intr-arg* line) 0 +iop-intr-stack+
                               +iop-cont-intr+)
               (return)))))
  nil)

(defun iop-idle-interrupt ()
  "an interrupt while the IOP idles: its handlers run from the kernel's stack, interrupts off at the CPU"
  (setq *iop-intrs* (+ *iop-intrs* 1) *iop-intr-idle* 1 *iop-idle* 0
        *iop-intr-lines* (logand *iop-istat* *iop-imask*))
  (setf (aref (mips-cop0 *iop*) 12) 0)
  (iop-intr-next)
  nil)

(defun iop-exception ()
  "the exception handler (the vector's trap): Cause says which"
  (let ((code (ldb (byte 5 2) (aref (mips-cop0 *iop*) 13))))
    (iop-exc-save)
    (case code
      (0 (setq *iop-intrs* (+ *iop-intrs* 1)
               *iop-intr-lines* (if (logbitp 0 *iop-ictrl*) (logand *iop-istat* *iop-imask*) 0))
         (iop-intr-next))
      (8 (let* ((epc (aref *iop-exc-ctx* 34)) (insn (iop-bus-read 32 epc)))
           (setq *iop-syscalls* (+ *iop-syscalls* 1) *iop-last-syscall* (ldb (byte 20 6) insn))
           (say 1 "iop: syscall " (hex *iop-last-syscall* 5) " at " (hex epc 8) ": the kernel here takes no call that way")
           (iop-exc-return (wrap 32 (+ epc 4)))))
      (t (say 0 "iop: exception " (udec code) " at " (hex (aref *iop-exc-ctx* 34) 8) " (Cause "
              (hex (aref (mips-cop0 *iop*) 13) 8) "): the IOP stops")
         (setq *iop-halt* 1))))
  nil)

(defun iop-guest-returned ()
  "the return trap: the innermost guest call of the kernel returned"
  (if (= *iop-cont-depth* 0)
      (progn (say 0 "iop: a return to the kernel with no call of it: the IOP stops") (setq *iop-halt* 1))
      (let ((kind (aref *iop-cont* (- *iop-cont-depth* 1))))
        (setq *iop-cont-depth* (- *iop-cont-depth* 1))
        (case kind
          (1 (unless (= (iop-gpr 2) 0)
               (setq *iop-imask* (logior *iop-imask* (ash 1 *iop-intr-line*)))
               (iop-intc-update))
             (iop-intr-next))
          (4 (iop-timer-handler-returned (iop-gpr 2)))
          (5 (iop-cdvdman-intr-end))
          (6 (iop-alarm-returned (iop-gpr 2)))
          (7 (iop-dma-handler-returned (iop-gpr 2)))
          (8 (iop-sifcmd-intr-end))
          (9 (iop-sifman-intr))
          (t (setq *iop-result* (iop-gpr 2) *iop-halt* 1 *iop-idle* 1)))))
  nil)

(defun iop-trap (pc)
  "a trap at physical PC: the kernel runs"
  (declare (type (unsigned-byte 32) pc))
  (iop-land-load)
  (cond ((= pc +iop-trap-exception+) (iop-exception))
        ((= pc +iop-trap-return+) (iop-guest-returned))
        ((= pc +iop-trap-thread-exit+) (iop-thread-ended 0))
        ((= pc +iop-trap-start-return+) (iop-module-started (iop-gpr 2)))
        ((= pc +iop-trap-cdvdman+) (iop-cdvdman-intr))
        ((= pc +iop-trap-timrman+) (iop-timrman-intr (iop-gpr 4)))
        ((= pc +iop-trap-intrman-dma+) (iop-intrman-dma))
        ((= pc +iop-trap-sifman+) (iop-sifman-intr))
        ((= pc +iop-trap-sifcmd+) (iop-sifcmd-intr))
        ((= pc #x1010) (iop-rpc-done))                    ; iopsif.lisp's traps
        ((= pc #x1014) (iop-exec-returned))
        (t (let ((k (- (ash (- pc +iop-trap-base+) -2) +iop-trap-first-lib+)))
             ;; slot 16 + 128 (library - 1) + function (iopk.lisp's IOP-LIB-TRAP)
             (if (< k 0)
                 (progn (say 0 "iop: a jump to the kernel's unused trap " (hex pc 8) ": the IOP stops")
                        (setq *iop-halt* 1))
                 (iop-library-call (+ 1 (ash k -7)) (logand k 127))))))
  nil)

;;; ---- the run loop ------------------------------------------------------------------------------

(defun iop-cpu-reset ()
  "the IOP at reset with the kernel's vector in place: interrupts off, nothing to run"
  (r3000a-reset *iop*)
  (setq *iop-istat* 0 *iop-imask* 0 *iop-ictrl* 0 *iop-cont-depth* 0 *iop-halt* 0 *iop-idle* 1
        *iop-intr-idle* 0 *iop-intr-lines* 0 *iop-insns* 0 *iop-intrs* 0 *iop-syscalls* 0
        *iop-intr-nohandler* 0 *iop-intr-said* 0 *iop-dma-said* 0)
  (dotimes (i 65) (setf (aref *iop-dma* i) 0))
  (dotimes (i 48) (setf (aref *iop-intr-func* i) 0))
  (icnt-reset)
  (sio2-reset)
  (iop-spu2-reset)
  ;; the exception vector, #x80000080: j #x1000; nop
  (iop-bus-write 32 #x80 (logior #x08000000 (ash +iop-trap-exception+ -2)))
  (iop-bus-write 32 #x84 0)
  ;; kernel mode with SR.BEV clear, so exceptions go to #x80000080
  (setf (aref (mips-cop0 *iop*) 12) 0)
  nil)

(defun iop-run (n)
  "the IOP for N of its cycles, a step a cycle (a trap a step), or until it stops (*IOP-HALT*); idle, its clock
   goes on to the next thing due -> the steps run"
  (declare (type (unsigned-byte 32) n))
  (let ((cpu *iop*) (k 0) (end (+ *iop-cycles* n)))
    (declare (type (unsigned-byte 32) k) (type (unsigned-byte 64) end))
    (setq *iop-bus* 1)
    (loop while (and (< *iop-cycles* end) (= *iop-halt* 0)) do
      (when (>= *iop-cycles* *icnt-next*) (icnt-due))
      (if (= *iop-idle* 1)
          (cond ((and (logbitp 0 *iop-ictrl*) (/= (logand *iop-istat* *iop-imask*) 0)) (iop-idle-interrupt))
                ((/= (iop-best-ready) 0) (iop-schedule))
                (t (setq *iop-cycles* (min end (max *icnt-next* (+ *iop-cycles* 1))))))
          (let ((pc (logand (mips-pc cpu) #x1FFFFFFF)))
            (if (and (>= pc +iop-trap-base+) (< pc +iop-trap-end+))
                (iop-trap pc)
                (r3000a-sys-step cpu))
            (setq k (+ k 1) *iop-cycles* (+ *iop-cycles* 1)))))
    (setq *iop-bus* 0 *iop-insns* (+ *iop-insns* k))
    k))

(defun iop-call (addr a0 a1 sp n)
  "call the guest function at ADDR (a0, a1, its stack at SP) and run the IOP until it returns, N steps at most
   -> its result (v0), or #xFFFFFFFF with a word said when it did not return"
  (declare (type (unsigned-byte 32) addr a0 a1 sp n))
  (setq *iop-halt* 0)
  (iop-call-guest addr a0 a1 sp +iop-cont-test+)
  (iop-run n)
  (if (= *iop-halt* 1)
      (progn (setq *iop-halt* 0) *iop-result*)
      (progn (say 0 "iop: the call of " (hex addr 8) " did not return in " (udec n) " steps")
             #xFFFFFFFF)))
