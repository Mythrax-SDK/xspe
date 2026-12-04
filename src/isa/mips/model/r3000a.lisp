;;;; r3000a.lisp - the MIPS model of the PS1's CPU (and of the PS2's IOP): an LSI CW33300, an R3000A core.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; MIPS I, 32-bit registers, little-endian [R3000] [PSXSPX]. What the PS1's
;;;; core implements or leaves out:
;;;;   :load-delay  a load's result is not seen by the next instruction (the
;;;;                load delay slot, [R3000] 2.5; state.lisp SET-GPR-LOAD,
;;;;                exec.lisp)
;;;;   :gte         coprocessor 2 is the Geometry Transformation Engine
;;;;                [PSXSPX] "GTE"
;;;; It has no FPU (coprocessor 1) and no TLB: the TLB instructions are
;;;; reserved instructions, and a coprocessor 1 or 3 instruction raises a
;;;; coprocessor unusable exception without its enable bit in SR
;;;; (cop0r3k.lisp).

(in-package :isa.mips)

(defmodel r3000a :family mips
  :doc "LSI CW33300 (R3000A core): the PS1's CPU and the PS2's IOP, MIPS I"
  :level 1
  :xlen 32
  :endian :little
  :features (:load-delay :gte))
(defisa r3000a :width 32 :endian :little :state mips :doc "MIPS, the model r3000a")
