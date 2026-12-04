;;;; a32x86.lisp - AArch32 on x86-64: the emitters, the conditions, the IT block, the step entries and the run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The glue of the AArch32 guest (src/isa/a32: A32, T32 and T16 on one
;;;; state) on the x86-64 host, with its register map (a32x86m.lisp); the
;;;; rest of src/rec is guest-neutral (docs/rec.md).
;;;;
;;;; A block is keyed by its address, its instruction set (the CPSR's T bit)
;;;; and ITSTATE, so the translator knows both when it translates (a block
;;;; entered in an IT block is another block). Through the block it follows
;;;; ITSTATE as the step does (it-advance, IT's own write: A32-IT-WRITTEN of
;;;; src/isel/a32x86.lisp), and writes the CPSR's IT bits only before an
;;;; interpreted instruction and at the block's end (rec-it-sync).
;;;;
;;;; A conditional instruction (A32's cond field, a Thumb branch's own, the
;;;; condition of an IT block) runs its plan for the condition AL behind a
;;;; test of the condition, itself a plan (A32-COND-PLANS: CONDITION-HOLDS of
;;;; state.lisp covered with x86 forms): TEST and JE over the instruction's
;;;; code. An instruction without a plan calls the interpreter's step entry
;;;; for it (rec_step_<set>_<index>), which tests its condition itself.
;;;;
;;;; The machine's run loop (src/sys/vita/cpu.lisp) steps through
;;;; CPU-STEPS, which this file redefines to run a block (CPU-STEPS below):
;;;; the HLE's thunks are addresses the loop dispatches before it runs
;;;; anything, so its calls and its thread switches see the state exact
;;;; between blocks.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.a32 :rec))

;;; ---- the emitters, from (a32-x86-tilings) ------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *a32-set-codes* '((isa.a32::a32 . 0) (isa.a32::t32 . 1) (isa.a32::t16 . 2))
    "the code of each instruction set in the recompiler's dispatch")

  (defun a32-set-name (isa) (string-downcase (symbol-name isa)))

  (defun a32-cond-pos (insn)
    "the position of INSN's cond field, or 255"
    (let ((f (find "COND" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
      (if f (second f) 255))))

(defmacro rec-state-off (slot)
  `(slot-offset arm ,(intern (symbol-name slot) :isa.a32)))
(defmacro rec-state-width (slot)
  (or (cdr (assoc slot isel::*a32-slots*)) (error "no AArch32 slot ~S" slot)))

(defmacro define-a32-emitters ()
  (let ((defs nil) (cases (list (list) (list) (list))) (count 0))
    (dolist (x (a32-x86-tilings))
      (destructuring-bind (name isa &rest variants) x
        (when (some #'variant-fits-p variants)
          (let* ((insn (find-insn isa name))
                 (code (cdr (assoc isa *a32-set-codes*)))
                 (fn (intern (format nil "REC-NATIVE/~A/~A" (symbol-name isa) (symbol-name name)) :rec)))
            (incf count)
            (push (gen-emitter fn insn variants) defs)
            (push `(,(insn-index insn) (,fn insn emit)) (nth code cases))))))
    `(progn
       ,@(nreverse defs)
       (defun rec-native-set (set idx insn emit)
         "the native emitter of instruction IDX of SET (0 A32, 1 T32, 2 T16)
          for the word INSN (EMIT: write its code, else count its
          registers) -> t, or nil: no plan or a guard fails"
         (declare (type u8 set) (type u32 idx insn))
         (case set
           ,@(loop for c below 3
                   collect `(,c (case idx ,@(sort (nth c cases) #'< :key #'car) (t nil))))
           (t nil)))
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (defun rec-covered-count () ,count)))))

(define-a32-emitters)

