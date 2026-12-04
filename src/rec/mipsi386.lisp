;;;; mipsi386.lisp - the VR4300 on IA-32: the emitters, the state, the step entry and the N64's block runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The glue of the VR4300 (src/isa/mips, an N64 build) on the IA-32 host,
;;;; with its register map (mipsi386m.lisp); the rest of src/rec is
;;;; guest-neutral. The emitters come from the isel's plans
;;;; (src/isel/mipsi386.lisp, VR4300-I386-VARIANTS: a register as two
;;;; 32-bit halves); an instruction with none runs in the interpreter, called
;;;; from the block (emit.lisp, rec-emit-fallback).
;;;;
;;;; Blocks and the delay slot. A block is straight code: no block holds an
;;;; instruction that writes the flow of control (a branch, a jump, ERET:
;;;; npc, nnpc, the taken flag, the pc) or the system coprocessor's state
;;;; (MFC0, MTC0, the TLB's, CACHE): REC-OUTSIDE-P, from what each one
;;;; writes (its symexec). The run loop (sys.n64's CPU-STEPS, redefined
;;;; here) steps those itself, and the instruction in a delay slot too (bd:
;;;; the step before it branched), so a block always starts and ends with
;;;; npc = pc + 4 and nnpc = pc + 8, and Count is exact when an MFC0 reads
;;;; it. A block runs only from KSEG0 or KSEG1 code in RDRAM (an address
;;;; whose physical one the CPU's mapping does not change) and marks the
;;;; pages it read (sys.n64's *CODE-PAGES*): a write to one drops every
;;;; block before the next runs.

(in-package :rec)

;;; ---- the emitters, from (vr4300-i386-variants) ------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vr4300-writes-names (insn)
    "the symbol names in what INSN writes (its symexec), and in its places"
    (let ((out nil))
      (labels ((walk (x) (cond ((symbolp x) (pushnew (symbol-name x) out :test #'string=))
                               ((consp x) (walk (car x)) (walk (cdr x))))))
        (walk (mips-writes insn)))
      out))

  (defparameter *vr4300-outside-names*
    '("MIPS-NPC" "MIPS-NNPC" "MIPS-JMP" "MIPS-PC" "MIPS-COP0" "VR4300-COP0-WRITE" "VR4300-COP0-READ"
      "VR4300-PC-TARGET" "NULLIFY" "RAISE" "VR4300-TLB-WRITE" "VR4300-TLB-PROBE" "VR4300-CACHE-OP")
    "the places and functions whose mention puts an instruction outside the blocks (header);
     RAISE: an instruction that always raises (SYSCALL, BREAK) only ends a block")

  (defun vr4300-outside-p (insn)
    "does VR4300 instruction INSN write the flow of control or COP0's state
     (header), or have writes symexec cannot tell?"
    (multiple-value-bind (w traps) (mips-writes insn)
      (declare (ignore traps))
      (or (some (lambda (p) (eq (cdr p) :unknown)) w)
          (intersection (vr4300-writes-names insn) *vr4300-outside-names* :test #'string=)))))

(defmacro define-vr4300-emitters ()
  (let ((defs nil) (cases nil) (names nil) (outside nil))
    (dolist (i (isa-insn-list 'isa.mips::vr4300))
      (when (vr4300-outside-p i) (push (insn-index i) outside)))
    (dolist (x (vr4300-i386-variants 'isa.mips::vr4300))
      (destructuring-bind (name variants traps) x
        ;; a trap condition is the interpreter's (no plan tests one yet)
        (when (and variants (null traps) (some #'variant-fits-p variants))
          (let ((insn (find-insn 'isa.mips::vr4300 name))
                (fn (intern (format nil "REC-NATIVE/~A" (symbol-name name)) :rec)))
            (unless (member (insn-index insn) outside)
              (push (gen-emitter fn insn variants) defs)
              (push `(,(insn-index insn) (,fn insn emit)) cases)
              (push name names))))))
    `(progn
       ,@(nreverse defs)
       (defun rec-native (insn emit)
         "INSN's native emitter (EMIT: write its code, else count its
          registers) -> t, or nil: no plan or a guard fails"
         (declare (type u32 insn))
         (case (isa.mips::vr4300-decode insn)
           ,@(sort cases #'< :key #'car)
           (t nil)))
       (defun rec-outside-p (insn)
         (declare (type u32 insn))
         (case (isa.mips::vr4300-decode insn) (,outside t) (t nil)))
       (defun rec-ends-block-p (insn) (declare (type u32 insn) (ignore insn)) nil)
       (defun rec-hook-p (insn) (declare (type u32 insn) (ignore insn)) nil)
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (defun rec-covered-names () ',(reverse names))))))

(define-vr4300-emitters)

;;; ---- the state and the step entry ------------------------------------------------------------

(defun rec-phys (pc)
  "the physical address of PC when it is KSEG0 or KSEG1 code in RDRAM, else #xFFFFFFFF"
  (declare (type u64 pc))
  (let ((p (logand pc #x1FFFFFFF)))
    (if (and (>= pc #x80000000) (< pc #xC0000000) (< p sys.n64::*rdram-size*))
        p
        #xFFFFFFFF)))

(defun rec-fetch (addr)
  "the instruction word at ADDR (a block's: KSEG0 or KSEG1 code in RDRAM); its page marked"
  (declare (type u64 addr))
  (let ((p (rec-phys addr)))
    (if (= p #xFFFFFFFF)
        0
        (progn (setf (aref sys.n64::*code-lines* (ash p -8)) 1)
               (isa.mips::mips-bus-read32 p)))))

(defun rec-gpr-off (g)
  "the offset of guest GPR half G in the state: 0-31 a register's low word, 32-63 its high word"
  (declare (type u8 g))
  (if (< g 32)
      (+ (slot-offset isa.mips::mips isa.mips::gpr) (* 8 g))
      (+ (slot-offset isa.mips::mips isa.mips::gpr) (* 8 (- g 32)) 4)))

(defun rec-fpr-off (f) (declare (type u8 f)) (+ (slot-offset isa.mips::mips isa.mips::gpr) (* 8 f)))
(defun rec-pc-off () (slot-offset isa.mips::mips isa.mips::pc))
(defun rec-npc-off () (slot-offset isa.mips::mips isa.mips::npc))
(defun rec-nnpc-off () (slot-offset isa.mips::mips isa.mips::nnpc))
(defmacro rec-state-off (slot) (error "the VR4300's plans write no state slot (~S)" slot))
(defmacro rec-state-width (slot) (error "the VR4300's plans write no state slot (~S)" slot))

;; the translator's hooks (block.lisp): every instruction is a word, one
;; mode (the key is the address), no static state
(defun rec-insn-bytes (insn) (declare (type u32 insn) (ignore insn)) 4)
(defun rec-block-begin (key) (declare (type u64 key) (ignore key)) nil)
(defun rec-insn-done (insn fallback) (declare (type u32 insn) (type u8 fallback) (ignore insn fallback)) nil)
(defun rec-block-end-sync (at) (declare (type u64 at) (ignore at)) nil)
(defun rec-count-one (insn) (declare (type u32 insn)) (rec-native insn nil))
(defun rec-emit-one (at i insn)
  "INSN at AT, the block's I-th: native, or through the interpreter -> true when native"
  (declare (type u64 at) (type u32 i insn))
  (if (rec-native insn t)
      t
      (progn (rec-emit-fallback at i insn) nil)))

;; the interpreter for one instruction, called from recompiled code: one
;; step at (mips-pc cpu) (pc, npc and nnpc made exact by the block); true
;; when the block must be left (an exception, or the instruction went
;; elsewhere than the next one). INSN, the word, is decoded again by the step.
(define-entry rec-step "rec_step" (cpu insn)
  (declare (type isa.mips::mips cpu) (type u32 insn) (ignore insn))
  (let ((pc (isa.mips::mips-pc cpu)))
    (isa.mips::vr4300-step cpu)
    (or (/= (isa.mips::mips-exc cpu) 0) (/= (isa.mips::mips-pc cpu) (wrap 32 (+ pc 4))))))

(defun rec-step-address (insn)
  (declare (type u32 insn) (ignore insn))
  (entry-address rec-step))

;; a block of VR4300 code: uint32_t (*)(mips *cpu, uint8_t *mem) -> the
;; instructions run. A Lisp runs no machine code: the reference interprets
;; the instructions the block was made from, with its exit rules.
(defhost host-code-run ((entry u32) (cpu isa.mips::mips)) u32
  (rec-reference-run entry cpu))

(defun rec-reference-run (entry cpu)
  (let* ((slot (rec-slot (isa.mips::mips-pc cpu))) (len (aref *rec-len* slot)) (n 0))
    (unless (= (aref *rec-entry* slot) entry)
      (error "no block at ~X has entry ~D" (isa.mips::mips-pc cpu) entry))
    (loop
      (when (>= n len) (return n))
      (setq n (+ n 1))
      (when (rec-step cpu 0) (return n)))))

;;; ---- the N64's run loop ------------------------------------------------------------------------

(declaim (type u8 *rec-enabled*))
(defparameter *rec-enabled* 1 "0: the machine interprets, as without src/rec")
(declaim (type u64 *rec-idle* *rec-dropped*))
(defparameter *rec-dropped* 0 "code lines whose blocks were dropped (REC-CODE-CHECK)")
(defparameter *rec-idle* 0 "instructions of self-loops run at once (REC-SELF-LOOP-P)")

(defun rec-code-check ()
  "drop the blocks whose code may have changed (sys.n64's *CODE-DIRTY*): a
   block holds at most +REC-MAX-INSNS+ words, so those that start up to that
   far before a written line, through its end, in KSEG0 and KSEG1; every
   block when the queue overflowed"
  (when (/= sys.n64::*code-overflow* 0)
    (rec-reset)
    (dotimes (i 32768) (setf (aref sys.n64::*code-lines* i) 0))
    (setq sys.n64::*code-overflow* 0 sys.n64::*code-ndirty* 0 *rec-resets* (+ *rec-resets* 1)))
  (dotimes (k sys.n64::*code-ndirty*)
    (let* ((p (ash (aref sys.n64::*code-dirty* k) 8))
           (from (if (> p (* 4 +rec-max-insns+)) (- p (* 4 +rec-max-insns+)) 0)))
      (declare (type u32 p from))
      (loop for a of-type u32 from from below (+ p 256) by 4
            do (rec-drop (logior #x80000000 a))
               (rec-drop (logior #xA0000000 a)))
      (setq *rec-dropped* (+ *rec-dropped* 1))))
  (setq sys.n64::*code-ndirty* 0)
  nil)

;; The self-loop: a jump to its own address (J to itself, or BEQ r0, r0 with
;; offset -1: B .) whose delay slot is the canonical NOP (SLL r0, r0, 0, which
;; writes r0: nothing) leaves the state as it found it but for the pc's two
;; places and time: each pair of steps is the same. So the run loop runs an
;; even number of its instructions at once, as many as fit before the next
;; thing the CPU would see (N64-BUDGET): the same instructions, Count and
;; events as stepping them, in one step of the loop. A recognition of two
;; words, named here (CLAUDE.md: a pattern only where the description has
;; no rule; [OPTN64] core/hle/unit.s finds the same loops); what the words
;; do is the description's.
(defun rec-self-loop-p (pc)
  "is the code at PC (a block's: KSEG0 or KSEG1 in RDRAM) a self-loop (above)?"
  (declare (type u64 pc))
  (let ((p (rec-phys pc)))
    (and (/= p #xFFFFFFFF) (< (+ p 4) sys.n64::*rdram-size*)
         (let ((w (isa.mips::mips-bus-read32 p)))
           (and (or (= w #x1000FFFF) (= w (logior #x08000000 (logand (ash pc -2) #x3FFFFFF))))
                (= (isa.mips::mips-bus-read32 (+ p 4)) 0))))))

(defun rec-step-one (cpu)
  (declare (type isa.mips::mips cpu))
  (isa.mips::vr4300-step cpu)
  (sys.n64::n64-exception cpu)
  1)

;; sys.n64's CPU-STEPS (loop.lisp): a block at the pc when one may run there
;; and fits in the budget, else one step
(defun sys.n64::cpu-steps (cpu cpi)
  (declare (type isa.mips::mips cpu) (type u32 cpi))
  (let ((pc (isa.mips::mips-pc cpu)))
    (progn
      (cond ((or (= *rec-enabled* 0) (/= (isa.mips::mips-bd cpu) 0) (= (rec-phys pc) #xFFFFFFFF)) (rec-step-one cpu))
            ((rec-self-loop-p pc)
             (let ((n (logand (sys.n64::n64-budget cpu cpi) #xFFFFFFFE)))
               (if (= n 0) (rec-step-one cpu) (progn (setq *rec-idle* (+ *rec-idle* n)) n))))
            (t
             (rec-code-check)
             (let* ((slot (rec-lookup pc)) (len (aref *rec-len* slot)))
               (if (and (> len 0) (<= len (sys.n64::n64-budget cpu cpi)))
                   (let ((n (progn (setq *rec-entered* (+ *rec-entered* 1))
                                   (rec-count-run slot (host-code-run (aref *rec-entry* slot) cpu)))))
                     (sys.n64::n64-exception cpu)
                     n)
                   (rec-step-one cpu))))))))

(defun rec-summary ()
  "the recompiler's counts, after the run's summary"
  (host-write-string "rec: blocks ") (host-write-udec *rec-blocks*)
  (host-write-string " (") (host-write-udec *rec-native*) (host-write-string " native, ")
  (host-write-udec *rec-fallback*) (host-write-string " interpreter calls), resets ") (host-write-udec *rec-resets*)
  (host-write-string ", lines dropped ") (host-write-udec *rec-dropped*)
  (host-write-string "; ran ") (host-write-udec *rec-entered*) (host-write-string " blocks, ")
  (host-write-udec *rec-ran*) (host-write-string " instructions (") (host-write-udec *rec-ran-native*)
  (host-write-string " native), self-loops ") (host-write-udec *rec-idle*)
  (host-write-string ", stepped ") (host-write-udec (- sys.n64::*insns* (+ *rec-ran* *rec-idle*)))
  (host-newline)
  nil)
