;;;; verify.lisp - what every pair checks its plans with: one prover glue, one sampling verifier.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair gives, for a guest instruction, plans ((target . plan) ...): for
;;;; each place the instruction writes, a tree of host tiles meant to compute
;;;; it. A target names the place in the guest's state, read from the guest
;;;; ISA's declarations (docs/norm.md), never per pair:
;;;;
;;;;   (:gpr f) (:reg f)   the register of the GPR file (DEFREGS :role :gpr)
;;;;                       whose number is field f's value
;;;;   (:rf F n) (:rf F)   register n of file F, or the one register F
;;;;   (:slot s w)         the register s (a DEFREGS file of one register, or
;;;;                       DEFCONTROL's PC or NPC), w bits
;;;;   (:fpr n)            the PowerPC pair's name for (:rf fpr n)
;;;;   (:store)            memory
;;;;
;;;; PROVE-WRITES proves each plan equal to what the guest writes there
;;;; (prove.lisp), the plan read through the host's operand view (PLAN-EXPR's
;;;; OPERAND: x86-operand-value, insn-operand-value), each value compared at
;;;; the width its place declares.
;;;;
;;;; VERIFY-PLANS runs them instead, on random state: the guest instruction
;;;; by its interpreter function, on a state set through the declarations
;;;; (DEFREGS's files, DEFCONTROL's PC and NPC), and the plans by their tiles'
;;;; bodies (PLAN-EXPR, compiled once into a function of a state reader and
;;;; the fields), then compares the whole sampled state: what the plans write
;;;; and that nothing else moved, the bytes stored, and that a trap happens
;;;; exactly when the guest raises (DEFEXCEPTIONS's place changes). A sample:
;;;;
;;;;   - the fields: the assumed ones, the others random, drawn again (up to
;;;;     256 times) until the guards hold; the PC random, NPC the next
;;;;     instruction's address;
;;;;   - the GPRs 1 .. n+1, n the number of the ISA's register field names
;;;;     (GUEST-ASSUMPTIONS gives them 1 .. n; one more, which no field
;;;;     names, must stay as it was; the whole file for an ISA with no
;;;;     register fields, the 6502), random, and register 0 unless the file
;;;;     hard-wires it; a register an access's address reads holds an address
;;;;     in memory (*VERIFY-BASE* plus 8 k, misaligned one sample in four;
;;;;     any value two samples in eight), every other sample the two lowest
;;;;     source registers one value (equal operands: compares, carries);
;;;;   - the pair's other state (SLOTS, FILES) random; the bytes every access
;;;;     touches random, a load reading them.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(state-width target-width prove-write prove-writes guest-accesses verify-plans))

  (defun gpr-file (isa)
    "ISA's GPR file (DEFREGS :role :gpr)"
    (or (find :gpr (core::find-regs isa) :key #'core::rf-role)
        (error "~S declares no file with :role :gpr (DEFREGS)" isa)))

  (defun state-width (isa name)
    "the width of ISA's register NAME (any package): its DEFREGS file's, for
     ISA's model, or DEFCONTROL's address width for PC and NPC"
    (let ((f (core::regs-file isa name nil)) (c (find-control isa nil)))
      (cond (f (let ((core::*isa-context* isa)) (core::static-value (core::rf-width f) nil)))
            ((and c (member (symbol-name name) '("PC" "NPC") :test #'string=)) (getf c :addr-width))
            (t (error "~S declares no register ~S: no DEFREGS file, and not PC or NPC of its DEFCONTROL"
                      isa name)))))

  (defun target-width (isa target)
    "the width of the place TARGET (header) names in ISA's state"
    (ecase (car target)
      ((:gpr :reg) (state-width isa (core::rf-name (gpr-file isa))))
      (:rf (state-width isa (second target)))
      (:fpr (state-width isa :fpr))
      (:slot (third target))
      (:field (fourth target))))

  (defun host-plan-expr (plan host &rest keys)
    "PLAN-EXPR of PLAN with HOST's (a table) tiles, a search's included, and
     operand view; KEYS as PLAN-EXPR's"
    (apply #'plan-expr plan (funcall (host-entry host :search-tiles (host-entry host :tiles)))
           (host-entry host :operand) keys))

  (defun prove-write (target guest plan &key host fields slots assume isa)
    "-> the status of one write: GUEST, what ISA's instruction writes to
     TARGET, against PLAN made of HOST's (a table) tiles, seen through its
     operand view; for every value of FIELDS ((name . width) ...), of ISA's
     registers ((:slot s) leaves: SLOTS, ((name . width) ...)) and of memory,
     where ASSUME holds"
    (let ((operand (host-entry host :operand))
          (host (catch 'unprovable (host-plan-expr plan host))))
      (cond ((and (consp host) (eq (car host) :unsupported)) host)
            ((eq (car target) :store)
             (prove-store-same guest host :fields fields :slots slots :assume assume :isa isa
                                          :reg-width (target-width isa '(:gpr nil))))
            (t
             (let ((w (target-width isa target)))
               (prove-same `(wrap ,w ,guest) `(wrap ,w ,(funcall operand :i64 host))
                           :fields fields :slots slots :assume assume :isa isa
                           :reg-width (target-width isa '(:gpr nil))))))))

  (defun prove-writes (writes plans &rest keys &key host fields slots assume isa)
    "-> (:proved), or the status of the first of PLANS ((target . plan) ...)
     not proved equal to its write in WRITES ((target . expr) ..., the same
     targets in the same order); KEYS as PROVE-WRITE's"
    (declare (ignore host fields slots assume isa))
    (or (loop for (target . plan) in plans
              for w in writes
              for r = (apply #'prove-write target (cdr w) plan keys)
              unless (eq (car r) :proved) return r)
        (list :proved)))

  ;; ---- the sampling verifier -----------------------------------------------------

  (defun guest-accesses (x)
    "the (mem-read n a) and (mem-write n a v) forms in X"
    (cond ((atom x) nil)
          ((and (member (car x) '(mem-read mem-write)) (consp (cdr x)) (consp (cddr x))) (list x))
          (t (append (guest-accesses (car x)) (guest-accesses (cdr x))))))

  (defun register-fields-read (x fields)
    "the FIELDS that X reads as GPR numbers, (:reg f)"
    (let ((out nil))
      (labels ((walk (y)
                 (when (consp y)
                   (if (and (eq (car y) :reg) (member (second y) fields))
                       (pushnew (second y) out)
                       (progn (walk (car y)) (walk (cdr y)))))))
        (walk x))
      out))

  (defun place-function (form &optional args)
    "-> FORM, a place of a guest's state over a variable named CPU (DEFREGS's,
     DEFCONTROL's, DEFEXCEPTIONS's), as a reader (state ,@ARGS) and a writer
     (state ,@ARGS value)"
    (let ((cpu (labels ((find-cpu (x)
                          (cond ((and x (symbolp x) (string= (symbol-name x) "CPU")) x)
                                ((consp x) (or (find-cpu (car x)) (find-cpu (cdr x)))))))
                 (or (find-cpu form) (error "the place ~S reads no state named CPU" form)))))
      (values (eval `(function (lambda (,cpu ,@args) (declare (ignorable ,@args)) ,form)))
              (eval `(function (lambda (,cpu ,@args v) (declare (ignorable ,@args)) (setf ,form v)))))))

  (defvar *state-access* (make-hash-table :test 'equal) "(isa . name) -> (reader . writer)")

  (defun state-access (isa name)
    "-> a reader (state n) and a writer (state n value) of register n of
     ISA's NAME (any package; n is ignored for one register): a DEFREGS file,
     or DEFCONTROL's PC or NPC"
    (let* ((key (cons isa (symbol-name name))) (hit (gethash key *state-access*)))
      (if hit
          (values (car hit) (cdr hit))
          (let* ((f (core::regs-file isa name nil)) (c (find-control isa nil))
                 (form (cond ((and f (core::rf-count f)) `(aref (,(core::rf-slot f) cpu) n))
                             (f `(,(core::rf-slot f) cpu))
                             ((and c (member (symbol-name name) '("PC" "NPC") :test #'string=))
                              (getf c (intern (symbol-name name) :keyword)))
                             (t (error "~S declares no register ~S: no DEFREGS file, and not PC or NPC of its DEFCONTROL"
                                       isa name)))))
            (multiple-value-bind (r w) (place-function form '(n))
              (setf (gethash key *state-access*) (cons r w))
              (values r w))))))

  (defun state-reads (x isa)
    "X with each read of ISA's state, (:reg f) (:rf F n) (:rf F) (:slot s)
     (:fpr n) (:flag F f [i]), a call (funcall %state name n) of the state
     reader %STATE; a read of the pc (DEFCONTROL's :pc place, which a
     guest's address can read: AArch32's literal loads) the variable PC,
     the sample's pc"
    (let ((gpr (core::rf-name (gpr-file isa)))
          (pc-place (getf (find-control isa nil) :pc)))
      (labels ((walk (y)
                 (cond ((atom y) y)
                       ((eq (car y) 'quote) y)
                       ((and pc-place (equal y pc-place)) 'pc)
                       ((eq (car y) :reg) `(funcall %state ',gpr ,(walk (second y))))
                       ((eq (car y) :fpr) `(funcall %state :fpr ,(walk (second y))))
                       ((eq (car y) :slot) `(funcall %state ',(second y) 0))
                       ((eq (car y) :rf) `(funcall %state ',(second y) ,(if (cddr y) (walk (third y)) 0)))
                       ((eq (car y) :flag)
                        (multiple-value-bind (w pos) (field-position isa y)
                          (unless w (error "~S declares no field ~S" isa y))
                          `(ldb (byte ,w ,(walk pos)) (funcall %state ',(second y) 0))))
                       (t (mapcar #'walk y)))))
        (walk x))))

  (defun state-function (x isa args)
    "X, an expression of ISA's state and of the variables ARGS, as a function
     of a state reader (name n) and ARGS' values; :none where X throws
     UNCOVERED (a static choice no plan covers)"
    (eval `(function (lambda (%state ,@args)
                       (declare (ignorable %state ,@args))
                       (catch 'uncovered ,(state-reads x isa))))))

  (defparameter *verify-base* #x100000
    "where a register an access's address reads points, in VERIFY-PLANS's samples")

  (defun verify-plans (insn plans samples &key guards assume traps host (image #'identity) slots files
                                                statics slot-value bytes registers)
    "-> how many of SAMPLES random runs (header) of guest instruction INSN
     its PLANS ((target . plan) ..., of HOST's tiles: a host table) do alike,
     and how many the plans applied to (a static choice may leave the
     instruction to the interpreter). ASSUME: the fields' fixed values;
     GUARDS: the field tests the plans hold under; TRAPS: the plans' trap
     conditions (each 1 when the guest raises); IMAGE: a guest register's
     value as the host holds it; SLOTS ((name . width) ...) and FILES
     (names): the other state the plans read or write; STATICS ((name .
     value) ...): values the plans and the guards hold besides the fields
     (a guest's static state, AArch32's ITSTATE); SLOT-VALUE (name value)
     -> the sampled value of slot NAME made to agree with them; BYTES: the
     instruction's length, for an ISA of variable length; REGISTERS: the
     GPRs sampled (1 to REGISTERS), for an ISA whose register fields are
     not all fields of its instructions (read through a variable)"
    (let* ((isa (insn-isa insn))
           (gpr (gpr-file isa)) (gname (core::rf-name gpr)) (gw (state-width isa gname))
           ;; an ISA without register fields (the 6502's A, X, Y): its whole file
           (nregs (or registers
                      (if (register-field-names isa)
                          (1+ (length (register-field-names isa)))
                          (1- (core::rf-count gpr)))))
           (zero (core::rf-zero gpr))
           (control (find-control isa))
           ;; a sample's pc: a multiple of the instruction size: an explicit
           ;; BYTES, else the control's, else 2 bytes (the smallest unit, for a
           ;; variable-length ISA: the 680x0's)
           (bytes (or bytes (let ((b (getf control :insn-bytes))) (if (integerp b) b 2))))
           (fields (mapcar #'first (insn-fields insn)))
           (args (append (cons 'pc fields) (mapcar #'car statics)))
           (plan-fns (mapcar (lambda (w)
                               (state-function (host-plan-expr (cdr w) host
                                                               :uncovered '(throw 'uncovered :none) :traps t)
                                               isa args))
                             plans))
           (writes (guest-writes insn assume))
           (accesses (guest-accesses writes))
           (span-fns (mapcar (lambda (m) (cons (state-function (third m) isa args) (floor (second m) 8))) accesses))
           (address-fields (register-fields-read (mapcar #'third accesses) fields))
           (source-fields (register-fields-read (mapcar #'cdr writes) fields))
           (guard-fn (state-function `(and ,@guards) isa args))
           (trap-fn (and traps (state-function `(or ,@(mapcar (lambda (tr) `(= ,tr 1)) traps)) isa args)))
           (exc (find-exceptions isa nil))
           (exc-read (and exc (place-function (core::exct-place exc))))
           (ld (getf control :load-delay))
           (ld-reg (and ld (place-function (getf ld :reg))))
           (ld-val (and ld (place-function (getf ld :value))))
           (make (symbol-function (find-symbol (concatenate 'string "MAKE-" (symbol-name (core::isa-key isa)))
                                               (symbol-package (core::isa-key isa)))))
           (gpr-ref (state-access isa gname))
           (ok 0) (applied 0))
      (multiple-value-bind (pc-ref pc-set) (state-access isa 'pc)
        (declare (ignore pc-ref))
        (dotimes (s samples (values ok applied))
          (let* ((fv (flet ((draw () (mapcar (lambda (f) (let ((a (assoc (first f) assume)))
                                                           (if a (cdr a) (rnd (third f)))))
                                             (insn-fields insn))))
                       (let ((vs (draw)))
                         (dotimes (i 256 vs)
                           (when (apply guard-fn nil 0 (append vs (mapcar (function cdr) statics))) (return vs))
                           (setq vs (draw))))))
                 (pc (+ #x10000 (* bytes (rnd 16))))
                 (vals (append (cons pc fv) (mapcar #'cdr statics)))
                 (field-reg (lambda (f) (nth (position f fields) fv)))
                 (regs (loop for r from 1 to nregs collect (cons r (rnd gw))))
                 (addr-regs (remove 0 (mapcar field-reg address-fields)))
                 (regs (if (< (mod s 8) 6)
                           (mapcar (lambda (r)
                                     (if (member (car r) addr-regs)
                                         (cons (car r) (+ *verify-base* (* 8 (ldb (byte 4 0) (cdr r)))
                                                          (if (= (mod s 4) 3) (1+ (ldb (byte 1 4) (cdr r))) 0)))
                                         r))
                                   regs)
                           regs))
                 (src (sort (remove 0 (remove-duplicates (mapcar field-reg source-fields))) #'<))
                 (regs (if (and (oddp s) (cdr src))
                           (let ((v (cdr (assoc (first src) regs))))
                             (mapcar (lambda (r) (if (= (car r) (second src)) (cons (car r) v) r)) regs))
                           regs))
                 (regs (if zero (cons (cons zero 0) regs) (cons (cons 0 (rnd gw)) regs)))
                 (sl (mapcar (lambda (x)
                               (let ((v (if (string= (symbol-name (car x)) "NPC") (+ pc bytes) (rnd (cdr x)))))
                                 (cons (car x) (if slot-value (funcall slot-value (car x) v) v))))
                             slots))
                 (fl (loop for name in files
                           append (let ((w (state-width isa name)))
                                    (loop for r below (core::rf-count (core::regs-file isa name))
                                          collect (cons (cons name r) (rnd w))))))
                 ;; every sampled register: ((name . n) . value), names as strings
                 (state (append (mapcar (lambda (r) (cons (cons (symbol-name gname) (car r)) (cdr r))) regs)
                                (mapcar (lambda (x) (cons (cons (symbol-name (car x)) 0) (cdr x))) sl)
                                (mapcar (lambda (x) (cons (cons (symbol-name (caar x)) (cdar x)) (cdr x))) fl)))
                 (guest-view (lambda (name n)
                               (let ((hit (assoc (cons (symbol-name name) n) state :test #'equal)))
                                 (unless hit (error "~A ~D is read but not sampled (VERIFY-PLANS's SLOTS, FILES)" name n))
                                 (cdr hit))))
                 (host-view (lambda (name n)
                              (let ((v (funcall guest-view name n)))
                                (if (string= (symbol-name name) (symbol-name gname)) (funcall image v) v))))
                 (spans (mapcar (lambda (sp) (cons (ldb (byte 32 0) (apply (car sp) guest-view vals)) (cdr sp)))
                                span-fns))
                 (cpu (funcall make)))
            (labels ((span-bytes ()
                       (mapcar (lambda (sp) (loop for i below (cdr sp) collect (mem-read 8 (+ (car sp) i)))) spans))
                     (restore (bytes)
                       (loop for sp in spans for bs in bytes
                             do (loop for b in bs for i from 0 do (mem-write 8 (+ (car sp) i) b))))
                     (actual (key)
                       (let ((name (car key)) (n (cdr key)))
                         (if (and (string= name (symbol-name gname)) ld-reg (eql (funcall ld-reg cpu) n))
                             (funcall ld-val cpu)
                             (funcall (state-access isa (intern name :keyword)) cpu n)))))
              (dolist (sp spans)
                (dotimes (i (cdr sp)) (mem-write 8 (+ (car sp) i) (rnd 8))))
              (dolist (r regs) (unless (eql (car r) zero) (funcall (nth-value 1 (state-access isa gname)) cpu (car r) (cdr r))))
              (dolist (x sl) (funcall (nth-value 1 (state-access isa (car x))) cpu 0 (cdr x)))
              (dolist (x fl) (funcall (nth-value 1 (state-access isa (caar x))) cpu (cdar x) (cdr x)))
              (funcall pc-set cpu 0 pc)
              ;; the plans first: a load reads the bytes before a store of the guest's moves them
              (let* ((*host-trapped* nil)
                     (results (loop for w in plans for fn in plan-fns
                                   collect (if (eq (car (car w)) :store) :store (apply fn host-view vals))))
                     (trapped *host-trapped*))
                (when (and (not (member :none results)) (apply guard-fn host-view vals))
                  (incf applied)
                  (let ((before (span-bytes)) (exc0 (and exc-read (funcall exc-read cpu))))
                    (funcall (insn-fn insn) cpu
                             (apply #'isa-encode isa (insn-name insn)
                                    (loop for f in fields for v in fv
                                          append (list (intern (symbol-name f) :keyword) v))))
                    (let ((raised (and exc-read (not (eql (funcall exc-read cpu) exc0))))
                          (trap (and trap-fn (apply trap-fn host-view vals) t)))
                      (cond ((not (eq raised trap)))
                            (raised (incf ok))
                            (t
                             (let ((want (span-bytes)) (good (not trapped)) (expect nil))
                               (loop for (target . nil) in plans for v in results for fn in plan-fns
                                     do (if (eq (car target) :store)
                                            (let ((*host-trapped* nil))
                                              (restore before)
                                              (when (or (eq (apply fn host-view vals) :none) *host-trapped*
                                                        (not (equal (span-bytes) want)))
                                                (setq good nil)))
                                            (if (eq (car target) :field)
                                                ;; a field of a slot: put in the slot's expected value
                                                (let* ((k (cons (symbol-name (second target)) 0))
                                                       (e (or (assoc k expect :test #'equal)
                                                              (let ((e (cons k (cdr (assoc k state :test #'equal)))))
                                                                (push e expect)
                                                                e))))
                                                  (setf (cdr e) (dpb v (byte (fourth target) (third target)) (cdr e))))
                                                (push (cons (target-key isa target fields fv)
                                                            (ldb (byte (if (member (car target) '(:gpr :reg))
                                                                           64
                                                                           (target-width isa target))
                                                                       0)
                                                                 v))
                                                      expect))))
                               (dolist (e expect)
                                 (unless (assoc (car e) state :test #'equal)
                                   (error "~A writes ~A ~D, which the samples do not hold (VERIFY-PLANS's SLOTS, FILES)"
                                          (insn-name insn) (car (car e)) (cdr (car e)))))
                               ;; every sampled register: a target its plan's value, the rest as it was
                               (dolist (x state)
                                 (let ((e (assoc (car x) expect :test #'equal)) (got (actual (car x))))
                                   (unless (if e
                                               (= (if (string= (car (car x)) (symbol-name gname))
                                                      (ldb (byte 64 0) (funcall image got))
                                                      got)
                                                  (cdr e))
                                               (= got (cdr x)))
                                     (setq good nil))))
                               (when good (incf ok)))))))))))))))

  (defun target-key (isa target fields fv)
    "the sampled register ((name . n), the name a string) TARGET names, for
     field values FV of FIELDS"
    (flet ((value (x) (eval `(let ,(mapcar #'list fields fv) (declare (ignorable ,@fields)) ,x))))
      (ecase (car target)
        ((:gpr :reg) (cons (symbol-name (core::rf-name (gpr-file isa))) (value (second target))))
        (:fpr (cons "FPR" (value (second target))))
        (:rf (cons (symbol-name (second target)) (if (cddr target) (value (third target)) 0)))
        (:slot (cons (symbol-name (second target)) 0))))))