;; the conditions: (rec-cond/<c> emit) for c of 0 to 13 -> the register
;; holding 1 when the condition holds (EMIT), or the scratch registers it takes
(defmacro define-a32-conds ()
  (let ((defs nil) (cases nil))
    (dolist (c (a32-cond-plans*))
      (when (third c)
        (let ((fn (intern (format nil "REC-COND/~D" (first c)) :rec)))
          (push (gen-value-emitter fn (third c)) defs)
          (push `(,(first c) (,fn emit)) cases))))
    `(progn
       ,@(nreverse defs)
       (defun rec-cond-value (c emit)
         "the condition C's plan: with EMIT its code -> its register; else
          its scratch registers; 255 when it has none"
         (declare (type u32 c))
         (case c ,@(nreverse cases) (t 255))))))

(define-a32-conds)

;; the instructions' facts the translator needs, per set and index: where
;; the cond field is, whether it ends a block, the ITSTATE it writes
(defmacro define-a32-facts ()
  (destructuring-bind (ends its) (a32-rec-tables*)
    (flet ((insns (isa) (isa-insn-list isa)))
      `(progn
         (defun rec-cond-pos (set idx)
           "the position of the cond field of instruction IDX of SET, or 255"
           (declare (type u8 set) (type u32 idx))
           (case set
             ,@(loop for (isa . code) in *a32-set-codes*
                     collect `(,code
                               (case idx
                                 ,@(let ((by nil))
                                     (dolist (i (insns isa))
                                       (let ((p (a32-cond-pos i)))
                                         (unless (= p 255)
                                           (let ((e (assoc p by)))
                                             (if e (push (insn-index i) (cdr e)) (push (list p (insn-index i)) by))))))
                                     (mapcar (lambda (e) `(,(sort (cdr e) #'<) ,(car e))) by))
                                 (t 255))))
             (t 255)))
         (defun rec-ends-set-p (set idx)
           "may instruction IDX of SET write the next pc?"
           (declare (type u8 set) (type u32 idx))
           (case set
             ,@(loop for (isa . code) in *a32-set-codes*
                     collect `(,code
                               (case idx
                                 (,(sort (loop for n in (cdr (assoc isa ends)) collect (insn-index (find-insn isa n))) #'<) t)
                                 (t nil))))
             (t nil)))
         (defun rec-it-written (idx insn)
           "the ITSTATE T16 instruction IDX (the word INSN) writes, or #x100"
           (declare (type u32 idx insn) (ignorable insn))
           (case idx
             ,@(loop for (name . e) in its
                     collect (let ((i (find-insn 'isa.a32::t16 name)))
                               `(,(insn-index i)
                                 (let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn)))
                                               (insn-fields i))
                                   (declare (ignorable ,@(mapcar #'first (insn-fields i))))
                                   (wrap 8 ,e)))))
             (t #x100)))))))

(define-a32-facts)

;;; ---- decoding as the step does ------------------------------------------------------------

(defun rec-set-of (insn)
  "the instruction set of the word INSN in the block's mode: 0 A32, 1 T32, 2 T16"
  (declare (type u32 insn))
  (cond ((= *rec-thumb* 0) 0)
        ((> insn #xFFFF) 1)
        (t 2)))

(defun rec-decode (set insn)
  "INSN's index in SET, as the step decodes it (an A32 cond 1111 word among
   the unconditional encodings, exec.lisp)"
  (declare (type u8 set) (type u32 insn))
  (case set
    (0 (if (= (ash insn -28) 15) (a32-uncond-decode insn) (a32-decode insn)))
    (1 (t32-decode insn))
    (t (t16-decode insn))))

;;; ---- the state and the step entries ---------------------------------------------------------

(defun rec-fetch (addr)
  "the instruction at ADDR in the block's mode: an A32 word, a T16 halfword,
   or a T32 instruction (its first halfword the high bits)"
  (declare (type u64 addr))
  (if (= *rec-thumb* 0)
      (mem-read 32 addr :le)
      (let ((hw (mem-read 16 addr :le)))
        (if (>= (ash hw -11) #b11101)
            (logior (ash hw 16) (mem-read 16 (wrap 32 (+ addr 2)) :le))
            hw))))

(defun rec-insn-bytes (insn)
  (declare (type u32 insn))
  (if (= (rec-set-of insn) 2) 2 4))

(defun rec-gpr-off (g)
  "the offset of guest register G in the state"
  (declare (type u8 g))
  (+ (slot-offset arm r) (* 4 g)))

(defun rec-fpr-off (f)
  "the offset of D register F in the state"
  (declare (type u8 f))
  (+ (slot-offset arm d) (* 8 f)))

(defun rec-pc-off () (slot-offset arm pc))
(defun rec-npc-off () (slot-offset arm npc))

(defun rec-hook-p (insn) (declare (type u32 insn) (ignore insn)) nil)

(declaim (type u8 *rec-last-native*))
(defparameter *rec-last-native* 0 "1: the count pass found the last instruction native")

(defun rec-ends-block-p (insn)
  "after the count pass of INSN: a native instruction ends its block when
   its variant writes the next pc; an interpreted one when it may (its step
   leaves the block when it does)"
  (declare (type u32 insn))
  (if (= *rec-last-native* 1)
      (= *rec-writes-npc* 1)
      (let ((set (rec-set-of insn)))
        (rec-ends-set-p set (wrap 32 (rec-decode set insn))))))

;; the interpreter for one instruction, called from recompiled code: the
;; step of exec.lisp with the decoding done (its set and index known when
;; the block is translated), the IT block advanced after a Thumb
;; instruction; true when the block must be left (an exception, or the
;; instruction went elsewhere than the next one)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-step-name (i)
    (intern (format nil "REC-STEP/~A/~A" (symbol-name (insn-isa i)) (symbol-name (insn-name i))) :rec)))

(define-entry rec-step "rec_step" (cpu insn)
  (declare (type arm cpu) (type u32 insn) (ignore insn))
  (let ((pc (arm-pc cpu)))
    (arm-step cpu)
    (or (/= (arm-exc cpu) 0) (/= (arm-pc cpu) (wrap 32 (+ pc (if (logbitp 5 (arm-cpsr cpu)) 2 4)))))))

(defmacro define-a32-steps ()
  `(progn
     ,@(loop for (isa . code) in *a32-set-codes*
             append (loop for i in (isa-insn-list isa)
                          collect (let ((len (if (eq isa 'isa.a32::t16) 2 4)))
                                    `(define-entry ,(rec-step-name i)
                                         ,(format nil "rec_step_~A_~D" (a32-set-name isa) (insn-index i)) (cpu insn)
                                       (declare (type arm cpu) (type u32 insn))
                                       (with-isa (,isa)
                                         (let* ((pc (arm-pc cpu))
                                                ,@(unless (eq isa 'isa.a32::a32)
                                                    `((it (isa.a32::itstate)) (in-block (/= (logand it 15) 0)))))
                                           (step-begin ,len)
                                           (,(insn-fn i) cpu insn)
                                           (when (= (arm-exc cpu) 0)
                                             ,@(unless (eq isa 'isa.a32::a32)
                                                 `((when in-block (isa.a32::set-itstate (it-advance it)))))
                                             (step-end))
                                           (or (/= (arm-exc cpu) 0) (/= (arm-pc cpu) (wrap 32 (+ pc ,len))))))))))
     (defun rec-step-address (insn)
       "the interpreter entry for INSN in the block's mode: (cpu insn) -> true to leave the block"
       (declare (type u32 insn))
       (let ((set (rec-set-of insn)))
         (case set
           ,@(loop for (isa . code) in *a32-set-codes*
                   collect `(,code
                             (case (rec-decode set insn)
                               ,@(loop for i in (isa-insn-list isa)
                                       collect `(,(insn-index i) (entry-address ,(rec-step-name i))))
                               (t (entry-address rec-step)))))
           (t (entry-address rec-step)))))))

(define-a32-steps)

;;; ---- the translator's hooks (block.lisp) ------------------------------------------------------

(defun rec-block-begin (key)
  "a block's mode from its KEY: the address, the T bit at 32, ITSTATE at 33"
  (declare (type u64 key))
  (setq *rec-thumb* (ldb (byte 1 32) key)
        *rec-it-now* (ldb (byte 8 33) key)
        *rec-it-cpsr* *rec-it-now*)
  nil)

(defun rec-it-sync ()
  "the CPSR's IT bits = the ITSTATE the translation is at, when the code so
   far leaves another there"
  (when (/= *rec-it-now* *rec-it-cpsr*)
    (let ((it *rec-it-now*) (off (rec-state-off cpsr)))
      ;; IT[7:2] at 15-10, IT[1:0] at 26-25 (state.lisp)
      (rec-x86-ctx-imm (x86-form-index 'and.r/m32.imm32) off (wrap 32 (lognot #x0600FC00)))
      (when (/= it 0)
        (rec-x86-ctx-imm (x86-form-index 'or.r/m32.imm32) off
                         (logior (ash (ash it -2) 10) (ash (logand it 3) 25))))
      (setq *rec-it-cpsr* it)))
  nil)

(defun rec-block-end-sync (at) (declare (type u64 at) (ignore at)) (rec-it-sync))
(defun rec-outside-p (insn) (declare (type u32 insn) (ignore insn)) nil)

(defun rec-insn-done (insn fallback)
  "after INSN (FALLBACK 1: the interpreter ran it): ITSTATE follows, as the
   step advances it, or as IT writes it; an interpreted instruction, or IT,
   leaves it in the CPSR"
  (declare (type u32 insn) (type u8 fallback))
  (let* ((set (rec-set-of insn))
         (w (if (= set 2) (rec-it-written (wrap 32 (rec-decode set insn)) insn) #x100))
         (it *rec-it-now*)
         (new (cond ((/= w #x100) w)
                    ((/= (logand it 15) 0) (it-advance it))
                    (t it))))
    (when (or (= fallback 1) (/= w #x100)) (setq *rec-it-cpsr* new))
    (setq *rec-it-now* new)
    nil))

(declaim (type u32 *rec-cond-patch*))
(defparameter *rec-cond-patch* 0 "where the current instruction's JE rel32 is, 0: none")

(defun rec-insn-plan (at insn emit)
  "INSN at AT natively, under its condition: with EMIT its code (the test,
   then the plan for AL), else count its registers -> t, or nil when it has
   no plan (the interpreter's then)"
  (declare (type u64 at) (type u32 insn))
  (let* ((set (rec-set-of insn))
         (idx (wrap 32 (rec-decode set insn)))
         (pos (rec-cond-pos set idx))
         (in-it (and (/= set 0) (/= (logand *rec-it-now* 15) 0)))
         (c (cond ((/= pos 255) (ldb (byte 4 pos) insn))
                  (in-it (ash *rec-it-now* -4))
                  (t 14)))
         (word (if (/= pos 255) (dpb 14 (byte 4 pos) insn) insn)))
    (declare (type u32 c word) (type u8 pos))
    (setq *rec-itstate* (if in-it (logior #xE0 (logand *rec-it-now* 15)) 0))
    (setq *rec-writes-npc* 0)
    (cond ((not (rec-native-set set idx word nil)) nil)
          ((and (< c 14) (= (rec-cond-value c nil) 255)) nil)
          ((not emit)
           (when (< c 14) (rec-need-temps (rec-cond-value c nil)))
           t)
          (t
           (setq *rec-cond-patch* 0)
           (when (< c 14)
             ;; a skipped branch leaves the next pc the next instruction
             (when (= *rec-writes-npc* 1)
               (rec-store-pc (rec-npc-off) (+ at (if (= set 2) 2 4))))
             (let ((r (rec-cond-value c t)))
               (rec-x86 (x86-form-index 'test.r/m32.r32) r r 0 0)
               (rec-x86 (x86-form-index 'je.rel32) 0 0 0 0)
               (setq *rec-cond-patch* *rec-pos*)))
           (rec-native-set set idx word t)
           (when (/= *rec-cond-patch* 0)
             (let ((d (- *rec-pos* *rec-cond-patch*)) (p (- *rec-cond-patch* 4)))
               (dotimes (k 4) (setf (aref *rec-code* (+ p k)) (ldb (byte 8 (* 8 k)) d)))))
           t))))

(defun rec-count-one (insn)
  (declare (type u32 insn))
  (setq *rec-writes-npc* 0)
  (setq *rec-last-native* (if (rec-insn-plan *rec-insn-pc* insn nil) 1 0))
  nil)

(defun rec-emit-one (at i insn)
  "INSN at AT, the block's I-th: native, or through the interpreter -> true when native"
  (declare (type u64 at) (type u32 i insn))
  (if (rec-insn-plan at insn t)
      t
      (progn (rec-it-sync)
             (rec-emit-fallback at i insn)
             nil)))

;; a block of AArch32 code: uint32_t (*)(arm *cpu, uint8_t *mem) -> the
;; instructions run. A Lisp runs no machine code: the reference steps the
;; interpreter through the block's instructions with the block's exit rules
(defhost host-code-run ((entry u32) (cpu arm)) u32
  (rec-reference-run entry cpu))

(defun rec-key (cpu)
  "the key of the block at CPU's pc: the address, the T bit at 32, ITSTATE at 33"
  (declare (type arm cpu))
  (let ((cpsr (arm-cpsr cpu)))
    (logior (arm-pc cpu) (ash (ldb (byte 1 5) cpsr) 32)
            (ash (logior (ash (ldb (byte 6 10) cpsr) 2) (ldb (byte 2 25) cpsr)) 33))))

(defun rec-reference-run (entry cpu)
  (let* ((slot (rec-slot (rec-key cpu))) (len (aref *rec-len* slot)) (n 0))
    (unless (= (aref *rec-entry* slot) entry)
      (error "no block at ~X has entry ~D" (arm-pc cpu) entry))
    (loop
      (when (>= n len) (return n))
      (setq n (+ n 1))
      (when (rec-step cpu 0) (return n)))))

;;; ---- running --------------------------------------------------------------------------------

(defun rec-run-one (cpu max)
  "run the block at the pc when it fits in MAX (> 0) instructions, else one
   instruction -> the instructions run"
  (declare (type arm cpu) (type u64 max))
  (let ((pc (arm-pc cpu)))
    (if (and (= (ldb (byte 1 5) (arm-cpsr cpu)) 0) (/= (logand pc 3) 0))
        (progn (arm-step cpu) 1)        ; the step raises the PC alignment fault
        (let* ((slot (rec-lookup-key pc (rec-key cpu))) (len (aref *rec-len* slot)))
          (if (and (> len 0) (<= len max))
              (progn
                (setq *rec-entered* (+ *rec-entered* 1))
                (rec-count-run slot (host-code-run (aref *rec-entry* slot) cpu)))
              (progn (arm-step cpu) 1))))))

(declaim (type u8 *rec-enabled*))
(defparameter *rec-enabled* 1 "0: the machine interprets, as without src/rec")

;; the machine's step (src/sys/vita/cpu.lisp's CPU-STEPS: the ordinary
;; instructions at the pc) runs a block
(defmacro define-cpu-steps ()
  (let ((name (and (find-package :sys.vita) (find-symbol "CPU-STEPS" :sys.vita))))
    (when name
      `(defun ,name (cpu max)
         (declare (type arm cpu) (type u64 max))
         (if (= *rec-enabled* 0)
             (progn (arm-step cpu) 1)
             (rec-run-one cpu max))))))

(define-cpu-steps)
