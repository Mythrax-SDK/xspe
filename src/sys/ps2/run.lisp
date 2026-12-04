;;;; run.lisp - the PS2 machine's loop: the EE's instructions, its syscalls and interrupts, vertical blanks, timers, the IOP's answers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Time is the EE's clock on a virtual counter (*EE-CYCLES*): each
;;;; instruction counts +EE-CPI+ cycles (an approximation: the R5900's
;;;; caches, stalls and dual issue are not modelled). The events on it: the
;;;; vertical blank of NTSC (59.94 Hz: VBLANK start, INTC line 2, the GS's
;;;; VSINT and field, the picture; VBLANK end 22 lines later, line 3),
;;;; the timers' compares and overflows (io.lisp) and the kernel's alarms.
;;;; The EE runs in slices that end at the next event, at a syscall or an
;;;; exception; between slices interrupts are taken (kern.lisp) and the
;;;; IOP's queued answers delivered (iop.lisp); the IOP catches up to the
;;;; EE's clock at an eighth of it (IOP-CATCH-UP). While an INTC line waits for
;;;; its interrupt (io.lisp), a slice is one instruction. With no thread
;;;; ready and no handler running, the clock jumps to the next event.

(in-package :sys.ps2)

(defconstant +ee-cpi+ 2)
(defconstant +vblank-cycles+ 4920115)     ; 294 912 000 Hz / 59.94 Hz
(defconstant +vblank-len+ (* 22 18743))
(defconstant +slice+ 2000)                ; instructions in a slice at most: a device the EE programs
                                          ; during a slice (a timer, an interrupt mask) is seen at its end

(declaim (type (unsigned-byte 64) *next-vblank* *next-vblank-end* *vblanks* *ee-insns*)
         (type (unsigned-byte 8) *run-stop*))
(defparameter *next-vblank* +vblank-cycles+)
(defparameter *next-vblank-end* #xFFFFFFFFFFFFFFFF)
(defparameter *vblanks* 0)
(defparameter *ee-insns* 0)
(defparameter *run-stop* 0)               ; 0 running, 1 exit, 2 exception, 3 deadlock

(defun next-event ()
  (min *next-vblank* *next-vblank-end* (timers-next-event) (alarm-next-due)
       (if (intc-waiting-p) *intc-due* #xFFFFFFFFFFFFFFFF)))

(defun vblank-start ()
  (intc-raise 2)
  (when (= *iop-lle-on* 1) (iop-intc-raise 0))       ; the IOP's VBLANK start
  (icnt-vblank)
  (gs-vsync *gsm*)
  (unless (= *vsync-flag* 0)
    (poke32 *vsync-flag* 1))
  (unless (= *vsync-csr* 0)
    (let ((a (ee-addr *vsync-csr*)))
      (unless (= a 0) (ram-write64 a (gsm-csr *gsm*)))))
  (pad-update (wrap 32 (* 2 *vblanks*)))
  (when (= (ps2-picture) 1)
    (ps2-show))
  (setq *vblanks* (+ *vblanks* 1)
        *next-vblank-end* (+ *next-vblank* +vblank-len+)
        *next-vblank* (+ *next-vblank* +vblank-cycles+))
  nil)

(defun run-events ()
  "the events due by now"
  (when (>= *ee-cycles* *next-vblank*) (vblank-start))
  (when (>= *ee-cycles* *next-vblank-end*)
    (intc-raise 3)
    (when (= *iop-lle-on* 1) (iop-intc-raise 11))     ; the IOP's VBLANK end
    (setq *next-vblank-end* #xFFFFFFFFFFFFFFFF))
  (timers-update)
  (sif-deliver)
  nil)

(defun say-exception ()
  (let ((c *ee*))
    (say 0 "run: exception " (udec (mips-exc c)) " at pc " (hex (mips-pc c) 8) " insn "
         (hex (ram-read32 (ee-addr (mips-pc c))) 8) " ra " (hex (ldb (byte 32 0) (aref (mips-gpr c) 31)) 8)
         " thread " (udec *cur*))))

(defun ps2-run (insns-limit vblank-limit until)
  "run until INSNS-LIMIT instructions or VBLANK-LIMIT vertical blanks (0: none), the virtual
   clock UNTIL (cycles), the program's exit, an exception or a deadlock -> *RUN-STOP*"
  (declare (type (unsigned-byte 64) insns-limit vblank-limit until))
  (loop
    (when (or (/= *run-stop* 0) (= *kern-exit* 1)
              (and (/= insns-limit 0) (>= *ee-insns* insns-limit))
              (and (/= vblank-limit 0) (>= *vblanks* vblank-limit))
              (>= *ee-cycles* until))
      (when (= *kern-exit* 1) (setq *run-stop* 1))
      (return *run-stop*))
    (run-events)
    (kern-interrupts)
    (iop-catch-up)
    (if (or (/= *cur* 0) (= *in-irq* 1))
        (let* ((ev (min (next-event) until))
               (room (if (> ev *ee-cycles*) (floor (- ev *ee-cycles*) +ee-cpi+) 0))
               ;; one instruction at a time while INT0 waits: a read of I_STAT may bring it forward (io.lisp)
               (n (if (intc-waiting-p)
                      1
                      (max 1 (min +slice+ room (if (= insns-limit 0) +slice+ (max 1 (- insns-limit *ee-insns*)))))))
               (ran (isa.mips::r5900-run *ee* #xFFFFFFFF n)))
          (setq *ee-insns* (+ *ee-insns* ran) *ee-cycles* (+ *ee-cycles* (* ran +ee-cpi+)))
          (let ((exc (mips-exc *ee*)))
            (cond ((= exc 0))
                  ((= exc +exc-syscall+)
                   (setq *ee-cycles* (+ *ee-cycles* +ee-cpi+) *ee-insns* (+ *ee-insns* 1))
                   (kern-syscall))
                  (t (say-exception) (setq *run-stop* 2)))))
        (let ((ev (next-event)))
          (if (and (= ev #xFFFFFFFFFFFFFFFF) (= *iop-lle-on* 0))
              (progn (say 0 "run: deadlock: no thread is ready and no event will come")
                     (setq *run-stop* 3))
              ;; the EE idles: its clock goes on to its next event, or by a slice while the IOP has work
              (setq *ee-cycles* (max *ee-cycles* (min ev until (if (and (= *iop-lle-on* 1) (= *iop-idle* 0))
                                                                     (+ *ee-cycles* (* 8 +slice+))
                                                                     #xFFFFFFFFFFFFFFFF)))))))))

;; The IOP runs beside the EE at an eighth of its clock (36.864 MHz, [PS2TEK] "IOP"): before each slice of the
;; EE, it catches up to the EE's clock. Until modules run on it (*IOP-LLE-ON*), only its clock moves.

(defun iop-catch-up ()
  (let ((n (floor (- *ee-cycles* *iop-ee-mark*) 8)))
    (when (> n 0)
      (setq *iop-ee-mark* (+ *iop-ee-mark* (* 8 n)))
      (if (= *iop-lle-on* 1)
          (iop-run (min n #xFFFFFFFF))
          (setq *iop-cycles* (+ *iop-cycles* n)))))
  nil)
