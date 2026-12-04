;;;; vrn64.lisp - what the VR4300's recompiler (src/rec/mipsi386.lisp) takes from the N64 machine, for tests/rec/vrdiff.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after the MIPS files and before src/rec, in place of src/sys/n64:
;;;; the build's switches (an HLE build with the bus, not interpreted: the
;;;; machine's are tests/isa/mips/vrhle.lisp's but the interp switch), the
;;;; code lines (src/sys/n64/rdram.lisp), the run loop's budget and its
;;;; exception (loop.lisp), all as the machine has them but the budget,
;;;; which the test sets (*BUDGET*).

(in-package :core)

(defmodel build :family build :role :build :machine :n64 :mode :hle :features (:hle :mips-bus))

(defpackage :sys.n64
  (:use :cl :core :isa.mips))

(in-package :sys.n64)

(declaim (type u32 *rdram-size* *budget*) (type u64 *insns*))
(defparameter *rdram-size* (* 8 1024 1024))
(defparameter *insns* 0)
(defparameter *budget* 1 "what N64-BUDGET gives: the instructions the test lets the CPU run")

(defconstant +code-queue+ 64)
(declaim (type (simple-array u8 (32768)) *code-lines*) (type (simple-array u32 (64)) *code-dirty*)
         (type u8 *code-ndirty* *code-overflow*))
(defparameter *code-lines* (make-array 32768 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *code-dirty* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *code-ndirty* 0)
(defparameter *code-overflow* 0)

(defun n64-exception (cpu)
  (declare (type mips cpu))
  (when (/= (mips-exc cpu) 0) (vr4300-take-exception cpu))
  nil)

(defun n64-budget (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpu cpi))
  *budget*)

(defun cpu-steps (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpi))
  (vr4300-step cpu)
  (n64-exception cpu)
  1)
