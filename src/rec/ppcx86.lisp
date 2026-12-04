;;;; ppcx86.lisp - PowerPC on x86-64: the emitters, state, step entry and run loops.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The glue of the PowerPC guest (src/isa/ppc) on the x86-64 host, with
;;;; its register map (ppcx86m.lisp); the rest of src/rec (the code cache,
;;;; emission from plans, trampolines, the register map mechanism, blocks)
;;;; is guest-neutral.
;;;;
;;;; (rec-run cpu stop max) is a drop-in for (ppu-run cpu stop max)
;;;; (src/isa/ppc/exec.lisp), with the same contract: run until pc = STOP, an
;;;; exception is pending, or MAX instructions ran; -> the number run. It
;;;; runs recompiled blocks where that keeps the contract (STOP is not inside
;;;; the block, the block fits in what is left of MAX) and steps the
;;;; interpreter otherwise.

(in-package :rec)

;; the guest's names (its state, decoder and interpreter) in REC
(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.ppc :rec))

;;; ---- the emitters, from (ppu-x86-tilings) ------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppu-hook-p (insn)
    "does INSN call the HLE's hooks (sc, an HLE thunk)? Those come only first
     in a block: a run loop that dispatches them itself (the loader's) then
     sees each one before it runs a block"
    (let ((hooks (list (find-symbol "LV2-SYSCALL" :isa.ppc) (find-symbol "HLE-TRAP" :isa.ppc))))
      (some (lambda (w)
              (let ((k (car w)))
                (and (consp k) (eq (car k) :effect) (member (second k) hooks))))
            (ppu-writes insn))))

  (defun ppu-ends-block-p (insn)
    "does INSN (may) change the flow of control: write npc, or call the HLE?
     Ending blocks there only avoids translating dead code: any instruction
     that branches leaves the block at run time"
    (or (ppu-hook-p insn)
        (some (lambda (w)
                (let ((k (car w)))
                  (and (consp k) (eq (car k) :place) (consp (second k)) (eq (car (second k)) 'ppu-npc))))
              (ppu-writes insn)))))

;; the PPU state slots plans read and write (isel's *ppu-slots*): their
;; offsets in the state struct and widths
(defmacro rec-state-off (slot)
  `(slot-offset ppu ,(intern (symbol-name slot) :isa.ppc)))
(defmacro rec-state-width (slot)
  (or (cdr (assoc slot isel::*ppu-slots*)) (error "no PPU slot ~S" slot)))

(defmacro define-ppu-emitters ()
  (let ((defs nil) (cases nil) (names nil))
    (dolist (x (ppu-x86-tilings))
      (destructuring-bind (name &rest variants) x
        (when (some #'variant-fits-p variants)
          (let ((insn (find-insn 'ppu name))
                (fn (intern (format nil "REC-NATIVE/~A" (symbol-name name)) :rec)))
            (push (gen-emitter fn insn variants) defs)
            (push `(,(insn-index insn) (,fn insn emit)) cases)
            (push name names)))))
    (let ((enders (loop for i in (isa-insn-list 'ppu) when (ppu-ends-block-p i) collect (insn-index i)))
          (hooks (loop for i in (isa-insn-list 'ppu) when (ppu-hook-p i) collect (insn-index i))))
      `(progn
         ,@(nreverse defs)
         (defun rec-native (insn emit)
           "INSN's native emitter (EMIT: write its code, else count its
            registers) -> t, or nil: no plan or a guard fails"
           (declare (type u32 insn))
           (case (ppu-decode insn)
             ,@(sort cases #'< :key #'car)
             (t nil)))
         (defun rec-ends-block-p (insn)
           (declare (type u32 insn))
           (case (ppu-decode insn) (,enders t) (t nil)))
         (defun rec-hook-p (insn)
           (declare (type u32 insn))
           (case (ppu-decode insn) (,hooks t) (t nil)))
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (defun rec-covered-names () ',(reverse names)))))))

(define-ppu-emitters)

;;; ---- the state and the step entry ----------------------------------------------------

(defun rec-fetch (addr)
  (declare (type u64 addr))
  (mem-read 32 addr))

(defun rec-gpr-off (g)
  "the offset of guest GPR G in the PPU state"
  (declare (type u8 g))
  (+ (slot-offset ppu gpr) (* 8 g)))

(defun rec-fpr-off (f)
  "the offset of guest FPR F (its double's bits) in the PPU state"
  (declare (type u8 f))
  (+ (slot-offset ppu fpr) (* 8 f)))

(defun rec-pc-off () (slot-offset ppu pc))

;; the translator's hooks (block.lisp): every instruction is a word, the
;; PPU has one mode, no static state
(defun rec-insn-bytes (insn) (declare (type u32 insn) (ignore insn)) 4)
(defun rec-block-begin (key) (declare (type u64 key) (ignore key)) nil)
(defun rec-insn-done (insn fallback) (declare (type u32 insn) (type u8 fallback) (ignore insn fallback)) nil)
(defun rec-block-end-sync (at) (declare (type u64 at) (ignore at)) nil)
(defun rec-outside-p (insn) (declare (type u32 insn) (ignore insn)) nil)
(defun rec-count-one (insn) (declare (type u32 insn)) (rec-native insn nil))
(defun rec-emit-one (at i insn)
  "INSN at AT, the block's I-th: native, or through the interpreter -> true when native"
  (declare (type u64 at) (type u32 i insn))
  (if (rec-native insn t)
      t
      (progn (rec-emit-fallback at i insn) nil)))
(defun rec-npc-off () (slot-offset ppu npc))
;; the interpreter for one instruction, called from recompiled code: one
;; step at (ppu-pc cpu); true when the block must be left (an exception,
;; or the instruction went elsewhere than the next one). INSN is the word
;; at pc, decoded already.
(define-entry rec-step "rec_step" (cpu insn)
  (declare (type ppu cpu) (type u32 insn) (ignore insn))
  (let ((pc (ppu-pc cpu)))
    (ppu-step cpu)
    (or (/= (ppu-exc cpu) 0) (/= (ppu-pc cpu) (wrap 64 (+ pc 4))))))

;; The same for each instruction on its own: ppu-step with the decoding
;; done at translation time. A block's call to one is a direct call that
;; the host predicts, where rec-step's decoding switch was an indirect jump
;; it mostly did not.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-step-name (i)
    (intern (format nil "REC-STEP/~A" (symbol-name (insn-name i))) :rec)))

(defmacro define-ppu-steps ()
  `(progn
     ,@(loop for i in (isa-insn-list 'ppu)
             collect `(define-entry ,(rec-step-name i) ,(format nil "rec_step_~D" (insn-index i)) (cpu insn)
                        (declare (type ppu cpu) (type u32 insn))
                        (with-isa (ppu)
                          (let ((pc (ppu-pc cpu)))
                            (step-begin)
                            (,(insn-fn i) cpu insn)
                            (when (= (ppu-exc cpu) 0)
                              (step-end))
                            (or (/= (ppu-exc cpu) 0) (/= (ppu-pc cpu) (wrap 64 (+ pc 4))))))))
     (defun rec-step-address (insn)
       "the interpreter entry for INSN: (cpu insn) -> true to leave the block"
       (declare (type u32 insn))
       (case (ppu-decode insn)
         ,@(loop for i in (isa-insn-list 'ppu)
                 collect `(,(insn-index i) (entry-address ,(rec-step-name i))))
         (t (entry-address rec-step))))))

(define-ppu-steps)


;; a block of PPU code: uint32_t (*)(ppu *cpu, uint8_t *mem) -> the
;; instructions run. A Lisp runs no machine code: the reference interprets
;; the guest instructions the block was made from, with the block's exit
;; rules (rec-reference-run), which is what the code must do; so ECL and
;; ctil --eval agree with the compiled program, whose blocks are real x86-64.
(defhost host-code-run ((entry u32) (cpu ppu)) u32
  (rec-reference-run entry cpu))

;;; ---- run loops ------------------------------------------------------------------------

(defun rec-run-one (cpu stop max)
  "run the block at pc; when it would pass STOP or MAX (> 0), interpret its
   instructions up to them instead -> the instructions run"
  (declare (type ppu cpu) (type u64 stop) (type u32 max))
  (let* ((pc (ppu-pc cpu)) (slot (rec-lookup pc)) (len (aref *rec-len* slot)))
    (if (and (<= len max) (not (and (> stop pc) (< stop (+ pc (* 4 len))))))
        (progn
          (setq *rec-entered* (+ *rec-entered* 1))
          (rec-count-run slot (host-code-run (aref *rec-entry* slot) cpu)))
        ;; the block at each next address reaches at least as far as this
        ;; one, so it would not fit either: stepping here rather than through
        ;; the run loop translates none of them
        (let ((n 0))
          (declare (type u32 n))
          (loop
            (ppu-step cpu)
            (setq n (+ n 1))
            (when (or (>= n max) (>= n len) (= (ppu-pc cpu) stop) (/= (ppu-exc cpu) 0)
                      (/= (ppu-pc cpu) (wrap 64 (+ pc (* 4 n)))))
              (return n)))))))

(defun rec-run (cpu stop max)
  "ppu-run's contract, with recompiled blocks"
  (declare (type ppu cpu) (type u64 stop) (type u32 max))
  (let ((n 0))
    (declare (type u32 n))
    (loop
      (when (or (= (ppu-pc cpu) stop) (/= (ppu-exc cpu) 0) (>= n max)) (return n))
      (setq n (+ n (rec-run-one cpu stop (- max n)))))))

;; the reference of host-code-run (hosts.lisp): what the block's code does,
;; by the interpreter, for a Lisp that cannot run machine code
(defun rec-reference-run (entry cpu)
  (let* ((slot (rec-slot (ppu-pc cpu))) (len (aref *rec-len* slot)) (n 0))
    (unless (= (aref *rec-entry* slot) entry)
      (error "no block at ~X has entry ~D" (ppu-pc cpu) entry))
    (loop
      (when (>= n len) (return n))
      (setq n (+ n 1))
      (when (rec-step cpu 0) (return n)))))

;;; ---- the HLE scheduler's step ---------------------------------------------------------

(declaim (type u8 *rec-enabled*))
(defparameter *rec-enabled* 1 "0: the scheduler interprets, as without src/rec")

;; when the HLE is part of the build, its scheduler's step (sched-step, in
;; src/sys/ps3/lv2/sched.lisp: the ordinary instructions at pc) runs a block
(defmacro define-sched-step ()
  (let ((name (and (find-package :sys.ps3.lv2) (find-symbol "SCHED-STEP" :sys.ps3.lv2))))
    (when name
      `(defun ,name (cpu max)
         (declare (type ppu cpu) (type u64 max))
         (if (= *rec-enabled* 0)
             (progn (ppu-step cpu) 1)
             (rec-run-one cpu #xFFFFFFFFFFFFFFFF (min max #xFFFFFFFF)))))))

(define-sched-step)
