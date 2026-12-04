;;;; block.lisp - translating blocks, and the block table.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the guest provides (its pair glue, ppcx86.lisp, a32x86.lisp):
;;;; (rec-fetch addr) its instruction word at ADDR, (rec-insn-bytes insn) its
;;;; length, (rec-count-one insn) and (rec-emit-one at i insn) the first and
;;;; second pass of one instruction (its emitters, gen.lisp, or an
;;;; interpreter call: rec-emit-one -> true when native),
;;;; (rec-ends-block-p insn), (rec-hook-p insn) (an instruction its run loop
;;;; dispatches itself, which only starts a block), (rec-outside-p insn) (an
;;;; instruction no block holds: its run loop always steps it; a MIPS
;;;; branch, whose delay slot follows), (rec-block-begin key)
;;;; (the mode a block is translated in: a block is keyed by its address and
;;;; that key, which holds the address), (rec-insn-done insn fallback) (after
;;;; each instruction of a pass: its static state follows),
;;;; (rec-block-end-sync at) (the state made exact before the block's end,
;;;; AT the address after it),
;;;; and the hooks emit.lisp lists.
;;;;
;;;; A block is the straight run of guest instructions from its address up
;;;; to the first that may change the flow of control (rec-ends-block-p), at
;;;; most +rec-max-insns+. Its translation takes two passes: one counts the
;;;; guest GPRs the native instructions use and gives the most used ones the
;;;; alias registers, the other writes the code. Blocks are kept in a
;;;; hash table keyed by guest address and mode (rec-block-begin's key;
;;;; open addressing, linear probing): a block stays found as long as its
;;;; code is in the region, so it is translated once until the region or the
;;;; table is full, when everything is dropped. Guest code is assumed not to change once run (no invalidation
;;;; yet; rec-reset drops every block).

(in-package :rec)

(defconstant +rec-max-insns+ 64)
;; Every block in the region stays in the table, so each is translated once
;; per region: a game runs hundreds of thousands of block addresses, which
;; a table indexed by address bits cannot keep apart.
(defconstant +rec-slot-bits+ 20)
(defconstant +rec-slots+ (ash 1 +rec-slot-bits+))
;; at most half full, where a hit takes 1.5 probes on average; a full table
;; drops every block, as a full region does
(defconstant +rec-held-max+ (ash +rec-slots+ -1))

(declaim (type (simple-array u64 (1048576)) *rec-tag*)
         (type (simple-array u32 (1048576)) *rec-entry*)
         (type (simple-array u8 (1048576)) *rec-len*)
         (type (simple-array u64 (1048576)) *rec-mask*)
         (type u32 *rec-held*)
         (type u64 *rec-blocks* *rec-native* *rec-fallback* *rec-entered* *rec-ran* *rec-ran-native*
               *rec-resets*))

