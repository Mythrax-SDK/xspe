;;;; main.lisp - the PS2 as a program: boot a disc image or executable, run it, show its pictures.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS2's part of the emulator binary of XSPE_MACHINE=ps2 (docs/run.md,
;;;; "The PS2"); the command line's shared options, the run loop, the
;;;; control mode and save states are the run interface's
;;;; (src/run/machine.lisp). Here: its options, boot (load.lisp: SYSTEM.CNF's
;;;; BOOT2, or an ELF), a run to the next vertical blank (run.lisp) that
;;;; stops at the program's exit, an exception or a deadlock, its status and
;;;; summary lines (which start with "run:").

(defpackage :sys.ps2.main
  (:use :cl :core :lib :sys.ps2 :run))

(in-package :sys.ps2.main)

(declaim (type u64 *opt-interp* *opt-hashes* *opt-cards*))
(defparameter *opt-interp* 0)
(defparameter *opt-hashes* 0)
(defparameter *opt-cards* 0)

(define-machine-options "IMAGE: a PS2 disc image (.iso, or a .bin of 2352-byte sectors) or an ELF executable"
  (:flag "--frame-hashes" *opt-hashes* "say each new picture's size and hash")
  (:flag "--interp" *opt-interp* "interpret every instruction (always: no recompiler for the EE yet)")
  (:flag "--cards" *opt-cards* "memory cards in both slots: FS-ROOT/ps2/mcard0.bin, mcard1.bin"))

;; the machine's state, for save states: the EE, the GS, the VUs, the kernel
;; and IOP HLE, the devices; RAM in guest memory
(define-state :packages (:sys.ps2))

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 2) *kern-log* (wrap 32 *opt-log*)
        sys.ps2::*pic-log* (wrap 32 *opt-hashes*)))

(defun clock-usec () (floor sys.ps2::*ee-cycles* 294))

;;; ---- the run interface's hooks (src/run/machine.lisp) ----------------------------------------

(defun machine-size () (+ 640 (* 65536 448)))
(defun machine-frames () sys.ps2::*vblanks*)
(defun machine-clock () (clock-usec))
(defun machine-insns () sys.ps2::*ee-insns*)
(defun machine-peek (address) (declare (type u32 address)) (sys.ps2::mips-bus-read32-peek address))
(defun machine-loaded () (apply-options) nil)

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (let* ((p (stage-alloc 4096)) (n (host-arg *opt-image* p 4096))
         (r (if (<= n 0) fmt-e-io (ps2-boot-image p n))))
    (when (= r 0)
      (kern-boot sys.ps2::*elf-entry* sys.ps2::*elf-gp*)
      (sys.ps2::mc-reset)
      (when (= *opt-cards* 1)
        (sys.ps2::mc-open 0)
        (sys.ps2::mc-open 1)))
    r))

