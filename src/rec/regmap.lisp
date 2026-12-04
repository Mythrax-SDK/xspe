;;;; regmap.lisp - the host register map mechanism of recompiled code.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One table per guest says what every host register is for inside its
;;;; recompiled code (docs/rec.md); (define-regmap table) installs it, checks
;;;; it, and makes the run-time tables the emitter reads. The host is x86-64
;;;; or IA-32 (src/isel/host-x86.lisp's family): the table's :host says
;;;; which. Roles:
;;;;
;;;;   :membase    guest memory: the base of the flat mapping of the guest's
;;;;               address space (a one-level page table); loads and stores
;;;;               are [membase + address]
;;;;   :context    the runtime context: the guest state struct; guest
;;;;               registers that are not hot live there
;;;;   :gpr-alias  hot guest GPRs of a block, chosen per block by use count
;;;;   :vec-scratch  pinned for x86 forms that need a fixed vector operand
;;;;   :vec-alias  hot guest vector registers
;;;;   :scratch    the allocator's temporaries, dead at the end of each
;;;;               guest instruction, taken in this order (the caller-saved
;;;;               first: a block saves rbx and rbp only when it needs that
;;;;               many); rax and rdi are also the call sequence's
;;;;   :gpr-bits   (not a role) the width of a guest GPR in its state struct,
;;;;               64 when absent; a narrower one is loaded zero-extended
;;;;   :pc-bits    (not a role) the width of its pc and npc, 64 when absent
;;;;   :slot-shift (not a role) the block table hashes the block's key from
;;;;               this bit (the instructions' alignment; 2 when absent: words)
;;;;   :host       (not a role) :x86-64 (when absent) or :i386: the register
;;;;               names, the forms' widths and the calling convention (SysV
;;;;               AMD64: arguments in rdi, rsi; cdecl: on the stack)
;;;;   :gprs       (not a role) the guest GPR numbers the emitter places, 32
;;;;               when absent (a VR4300's on IA-32: 64, two halves each)
;;;;
;;;; On IA-32 there are 7 registers: no membase (a guest address's host
;;;; offset is the displacement's base, HOST-EA's window, or an access is a
;;;; call: the machine's bus), and the call sequence's registers are EAX
;;;; (the result) and those cdecl lets a callee clobber, EAX ECX EDX.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *rec-regmap* nil "the guest's register map: ((role register...) ...)")

  (defparameter *x86-gpr-names*
    '("RAX" "RCX" "RDX" "RBX" "RSP" "RBP" "RSI" "RDI" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15"))

  (defparameter *i386-gpr-names* '("EAX" "ECX" "EDX" "EBX" "ESP" "EBP" "ESI" "EDI"))

  ;; what a called C function must preserve: SysV AMD64, and cdecl (the
  ;; System V i386 ABI's)
  (defparameter *sysv-callee-saved* '("RBX" "RBP" "R12" "R13" "R14" "R15"))
  (defparameter *cdecl-callee-saved* '("EBX" "EBP" "ESI" "EDI"))

  (defun regmap-value (key default)
    "the guest's value KEY of the map (:gpr-bits: the width of its GPRs in
     its state, :pc-bits: of its pc and npc), DEFAULT when it gives none"
    (let ((e (assoc key *rec-regmap*))) (if e (second e) default)))

  (defun rec-host-key () (regmap-value :host :x86-64))

  (defun rec-i386-p () (eq (rec-host-key) :i386))

  (defun host-gpr-names () (if (rec-i386-p) *i386-gpr-names* *x86-gpr-names*))

  (defun host-callee-saved () (if (rec-i386-p) *cdecl-callee-saved* *sysv-callee-saved*))

  (defun host-reg-number (name)
    "the encoding number of host register NAME (a GPR or an xmm)"
    (let ((s (symbol-name name)))
      (or (position s (host-gpr-names) :test #'string=)
          (and (> (length s) 3) (string= (subseq s 0 3) "XMM") (parse-integer s :start 3))
          (error "~S is not a register of the host ~(~A~)" name (rec-host-key)))))

  (defun regmap (role)
    (or (cdr (assoc role *rec-regmap*)) (error "no register has role ~S" role)))

  (defun regmap-opt (role)
    "the registers of ROLE, nil when the map gives it none"
    (cdr (assoc role *rec-regmap*)))

  (defvar *rec-statics* nil
    "the guest's static values besides its fields and PC, which its plans
     and guards name, as ((symbol form) ...): FORM, a run-time global the
     translator sets, gives the value when an instruction is translated
     (AArch32's ITSTATE)")

  (defun regmap-numbers (role) (mapcar #'host-reg-number (regmap role)))

  ;; the map's invariants: the GPR roles do not overlap, the stack pointer
  ;; has none, the call sequence's registers are scratch (x86-64: rax, the
  ;; callee's address and the result, and rdi, the argument; IA-32: EAX
  ;; ECX EDX, which a cdecl callee may clobber)
  (defun check-regmap ()
   (let ((gprs (append (regmap-opt :membase) (regmap :context) (regmap :gpr-alias) (regmap :scratch))))
    (unless (member (rec-host-key) '(:x86-64 :i386))
      (error "*rec-regmap*: no host ~S" (rec-host-key)))
    (unless (or (rec-i386-p) (regmap-opt :membase))
      (error "*rec-regmap*: an x86-64 map needs a membase"))
    (unless (= (length (remove-duplicates (mapcar #'symbol-name gprs) :test #'string=)) (length gprs))
      (error "*rec-regmap*: a GPR has two roles"))
    (when (member (if (rec-i386-p) "ESP" "RSP") gprs :key #'symbol-name :test #'string=)
      (error "*rec-regmap*: the stack pointer has a role"))
    (dolist (r (if (rec-i386-p) '("EAX" "ECX" "EDX") '("RAX" "RDI")))
      (unless (member r (regmap :scratch) :key #'symbol-name :test #'string=)
        (error "*rec-regmap*: ~A must be scratch" r)))
    (when (< (length (regmap :scratch)) (if (rec-i386-p) 3 6))
      (error "*rec-regmap*: plans need at least ~D scratch registers" (if (rec-i386-p) 3 6))))))

(defmacro rec-reg (role &optional (i 0))
  "the number of the I-th register of ROLE (a constant)"
  (nth i (regmap-numbers role)))

(defmacro rec-ngprs ()
  "the guest GPR numbers the emitter places (a constant: 32, or 64 for
   registers in two halves)"
  (regmap-value :gprs 32))

(defmacro rec-word-bytes ()
  "the bytes of a host register (8 on x86-64, 4 on IA-32)"
  (if (rec-i386-p) 4 8))

(defmacro rec-gpr-bits ()
  "the width of a guest GPR in its state (a constant)"
  (regmap-value :gpr-bits 64))

(defmacro rec-slot-shift ()
  "the block table hashes a block's key from this bit on (the alignment of
   an instruction; 2 when the map gives none)"
  (regmap-value :slot-shift 2))

(defmacro rec-pc-bits ()
  "the width of the guest's pc and npc in its state (a constant)"
  (regmap-value :pc-bits 64))

(defmacro define-regmap (table)
  "install TABLE as the register map, check it, make its run-time tables"
  (setq *rec-regmap* table)
  (check-regmap)
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *rec-regmap* ',table)
       (check-regmap))
     (define-regmap-tables)))

(defmacro define-regmap-tables ()
  (let ((aliases (regmap-numbers :gpr-alias)) (scratch (regmap-numbers :scratch)))
    `(progn
       (defconstant +rec-nalias+ ,(length aliases))
       (defconstant +rec-nscratch+ ,(length scratch))
       ;; a bit per scratch register, to tell a temporary from an alias
       (defconstant +rec-scratch-mask+ ,(reduce #'logior (mapcar (lambda (r) (ash 1 r)) scratch)))
       ;; the callee-saved registers the trampoline saves, in push order
       (declaim (type (simple-array u8 (,(length (host-callee-saved)))) *rec-saved*)
                (type (simple-array u8 (,(length aliases))) *rec-alias-regs*)
                (type (simple-array u8 (,(length scratch))) *rec-scratch*))
       (defparameter *rec-saved*
         (make-array ,(length (host-callee-saved)) :element-type '(unsigned-byte 8)
                     :initial-contents ',(mapcar (lambda (s) (position s (host-gpr-names) :test #'string=))
                                                 (host-callee-saved))))
       (defparameter *rec-alias-regs*
         (make-array ,(length aliases) :element-type '(unsigned-byte 8) :initial-contents ',aliases))
       (defparameter *rec-scratch*
         (make-array ,(length scratch) :element-type '(unsigned-byte 8) :initial-contents ',scratch)))))

