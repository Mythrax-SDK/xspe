;;;; gen.lisp - emitters made from isel plans, at build time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Nobody writes a guest -> x86-64 (or IA-32) translation here. The isel (a pair's
;;;; front-end, src/isel/<guest>x86.lisp) finds, for each guest
;;;; instruction it can cover, variants: each the cheapest plans of x86-64
;;;; forms for what the instruction writes (a GPR, a state slot, guest
;;;; memory), checked against the guest semantics, and the field tests
;;;; (guards) under which they hold. GEN-EMITTER turns the variants into a
;;;; run-time function (a guest's pair glue, src/rec/<guest>x86.lisp,
;;;; defines one per instruction)
;;;;
;;;;   (rec-native/NAME insn emit) -> t, or nil when a guard fails
;;;;
;;;; which, with EMIT, writes the plan's forms for the decoded instruction
;;;; (emit.lisp places the guest registers), and without it counts the guest
;;;; registers the instruction would use (to choose the hot ones). A plan is
;;;; a tree: (:op form kind operand-kinds child...) or (:leaf x); its children
;;;; are the form's operands in the order of the tile's parameters, and the
;;;; form's operand list says which encoding role (reg, rm, vvvv, imm) each
;;;; one has. The generated code is post-order:
;;;;
;;;;   leaf, register      (rec-gpr-in ra)          its alias, or loaded
;;;;   leaf, 64-bit const  (rec-const-in value)     MOV r64, imm64
;;;;   leaf, immediate     the value, as the form's imm
;;;;   leaf, state slot    (rec-state-in off width) loaded from the state
;;;;   leaf, float reg     (rec-state-in (rec-fpr-off f) 64): its bits, from
;;;;                       the state
;;;;   form                (rec-dest want rwin o1 o2), then x86-emit
;;;;                       (255: no register)
;;;;   static choice       (if test ...): decided when the instruction is
;;;;                       translated (its fields, its address PC)
;;;;
;;;; Every write's plan runs first (stores last: a load sees memory as the
;;;; instruction found it), then each root register becomes its target
;;;; (rec-gpr-out, rec-state-out), so no write clobbers what another reads.
;;;; A write whose plan is, under a static test, the target's own value is
;;;; left out then (mtspr writes one SPR of several).
;;;; An instruction with no plan, or whose guards fail, is not native: the
;;;; translator calls the interpreter for it (rec-emit-fallback).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun tile-of (op)
    "the host's tile OP (the register map's :host: x86.lisp's or i386.lisp's)"
    (or (funcall (find-symbol (if (rec-i386-p) "I386-TILE-OF" "X86-TILE-OF") :isel) op)
        (error "no ~(~A~) tile ~S" (rec-host-key) op)))

  (defun rec-find-form (name)
    "the host's form NAME (read in any package), which the build's host CPU
     runs: on IA-32 the build model has it (src/isa/i386/model.lisp)"
    (if (rec-i386-p)
        (let ((f (funcall (i386-sym "I386-FORM") (intern (symbol-name name) :isa.i386))))
          (unless (and f (funcall (i386-sym "I386-FORM-IN-MODEL-P") f))
            (error "the build's i386 model has no form ~S" name))
          f)
        (if (x86-form-host-p name)
            (find-x86-form name)
            (error "the build CPU cannot run ~S" name))))

  (defun gen-plan (plan kind want)
    "-> the forms emitting PLAN (a value of KIND), the variable holding its
     result register (nil for an effect), and the variables to bind (name .
     type); WANT: the preferred result register (a form)"
    (let ((forms nil) (vars nil) (n 0))
      (labels ((new-var (type)
                 (let ((v (intern (format nil "V~D" (incf n)) :rec)))
                   (push (cons v type) vars)
                   v))
               (leaf (x kind)
                 (cond ((and (consp x) (eq (car x) :reg))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-gpr-in ,(second x))) forms)
                          v))
                       ((and (consp x) (eq (car x) :fpr))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-state-in (rec-fpr-off ,(second x)) 64)) forms)
                          v))
                       ((and (consp x) (eq (car x) :slot))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-state-in (rec-state-off ,(second x)) (rec-state-width ,(second x))))
                                forms)
                          v))
                       ((eq kind :i64)
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-const-in (wrap 64 ,x))) forms)
                          v))
                       (t
                        (let ((v (new-var 'u64)))
                          (push `(setq ,v (wrap 64 ,x)) forms)
                          v))))
               (form-call (name vals)
                 "FORM NAME with its operands (in the form's order) VALS"
                 (let* ((form (rec-find-form name))
                        (ops (x86f-operands form)))
                   (flet ((role (role)
                            (let ((i (or (position role ops :key #'second)
                                         (and (eq role :rm) (position :opreg ops :key #'second)))))
                              (if i (nth i vals) 0))))
                     `(rec-x86 (rec-form-exact ,name) ,(role :reg) ,(role :rm) ,(role :vvvv) ,(role :imm)))))
               (cc-node (p want)
                 "a flags pair (:cc producer consumer): the producer (CMP, TEST,
                  BT) on the first two operands, then SETcc and MOVZX r32,
                  r/m8 (operands pa pb), or CMOVcc (pa pb src dest: the
                  result is dest, then src when the condition holds)"
                 (destructuring-bind ((cc producer consumer) rkind okinds &rest children) (cdr p)
                   (declare (ignore cc rkind))
                   (let* ((args (loop for c in children for k in okinds collect (node c k 255)))
                          (pa (first args))
                          (pb (if (eq (second okinds) :i64) (second args) 255))
                          (r (new-var 'u8)))
                     (if (= (length args) 2)
                         (progn
                           (push `(setq ,r (rec-dest ,want 255 ,pa ,pb)) forms)
                           (push (form-call producer (list pa (second args))) forms)
                           (push (form-call consumer (list r)) forms)
                           (push (form-call 'isa.x86::movzx.r32.r/m8 (list r r)) forms))
                         (progn
                           (push `(setq ,r (rec-dest-cmov ,want ,(fourth args) ,pa ,pb ,(third args))) forms)
                           (push (form-call producer (list pa (second args))) forms)
                           (push (form-call consumer (list r (third args))) forms)))
                     (loop for a in args for k in okinds
                           when (eq k :i64)
                             do (push `(rec-temp-free ,a ,r) forms))
                     r)))
               (carry-node (p want)
                 "a carry pair (:cf producer consumer), (:cfout producer
                  consumer) or (:ofout producer consumer): the producer (BT,
                  CMP ...) on the first two operands sets CF, then the
                  consumer (ADC, SBB ...) on the rest, its destination
                  copied in first; :cf is the consumer's result, :cfout and
                  :ofout its carry out or overflow (SETB or SETO, then MOVZX
                  r32, r/m8). The copy comes after the producer, so the
                  result may be one of the producer's registers"
                 (destructuring-bind ((ckind producer consumer) rkind okinds &rest children) (cdr p)
                   (declare (ignore rkind))
                   (let* ((tile (tile-of (second p)))
                          (params (getf tile :params))
                          (args (loop for c in children for k in okinds collect (node c k 255)))
                          (cform (rec-find-form consumer))
                          (cops (x86f-operands cform))
                          (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) cops))
                          (cargs (loop for pn in (cddr params) for a in (cddr args) collect (cons pn a)))
                          (ckinds (cddr okinds))
                          (rwin (or (cdr (assoc (first dest) cargs)) 255))
                          (regargs (loop for (pn . a) in cargs for k in ckinds
                                         when (and (eq k :i64) (not (eq pn (first dest)))) collect a))
                          (out (and (not (eq ckind :cf)) (new-var 'u8)))
                          (r (new-var 'u8)))
                     (when (> (length regargs) 2)
                       (error "~S: more than two register inputs" (second p)))
                     (push (form-call producer (list (first args) (second args))) forms)
                     (push `(setq ,r (rec-dest ,(if out 255 want) ,rwin ,(or (first regargs) 255)
                                               ,(or (second regargs) 255)))
                           forms)
                     (flet ((role (role)
                              (let ((o (find role cops :key #'second)))
                                (cond ((null o) 0)
                                      ((eq o dest) r)
                                      (t (or (cdr (assoc (first o) cargs)) 0))))))
                       (push `(rec-x86 (rec-form-exact ,consumer) ,(role :reg) ,(role :rm) ,(role :vvvv) ,(role :imm))
                             forms))
                     (when out
                       (push `(setq ,out (rec-dest ,want 255 255 255)) forms)
                       (push (form-call (if (eq ckind :cfout) 'isa.x86::setb.r/m8 'isa.x86::seto.r/m8) (list out)) forms)
                       (push (form-call 'isa.x86::movzx.r32.r/m8 (list out out)) forms)
                       (push `(rec-temp-free ,r ,out) forms))
                     (loop for a in args for k in okinds
                           when (eq k :i64)
                             do (push `(rec-temp-free ,a ,(or out r)) forms))
                     (or out r))))
               (out-node (p want)
                 "a result in an implicit register (:out form result): a
                  one-operand MUL's or IMUL's (r/m64) high half (RDX) or low
                  (RAX), its other operand in RAX (REC-MUL-HIGH)"
                 (destructuring-bind ((o form result) rkind okinds &rest children) (cdr p)
                   (declare (ignore o rkind))
                   (let* ((params (getf (tile-of (second p)) :params))
                          (args (loop for c in children for k in okinds collect (node c k 255)))
                          (a (nth (position-if #'isel::x86-implicit-gpr-p params) args))
                          (b (nth (position-if-not #'isel::x86-implicit-gpr-p params) args))
                          (r (new-var 'u8)))
                     (push `(setq ,r (rec-mul-high (rec-form-exact ,form) ,want ,a ,b
                                                   ,(if (string= (symbol-name result) "RDX") 1 0)))
                           forms)
                     (loop for x in args for k in okinds
                           when (eq k :i64)
                             do (push `(rec-temp-free ,x ,r) forms))
                     r)))
               (branch (p kind want)
                 "-> the forms of P (nil: none, a guard excludes it) and its result"
                 (let ((saved forms))
                   (setq forms nil)
                   (let* ((r (and p (node p kind want))) (mine (nreverse forms)))
                     (setq forms saved)
                     (values mine r))))
               (node (p kind want)
                 (cond
                   ((eq (car p) :leaf) (leaf (second p) kind))
                   ((eq (car p) :static)
                    (let ((r (and (not (eq kind :effect)) (new-var 'u8))))
                      (multiple-value-bind (fa ra) (branch (third p) kind want)
                        (multiple-value-bind (fb rb) (branch (fourth p) kind want)
                          (push `(if ,(second p)
                                     (progn ,@fa ,@(and r ra `((setq ,r ,ra))))
                                     (progn ,@fb ,@(and r rb `((setq ,r ,rb)))))
                                forms)))
                      r))
                   ((and (consp (second p)) (eq (car (second p)) :cc))
                    (cc-node p want))
                   ((and (consp (second p)) (member (car (second p)) '(:cf :cfout :ofout)))
                    (carry-node p want))
                   ((and (consp (second p)) (eq (car (second p)) :out))
                    (out-node p want))
                   (t
                    (destructuring-bind (op rkind okinds &rest children) (cdr p)
                      (declare (ignore rkind))
                      (let* ((tile (tile-of op))
                             (name (if (consp op) (second op) op))
                             (params (getf tile :params))
                             (args (loop for c in children for k in okinds
                                         collect (node c k 255)))
                             ;; isel selects no form the host cannot run (hostcpu.lisp, the i386 model)
                             (form (rec-find-form name))
                             (ops (x86f-operands form))
                             (mem (getf tile :mem))
                             (addr (and mem (nth (position 'isel::addr params) args)))
                             (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
                             (store (and mem (eq mem (first dest))))
                             (regargs (loop for a in args for k in okinds for pn in params
                                            when (and (eq k :i64) (not (eq pn (first dest))))
                                              collect a))
                             (rwin (let ((i (position (first dest) params)))
                                     (if i (nth i args) 255)))
                             (r (if store nil (new-var 'u8))))
                        (when (> (length regargs) 2)
                          (error "~S: more than two register inputs" op))
                        (unless store
                          (push `(setq ,r (rec-dest ,want ,rwin ,(or (first regargs) 255)
                                                    ,(or (second regargs) 255)))
                                forms))
                        (flet ((role (role)
                                 (let ((o (or (find role ops :key #'second)
                                              ;; a register in the opcode (BSWAP r32) is the r/m's
                                              (and (eq role :rm) (find :opreg ops :key #'second)))))
                                   (cond ((null o) 0)
                                         ((eq o dest) (or r 0))
                                         (t (let ((i (position (first o) params)))
                                              (if i (nth i args) 0)))))))
                          (push (if mem
                                    ;; the r/m is the memory operand [membase + addr]
                                    `(rec-x86-mem (rec-form-exact ,name) ,(role :reg) ,addr
                                                  ,(role :vvvv) ,(role :imm))
                                    `(rec-x86 (rec-form-exact ,name) ,(role :reg) ,(role :rm)
                                              ,(role :vvvv) ,(role :imm)))
                                forms))
                        ;; the operands' temporaries are free again
                        (loop for a in args for k in okinds
                              when (eq k :i64)
                                do (push `(rec-temp-free ,a ,(or r 255)) forms))
                        r))))))
        (let ((root (node plan kind want)))
          (values (nreverse forms) root (nreverse vars))))))

  (defun plan-gprs (plan)
    "the register fields a plan reads"
    (cond ((null plan) nil)
          ((eq (car plan) :leaf)
           (let ((x (second plan))) (and (consp x) (eq (car x) :reg) (list (second x)))))
          (t (remove-duplicates (mapcan #'plan-gprs (isel::plan-children plan))))))

  (defun plan-temps (plan kind)
    "-> the most scratch registers PLAN (a value of KIND) holds at once, and
     how many its result holds (0 or 1). A form's operands are computed in
     order, each holding its register until the form reads it (then
     rec-temp-free); the result is taken after them"
    (cond ((null plan) (values 0 0))
          ((eq (car plan) :leaf) (if (eq kind :i64) (values 1 1) (values 0 0)))
          ((eq (car plan) :static)
           (let ((a (plan-temps (third plan) kind)) (b (plan-temps (fourth plan) kind)))
             (values (max a b) (if (eq kind :effect) 0 1))))
          (t
           (let ((need 0) (held 0))
             (loop for c in (cddddr plan) for k in (fourth plan)
                   do (multiple-value-bind (n h) (plan-temps c k)
                        (setq need (max need (+ held n)) held (+ held h))))
             (cond ((eq kind :effect) (values (max need held) 0))
                   ;; RAX and RDX, which a result in an implicit register
                   ;; passes over (REC-TEMP-AVOIDING)
                   ((and (consp (second plan)) (eq (car (second plan)) :out)) (values (max need (+ held 3)) 1))
                   (t (values (max need (+ held 1)) 1)))))))

  (defun then-write-p (w) (eq (caar w) :gpr-then))

  (defun writes-temps (writes)
    "the most scratch registers a variant's WRITES hold at once: each plan's
     result is held until the commits; a (:gpr-then ...) write's plan runs
     after them"
    (let ((need 0) (held 0) (then (remove-if-not #'then-write-p writes)) (writes (remove-if #'then-write-p writes)))
      (dolist (w (append (remove :store writes :key #'caar)
                         (remove-if-not (lambda (w) (eq (caar w) :store)) writes)))
        (let ((effect (eq (caar w) :store)))
          (multiple-value-bind (n h) (plan-temps (cdr w) (if effect :effect :i64))
            (setq need (max need (+ held n)) held (+ held h)))))
      ;; the others' results stay taken (a temporary is dead at the
      ;; instruction's end only)
      (dolist (w then need)
        (multiple-value-bind (n h) (plan-temps (cdr w) :i64)
          (setq need (max need (+ held n)) held (+ held h))))))

  (defun target-leaf (target)
    "the leaf that reads TARGET's own value"
    (case (car target)
      ((:gpr :gpr-then) (list :reg (second target)))
      (:slot (list :slot (second target)))
      (:fpr (list :fpr (second target)))
      (t nil)))

  (defun plan-same (plan target)
    "a static test under which PLAN's value is TARGET's own (t: always), or nil"
    (cond ((null plan) nil)
          ((and (eq (car plan) :leaf) (target-leaf target) (equal (second plan) (target-leaf target))) t)
          ((eq (car plan) :static)
           (let ((a (plan-same (third plan) target)) (b (plan-same (fourth plan) target)) (c (second plan)))
             (cond ((and (eq a t) (eq b t)) t)
                   ((and (null a) (null b)) nil)
                   ((null a) (if (eq b t) `(not ,c) `(and (not ,c) ,b)))
                   ((null b) (if (eq a t) c `(and ,c ,a)))
                   (t `(if ,c ,a ,b)))))
          (t nil)))

  (defun gen-variant (writes)
    "-> the forms that emit the variant's WRITES ((target . plan) ...), the
     forms that count its registers, and its variables. A (:gpr-then n)
     write (a VR4300's high half from its new low half: src/isel/mipsi386.lisp)
     is planned and committed after the others' commits"
    (let* ((main (remove-if #'then-write-p writes))
           (single (and (= (count :gpr main :key #'caar) 1) (null (remove :gpr (remove-if #'then-write-p main) :key #'caar))))
           (order (append (remove :store main :key #'caar) (remove-if-not (lambda (w) (eq (caar w) :store)) main)
                          (remove-if-not #'then-write-p writes)))
           (emit nil) (commit nil) (vars nil))
      (dolist (w order)
        (let* ((target (car w)) (plan (cdr w)) (effect (eq (car target) :store))
               (same (and (not effect) (plan-same plan target))))
          (unless (eq same t)
            (multiple-value-bind (forms root vs)
                (gen-plan plan (if effect :effect :i64)
                          (if single `(rec-gpr-want ,(second target)) 255))
              ;; one plan's variables apart from another's
              (let ((alist (mapcar (lambda (v) (cons (car v) (gensym (symbol-name (car v))))) vs)))
                (setq forms (sublis alist forms) root (sublis alist root)
                      vars (append vars (mapcar (lambda (v) (cons (cdr (assoc (car v) alist)) (cdr v))) vs))))
              (let ((out (case (car target)
                           ((:gpr :gpr-then) `((rec-gpr-out ,(second target) ,root)))
                           (:slot `((rec-state-out (rec-state-off ,(second target)) ,(third target) ,root)))
                           (:field `((rec-state-field-out (rec-state-off ,(second target)) ,(third target)
                                                          ,(fourth target) ,root ,(if (cc-root-p plan) 1 0))))
                           (:fpr `((rec-state-out (rec-fpr-off ,(second target)) 64 ,root)))
                           (t nil))))
                (if (then-write-p w)
                    ;; after every other commit: its plan reads them
                    (progn (push (if same `(unless ,same ,@forms ,@out) `(progn ,@forms ,@out)) commit))
                    (progn
                      (push (if same `(unless ,same ,@forms) `(progn ,@forms)) emit)
                      (when out (push (if same `(unless ,same ,@out) `(progn ,@out)) commit)))))))))
      (let ((gprs (remove-duplicates
                   (append (loop for w in writes when (member (caar w) '(:gpr :gpr-then)) collect (second (car w)))
                           (mapcan (lambda (w) (plan-gprs (cdr w))) writes)))))
        (values (append (nreverse emit) (nreverse commit))
                `(,@(loop for w in writes
                          when (and (eq (caar w) :slot) (string= (symbol-name (second (car w))) "NPC"))
                            collect (let ((same (plan-same (cdr w) (car w))))
                                      (cond ((eq same t) nil)
                                            (same `(unless ,same (setq *rec-writes-npc* 1)))
                                            (t '(setq *rec-writes-npc* 1)))))
                  (rec-need-temps ,(+ (writes-temps writes)
                                      ;; a field's commit copies an alias to a temporary
                                      (if (find :field writes :key #'caar) 1 0)))
                  ,@(mapcar (lambda (g) `(rec-count ,g)) gprs))
                vars))))

  (defun cc-root-p (plan)
    "is PLAN's result a SETcc's (0 or 1)?"
    (and (consp plan) (eq (car plan) :op) (consp (second plan)) (eq (car (second plan)) :cc)
         (= (length (fourth plan)) 2)))

  (defun variant-fits-p (variant)
    "do the variant's plans fit in the scratch registers?"
    (<= (+ (writes-temps (third variant)) (if (find :field (third variant) :key #'caar) 1 0)) +rec-nscratch+))

  (defun gen-value-emitter (fn plan)
    "(FN emit) for PLAN, a 64-bit value of the guest's state (no fields):
     with EMIT its forms, -> the register holding it; without, the scratch
     registers it takes -> that count"
    (multiple-value-bind (forms root vars) (gen-plan plan :i64 255)
      `(defun ,fn (emit)
         (if emit
             (let ,(mapcar (lambda (v) `(,(car v) 0)) vars)
               (declare ,@(mapcar (lambda (v) `(type ,(cdr v) ,(car v))) vars)
                        (ignorable ,@(mapcar #'car vars)))
               ,@forms
               ,root)
             ,(plan-temps plan :i64)))))

  (defun gen-emitter (fn insn variants)
    "(FN insn emit) for INSN's VARIANTS ((cost guards writes assume) ...):
     the first whose guards hold emits (EMIT) or counts its registers -> t;
     none -> nil"
    (let ((fields (insn-fields insn)))
      `(defun ,fn (insn emit)
         (declare (type u32 insn) (ignorable insn))
         (let ((isel::pc *rec-insn-pc*) ,@*rec-statics*
               ,@(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields))
           (declare (type u64 isel::pc ,@(mapcar #'first *rec-statics*))
                    (ignorable isel::pc ,@(mapcar #'first *rec-statics*) ,@(mapcar #'first fields)))
           (cond
             ,@(loop for v in variants
                     when (variant-fits-p v)
                       collect (multiple-value-bind (emit count vars) (gen-variant (third v))
                                 `((and ,@(second v))
                                   (if emit
                                       (let ,(mapcar (lambda (v) `(,(car v) 0)) vars)
                                         (declare ,@(mapcar (lambda (v) `(type ,(cdr v) ,(car v))) vars)
                                                  (ignorable ,@(mapcar #'car vars)))
                                         (rec-begin-insn)
                                         ,@emit)
                                       (progn ,@count))
                                   t)))
             (t nil)))))))
