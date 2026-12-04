;;;; bus.lisp - a machine's memory map under the MIPS models' loads, stores and fetches (XSPE_MIPS_BUS).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after state.lisp and the model files (the flat definitions
;;;; below take the models' byte order) when the build's machine sets
;;;; XSPE_MIPS_BUS (src/isa/mips/files.cmake): a machine with devices in
;;;; the address space (the PS1's I/O at 1F801000h, its RAM mirrors and
;;;; scratchpad [PSXSPX] "Memory Map") routes every access of the models
;;;; through functions it defines again, instead of the flat guest memory
;;;; of src/core/mem.lisp. The memory (defmem mips, state.lisp) is declared
;;;; again here with the bus, before any DEFMIPS body expands, so core's mem
;;;; and set-mem in the instructions become
;;;;
;;;;   (mips-bus-read8 a) .. (mips-bus-read128 a)     -> the value, in MIPS-ORDER
;;;;   (mips-bus-write8 a lines) (mips-bus-write16 a lines)
;;;;   (mips-bus-write32 a v) .. (mips-bus-write128 a v)
;;;;
;;;; and the fetch of an instruction (exec.lisp MIPS-FETCH) becomes
;;;;
;;;;   (mips-bus-fetch32 a)                           -> the instruction word
;;;;
;;;; which is the 32-bit read until the machine defines it again: a machine
;;;; whose map answers a fetch and a load differently does (the PS1's
;;;; scratchpad holds data but is not executable, and a fetch's bus error is
;;;; IBE, not DBE; src/sys/ps1/bus.lisp).
;;;;
;;;; A narrow store (SB, SH) gives its bus write the data lines as the CPU
;;;; drives them, not the byte or halfword alone (state.lisp
;;;; SET-MEM-LANES, [MIPSIV] SB's dataword): LINES is the 32-bit word on the
;;;; data lines, the register shifted to A's byte lanes in the model's byte
;;;; order (LANE-SHIFT), with what the register's lower bits put on the
;;;; other lanes. The lanes of the access are A's low bits and the width.
;;;; Memory takes those lanes, (ldb (byte 8 (lane-shift 1 a)) lines); a
;;;; device that latches every data line takes the whole word (the N64's
;;;; RCP, src/sys/n64/bus.lisp).
;;;;
;;;; whose definitions below are the flat memory (what a build without a
;;;; bus has, so the ISA's tests print the same with it). They are declared
;;;; notinline: the machine's own definitions, loaded later, are the ones
;;;; ECL calls and ctil lowers (docs/lisp.md, "Packages"). The machine raises
;;;; a bus error by leaving +exc-ibe+ or +exc-dbe+ in mips-exc of the CPU
;;;; it runs (state.lisp).
;;;;
;;;; A build without XSPE_MIPS_BUS does not load this file: the semantics
;;;; then read the core memory directly, which is what isel's tiles match.

(in-package :isa.mips)

(declaim (notinline mips-bus-fetch32))
(declaim (notinline mips-bus-read8 mips-bus-read16 mips-bus-read32 mips-bus-read64 mips-bus-read128
                    mips-bus-write8 mips-bus-write16 mips-bus-write32 mips-bus-write64 mips-bus-write128))

;; the flat memory in the byte order of the build's models (MIPS-ORDER:
;; little for the PS1's and PS2's, big for the N64's)
(defun mips-bus-read8 (a) (declare (type u32 a)) (mem-read 8 a))
(defun mips-bus-read16 (a) (declare (type u32 a)) (with-isa (mips) (mem-read 16 a (mips-order))))
(defun mips-bus-read32 (a) (declare (type u32 a)) (with-isa (mips) (mem-read 32 a (mips-order))))
(defun mips-bus-read64 (a) (declare (type u32 a)) (with-isa (mips) (mem-read 64 a (mips-order))))
(defun mips-bus-read128 (a) (declare (type u32 a)) (with-isa (mips) (mem-read 128 a (mips-order))))

;; an instruction fetch: the 32-bit read, for a machine that does not tell them apart
(defun mips-bus-fetch32 (a) (declare (type u32 a)) (mips-bus-read32 a))

(defun mips-bus-write8 (a lines)
  (declare (type u32 a lines))
  (with-isa (mips) (mem-write 8 a (ldb (byte 8 (lane-shift 1 a)) lines)))
  nil)
(defun mips-bus-write16 (a lines)
  (declare (type u32 a lines))
  (with-isa (mips) (mem-write 16 a (ldb (byte 16 (lane-shift 2 a)) lines) (mips-order)))
  nil)
(defun mips-bus-write32 (a v) (declare (type u32 a) (type u32 v)) (with-isa (mips) (mem-write 32 a v (mips-order))) nil)
(defun mips-bus-write64 (a v) (declare (type u32 a) (type u64 v)) (with-isa (mips) (mem-write 64 a v (mips-order))) nil)
(defun mips-bus-write128 (a v) (declare (type u32 a) (type u128 v)) (with-isa (mips) (mem-write 128 a v (mips-order))) nil)

;; the memory again, through the bus: core's mem and set-mem of an N-bit
;; access are then (mips-bus-readN (wrap 32 a)) and (mips-bus-writeN (wrap 32
;; a) (wrap N v)) (state.lisp MIPS-MEM-BUS: an LLE build's VR4300 through its
;; data cache, whose lines are read and written here)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (setq *mips-bus* 'mips-bus))
(defmem mips :order (mips-order) :addr-width 32 :bus (mips-mem-bus))