(defparameter *rec-tag* (make-array 1048576 :element-type '(unsigned-byte 64) :initial-element 0)
  "the key (the guest address, and its mode) + 1 of the block in each slot (0: none)")
(defparameter *rec-entry* (make-array 1048576 :element-type '(unsigned-byte 32) :initial-element 0)
  "the block's entry, an offset in the code region")
(defparameter *rec-len* (make-array 1048576 :element-type '(unsigned-byte 8) :initial-element 0)
  "the block's guest instructions")
(defparameter *rec-mask* (make-array 1048576 :element-type '(unsigned-byte 64) :initial-element 0)
  "which of the block's guest instructions are native (bit i: the i-th)")
(defparameter *rec-held* 0 "blocks in the table")
(defparameter *rec-resets* 0 "times the region or the table was full and every block was dropped")
(defparameter *rec-blocks* 0 "blocks translated")
(defparameter *rec-native* 0 "guest instructions translated to native code")
(defparameter *rec-fallback* 0 "guest instructions translated to interpreter calls")
(defparameter *rec-entered* 0 "blocks run")
(defparameter *rec-ran* 0 "guest instructions run by blocks")
(defparameter *rec-ran-native* 0 "of those, natively")

(defun rec-reset ()
  "drop every block"
  (dotimes (i +rec-slots+) (setf (aref *rec-tag* i) 0))
  (setq *rec-held* 0)
  (host-code-reset)
  nil)

(defun rec-drop (key)
  "forget the block of KEY, if there is one: its slot becomes a tombstone
   (tag 1, the key 0's, which no guest block has), which a probe passes
   over, so the blocks after it in their probe sequence stay found"
  (declare (type u64 key))
  (let ((slot (rec-slot key)))
    (when (= (aref *rec-tag* slot) (wrap 64 (+ key 1)))
      (setf (aref *rec-tag* slot) 1)))
  nil)

(defun rec-slot (key)
  "the slot of the block of KEY (its guest address, and its mode:
   rec-block-begin), or the empty slot it would take: probing from a
   multiplicative hash of the key from bit (rec-slot-shift) on (the
   instructions' alignment), so that code at any stride spreads over the
   table"
  (declare (type u64 key))
  (let ((s (ash (wrap 64 (* (ash key (- (rec-slot-shift))) #x9E3779B97F4A7C15)) (- +rec-slot-bits+ 64)))
        (tag (wrap 64 (+ key 1))))
    (declare (type u32 s))
    (loop
      (let ((at (aref *rec-tag* s)))
        (when (or (= at tag) (= at 0)) (return s)))
      (setq s (logand (+ s 1) (- +rec-slots+ 1))))))

(defun rec-translate (pc key)
  "translate the block at guest address PC, in the guest's mode KEY (its
   instruction set, its static state: rec-block-begin) -> its slot"
  (declare (type u64 pc key))
  (let ((n 0) (end nil) (at pc))
    (declare (type u32 n) (type u64 at))
    ;; pass 1: the block's extent and its register uses
    (dotimes (g (rec-ngprs)) (setf (aref *rec-uses* g) 0))
    (setq *rec-temps-max* 0)
    (rec-block-begin key)
    (loop
      (when (or end (>= n +rec-max-insns+)) (return))
      (let ((insn (rec-fetch at)))
        (if (or (and (> n 0) (rec-hook-p insn)) (rec-outside-p insn))
            (setq end t)                ; a hook starts its own block; no block holds an outside one
            (progn
              (setq *rec-insn-pc* at)
              (rec-count-one insn)
              (setq end (rec-ends-block-p insn))
              (rec-insn-done insn 0)
              (setq at (wrap 64 (+ at (rec-insn-bytes insn))) n (+ n 1))))))
    (rec-choose-hot)
    ;; pass 2: the code
    (rec-block-begin key)
    (let ((entry (rec-emit-prologue)) (mask 0))
      (declare (type u64 mask))
      (setq at pc)
      (dotimes (i n)
        (let ((insn (rec-fetch at)))
          (rec-begin-insn)
          (setq *rec-insn-pc* at)
          (if (rec-emit-one at i insn)
              (progn (setq *rec-native* (+ *rec-native* 1) mask (logior mask (ash 1 i)))
                     (rec-insn-done insn 0))
              (progn (setq *rec-fallback* (+ *rec-fallback* 1))
                     (rec-insn-done insn 1)))
          (setq at (wrap 64 (+ at (rec-insn-bytes insn))))))
      (rec-block-end-sync at)
      (rec-emit-end at n)
      (let ((code (if (>= *rec-held* +rec-held-max+) +code-full+ (host-code-commit *rec-code* *rec-pos*))))
        (when (= code +code-full+)
          (rec-reset)
          (setq *rec-resets* (+ *rec-resets* 1))
          (setq code (host-code-commit *rec-code* *rec-pos*)))
        ;; the slot after the reset, if any: the probe starts again in an empty table
        (let ((slot (rec-slot key)))
          (setf (aref *rec-tag* slot) (wrap 64 (+ key 1))
                (aref *rec-entry* slot) (+ code entry)
                (aref *rec-len* slot) n
                (aref *rec-mask* slot) mask)
          (setq *rec-held* (+ *rec-held* 1) *rec-blocks* (+ *rec-blocks* 1))
          slot)))))

(defun rec-count-run (slot n)
  "count a run of block SLOT that ran N guest instructions (the first N)"
  (declare (type u32 n))
  (setq *rec-ran* (+ *rec-ran* n)
        *rec-ran-native* (+ *rec-ran-native*
                            (logcount (if (>= n 64)
                                          (aref *rec-mask* slot)
                                          (logand (aref *rec-mask* slot) (- (ash 1 n) 1))))))
  n)

(defun rec-lookup-key (pc key)
  "the slot of the block at PC in the guest's mode KEY, translated if need be"
  (declare (type u64 pc key))
  (let ((slot (rec-slot key)))
    (if (= (aref *rec-tag* slot) (wrap 64 (+ key 1)))
        slot
        (rec-translate pc key))))

(defun rec-lookup (pc)
  "the slot of the block at PC (a guest of one mode: the key is the address)"
  (declare (type u64 pc))
  (rec-lookup-key pc pc))

