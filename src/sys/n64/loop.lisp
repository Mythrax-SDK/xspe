;;;; loop.lisp - the N64's run loop: the CPU's steps, Count, the RSP in step, the devices' events, interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/core/n64.c (n64_step, n64_run_frame), include/
;;;; aether64/n64.h (n64_advance) and src/core/scheduler.c
;;;; (sched_dispatch).
;;;;
;;;; A step: an interrupt the CPU can take is taken (vr4300-interrupt-p,
;;;; vr4300-take-interrupt: the MI's line is Cause.IP2, mi.lisp; Count's
;;;; match IP7), else instructions run (CPU-STEPS: one, vr4300-step, or a
;;;; recompiled block; an exception one leaves in mips-exc is taken,
;;;; vr4300-take-exception, and one that the description refuses,
;;;; +exc-unsupported+, stops the run); then *CPI* PClocks per instruction
;;;; pass: Count advances (vr4300-count), the RSP runs as many (sp.lisp),
;;;; and the
;;;; events due run (RUN-EVENTS), each with *NOW* at its own deadline, in
;;;; the order of their deadlines. The RDP runs when its list's end is
;;;; written (dp.lisp), from the CPU or the RSP.
;;;;
;;;; Not described (a gap): the VR4300's cycles per instruction (its
;;;; pipeline, cache misses, the multiplier's and FPU's latencies). Each
;;;; instruction takes *CPI* PClocks (--cpi, 1 by default), so time runs
;;;; at the instruction count, not the console's.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defun run-event (slot)
  (declare (type u8 slot))
  (case slot
    (0 (vi-line-event))
    (1 (pi-dma-event))
    (2 (pi-io-event))
    (3 (si-dma-event))
    (t (ai-buffer-event)))
  nil)

(defun run-events ()
  "every event due at *NOW*, in deadline order, each with *NOW* at its deadline; then *NOW* back"
  (let ((target *now*))
    (declare (type u64 target))
    (loop
      (let ((slot 255) (at ev-never))
        (declare (type u8 slot) (type u64 at))
        (dotimes (i ev-count)
          (when (and (<= (aref *ev-at* i) target) (< (aref *ev-at* i) at))
            (setq at (aref *ev-at* i) slot i)))
        (when (= slot 255) (return))
        (setf (aref *ev-at* slot) ev-never)
        (setq *now* at)
        (run-event slot)))
    (setq *now* target)
    (sched-recompute))
  nil)

(defun n64-limits ()
  (when (or (and (/= *frame-limit* 0) (>= *frames* *frame-limit*))
            (and (/= *insn-limit* 0) (>= *insns* *insn-limit*)))
    (when (= *n64-stop* 0) (setq *n64-stop* 1)))
  nil)

(declaim (type u64 *trace-at* *trace-left*))
(defparameter *trace-at* 0)             ; --trace-at: the instruction count the trace starts at
(defparameter *trace-left* 0)           ; --trace: instructions still to print

(defun trace-line (cpu)
  "the instruction about to run: count, pc, its word (through vr4300-vtop), the pending exception"
  (let* ((pc (mips-pc cpu)) (p (vr4300-vtop cpu (wrap 64 (sext 32 pc)))))
    (say 0 "trace " (udec *insns*) " pc " (hex pc 8) " insn "
         (hex (if (< p #x100000000) (mips-bus-read32 (wrap 32 p)) 0) 8)
         " sr " (hex (aref (mips-cop0 cpu) 12) 8) " cause " (hex (aref (mips-cop0 cpu) 13) 8)
         " bad " (hex (aref (mips-cop0 cpu) 8) 8) " ra " (hex (wrap 32 (aref (mips-gpr cpu) 31)) 8)))
  (setq *trace-left* (- *trace-left* 1))
  nil)

(defun n64-exception (cpu)
  "take the exception the CPU's last instruction left in mips-exc, if any"
  (declare (type mips cpu))
  (when (/= (mips-exc cpu) 0)
    (vr4300-take-exception cpu)
    ;; a thing the CPU's description refuses (said, src/isa/mips/README.md): a fault
    (when (= (mips-exc cpu) +exc-unsupported+) (setq *n64-stop* 3)))
  nil)

;; The instructions at the pc: at most (N64-BUDGET cpu CPI) of them, each
;; exception taken -> how many ran. The interpreter steps one; the recompiler
;; (src/rec/mipsi386.lisp, loaded after this) redefines it to run a block,
;; which ends at the first exception.
(defun cpu-steps (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpi))
  (vr4300-step cpu)
  (n64-exception cpu)
  1)

(defun n64-budget (cpu cpi)
  "the instructions the CPU may run before something it would see happens:
   the next event, Count's match with Compare (IP7), the limits, a trace"
  (declare (type mips cpu) (type u32 cpi))
  (let* ((cycles (if (> *next-event* *now*) (- *next-event* *now*) 1))
         (n (if (= cpi 1) cycles (ceiling cycles cpi)))
         ;; Count is half the PClocks (vr4300-count): the cycles to its match
         (old (wrap 32 (ash (mips-cycles cpu) -1)))
         (to (wrap 32 (- (aref (mips-cop0 cpu) 11) old))))
    (declare (type u64 cycles n) (type u32 old to))
    (when (/= to 0)
      (let ((c (- (* 2 to) (logand (mips-cycles cpu) 1))))
        (declare (type u64 c))
        (setq n (min n (max 1 (if (= cpi 1) c (ceiling c cpi)))))))
    (when (/= *insn-limit* 0)
      (setq n (min n (if (> *insn-limit* *insns*) (- *insn-limit* *insns*) 1))))
    (when (/= *trace-left* 0) (setq n 1))
    (max 1 (min n #xFFFF))))

(defun n64-run ()
  "run the machine until a limit (*FRAME-LIMIT*, *INSN-LIMIT*): *N64-STOP* then says why"
  (let ((cpu *cpu*) (cpi *cpi*))
    (declare (type u32 cpi))
    (loop
      (when (/= *n64-stop* 0) (return))
      (when (and (/= *trace-left* 0) (>= *insns* *trace-at*)) (trace-line cpu))
      (let ((n 1))
        (declare (type u32 n))
        (if (vr4300-interrupt-p cpu)
            (vr4300-take-interrupt cpu)
            (setq n (cpu-steps cpu cpi)))
        ;; the time the N instructions took: Count, the RSP in step, the events
        (vr4300-count cpu (* n cpi))
        (rsp-advance (* n cpi))
        (setq *now* (+ *now* (* n cpi)) *insns* (+ *insns* n)))
      (when (>= *now* *next-event*)
        (run-events)
        (n64-limits))
      (when (and (/= *insn-limit* 0) (>= *insns* *insn-limit*)) (n64-limits))))
  nil)