(defun machine-run (until)
  "at most to the next vertical blank (a pad script applies between them)"
  (declare (type u64 until))
  (let ((stop (sys.ps2::ps2-run *opt-insns* (+ sys.ps2::*vblanks* 1)
                                (if (= until #xFFFFFFFFFFFFFFFF) until (* 294 until)))))
    (cond ((= stop 0) +run-go+)
          ((= stop 1) +run-exit+)
          (t +run-fault+))))

(defun machine-status ()
  (say 0 "ok frame " (udec sys.ps2::*vblanks*) " insns " (udec sys.ps2::*ee-insns*)
       " pictures " (udec sys.ps2::*pictures*) " threads " (udec (sys.ps2::thr-count))))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (let ((g sys.ps2::*gsm*))
    ;; where the run ends: each processor's threads and what they wait on, the DMA and interrupt state
    (when (>= *opt-log* 1)
      (sys.ps2::kern-say-threads)
      (when (= sys.ps2::*iop-lle-on* 1) (sys.ps2::iop-say-threads))
      (host-write-string "run: intc I_STAT ") (host-write-hex sys.ps2::*intc-stat* 8)
      (host-write-string " I_MASK ") (host-write-hex sys.ps2::*intc-mask* 8)
      (host-write-string ", dmac D_STAT ") (host-write-hex (sys.ps2::d-stat) 8)
      (host-write-string ", CHCR of channels 0-9:")
      (dotimes (ch 10) (host-write-string " ") (host-write-hex (sys.ps2::d-chcr ch) 8))
      (host-newline))
    (say 0 "run: instructions " (udec sys.ps2::*ee-insns*) ", vblanks " (udec sys.ps2::*vblanks*)
         ", pictures " (udec sys.ps2::*pictures*) ", threads " (udec (sys.ps2::thr-count))
         ", syscalls " (udec sys.ps2::*kern-syscalls*))
    (say 0 "run: gs prims " (udec (isa.gs:gsm-prims g)) ", pixels " (udec (isa.gs:gsm-pixels g))
         ", transfers " (udec (isa.gs:gsm-xfers g)) ", dma quadwords " (udec sys.ps2::*dma-qwords*)
         ", vu1 programs " (udec (isa.vu:vu-programs sys.ps2::*vu1*))
         ", vu0 programs " (udec (isa.vu:vu-programs sys.ps2::*vu0*)))
    (say 1 "run: gs pmode " (hex (aref (isa.gs:gsm-priv g) 0) 8) " smode2 " (hex (aref (isa.gs:gsm-priv g) 2) 8)
         " dispfb1 " (hex (aref (isa.gs:gsm-priv g) 7) 16) " display1 " (hex (aref (isa.gs:gsm-priv g) 8) 16)
         " dispfb2 " (hex (aref (isa.gs:gsm-priv g) 9) 16) " display2 " (hex (aref (isa.gs:gsm-priv g) 10) 16))
    (say 1 "run: gs frame1 " (hex (aref (isa.gs:gsm-reg g) #x4C) 16) " frame2 " (hex (aref (isa.gs:gsm-reg g) #x4D) 16)
         " prim " (hex (aref (isa.gs:gsm-reg g) 0) 8) " scissor1 " (hex (aref (isa.gs:gsm-reg g) #x40) 16)
         " test1 " (hex (aref (isa.gs:gsm-reg g) #x47) 8) " xyoffset1 " (hex (aref (isa.gs:gsm-reg g) #x18) 16))
    (say 0 "run: todo calls " (udec *kern-todo*) ", unknown calls " (udec *kern-unknown*)
         ", iop calls " (udec sys.ps2::*iop-calls*) ", iop servers without HLE " (udec sys.ps2::*iop-unknown*))
    (if (= sys.ps2::*iop-modules* 0)
        (say 0 "run: iop modules loaded 0")
        (say 0 "run: iop modules loaded " (udec sys.ps2::*iop-modules*) ", the last "
             (text sys.ps2::*iop-last-module* sys.ps2::*iop-last-module-len*)))
    (unless (= sys.ps2::*iop-calls* 0)
      (say 0 "run: iop last call: server " (hex sys.ps2::*iop-last-sid* 8) " function " (hex sys.ps2::*iop-last-fn* 8)))
    (unless (= sys.ps2::*iop-io-unknown* 0)
      (say 0 "run: iop accesses to registers not modelled " (udec sys.ps2::*iop-io-unknown*)
           " (the first 16 said at --log 1)"))
    (unless (= sys.ps2::*iop-bind-none* 0)
      (say 0 "run: iop binds answered none " (udec sys.ps2::*iop-bind-none*) ", the first of server "
           (hex sys.ps2::*iop-bind-none-sid* 8)))
    (host-write-string "run: virtual ")
    (say-hundredths (floor (* (clock-usec) 100) 1000000))
    (host-write-string " s, real ")
    (say-hundredths (floor (* real-us 100) 1000000))
    (host-write-string " s; ")
    (host-write-udec (if (= real-us 0) 0 (floor sys.ps2::*ee-insns* real-us)))
    (host-write-string " M instructions/s; last picture hash ")
    (host-write-hex (ps2-frame-hash) 16)
    (host-newline)))

(define-machine-entry)
