;;;; tile.lisp - covering a guest operation with several host operations, cheapest first.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Method: costed tree tiling [BURS88], dynamic programming [AGT89], rewrites as
;;;; equality axioms [DENALI02]; see docs/refs.md.
;;;;
;;;; MATCH.LISP finds a single host operation with the same meaning. Most guest
;;;; operations need several ("compare, then select all-ones or zero", "not,
;;;; then and"). COVER covers the body of a guest operation with host
;;;; operation tiles, which a pair's front-end (src/isel/<guest><host>.lisp)
;;;; supplies:
;;;;
;;;;  - a tile is one host operation instance: its body (an expression over
;;;;    its operands, in the core vocabulary), a kind for its result and for
;;;;    each operand (a lane kind such as :u32 or :bool, a register kind such
;;;;    as :i64, an immediate's range);
;;;;  - a pattern variable may bind any subtree, which is then covered in turn
;;;;    with the operand's kind;
;;;;  - the guest's registers and immediates are free leaves (an immediate
;;;;    becomes a constant operand);
;;;;  - the cheapest cover wins (*TILE-COST*: the build-time cost model of the
;;;;    host, docs/cost.md, in cost units), memoised per subtree.
;;;;
;;;; Rewrites (DEFREWRITE) are identities of the core vocabulary that let a
;;;; guest form be covered by operations of a different shape, such as
;;;; (carry-out w a b) = (b2i (< (wrap w (+ a b)) a)) for w-bit a and b. Each is
;;;; checked on sample values by tests/isel (ECL and ctil), so a wrong rule
;;;; cannot hide: COVER tries a node as written, then each rewrite of it.
;;;;
;;;; One rewrite makes conditions explicit: a guest (if TEST a b) is read as
;;;; (if (= (b2i TEST) 1) a b), the shape of a select on a boolean lane, so
;;;; that TEST is covered by a comparison returning a boolean lane.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *tile-cost* (lambda (op kind) (declare (ignore op kind)) 1)
    "the cost of one host operation of result KIND (a pair binds its host's
     cost model)")

  (defvar *rewrites* nil "((name pattern-vars pattern replacement) ...)")

  (defmacro defrewrite (name vars pattern replacement)
    "PATTERN (over VARS) may be replaced by REPLACEMENT: an identity"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *rewrites* (append (remove ',name *rewrites* :key #'first)
                                (list (list ',name ',vars ',pattern ',replacement))))
       ',name))

  (defun rewrites-of (expr)
    "the forms EXPR rewrites to"
    (loop for (name vars pattern replacement) in *rewrites*
          for b = (unify pattern expr vars nil)
          unless (eq b :fail)
            collect (sublis b replacement)))

  (defun rewrite-normal (expr names)
    "EXPR with the rewrites NAMES applied bottom-up wherever they match (the
     first that matches at each node): a normal form for an expression whose
     parts the cover sees only under views it cannot see through"
    (if (or (atom expr) (eq (car expr) 'quote))
        expr
        (let ((x (cons (car expr) (mapcar (lambda (y) (rewrite-normal y names)) (cdr expr)))))
          (loop for (name vars pattern replacement) in *rewrites*
                when (member name names)
                  do (let ((b (unify pattern x vars nil)))
                       (unless (eq b :fail) (return-from rewrite-normal (rewrite-normal (sublis b replacement) names)))))
          x)))

  (defun explicit-conditions (form)
    "(if TEST a b) as (if (= (b2i TEST) 1) a b), recursively"
    (cond ((atom form) form)
          ((eq (car form) 'quote) form)
          ((and (eq (car form) 'if) (= (length form) 4)
                (not (and (consp (second form)) (eq (car (second form)) '=)
                          (eql (third (second form)) 1))))
           (list 'if (list '= (list 'b2i (explicit-conditions (second form))) 1)
                 (explicit-conditions (third form)) (explicit-conditions (fourth form))))
          (t (mapcar #'explicit-conditions form))))

  (defvar *tile-source* (lambda () nil) "a function returning the tile set (a pair binds its own)")
  (defvar *bind-target* nil
    "a function (tile var kind subtree) -> the expression to cover for an
     operand bound to SUBTREE, or :reject; nil: the subtree itself")
  (defvar *leaf-p* nil
    "a function (expr kind leaves) -> true when EXPR is a free operand of
     KIND; nil: lane leaves and immediates of kind :u32")
  (defvar *alternatives* 'vocabulary-alternatives
    "a function (expr kind) -> other spellings of EXPR with the same value as
     an operand of KIND (a 64-bit value is its own (wrap 64 ...)): the core's
     identities (VOCABULARY-ALTERNATIVES); nil: none")

  (defvar *cover-retry-cycles* nil
    "true for a host whose tiles turn a lane of one kind into the same lane of another (a
     bitcast: a tile whose body is its operand): there a cover can meet the expression it is
     covering (the cycle guard), and a failure met that way is not the expression's for good, so
     it is not kept. Other hosts keep every failure, which is cheaper")

  (defvar *cover-cycle* nil
    "set when a cover met an expression whose own cover was under way")

  (defvar *static-p* nil
    "a function (expr) -> true when EXPR is known when a guest instruction is
     translated (built of its fields); nil: nothing is. A (if TEST a b) whose
     TEST is static is covered as (:static TEST plan-a plan-b): the emitter
     decides, and a branch with no cover (nil) makes the instruction not
     native when it is the one taken")

  (defvar *leaf-cost* nil
    "a function (expr kind) -> what using leaf EXPR as an operand of KIND
     costs (a constant in a register must be loaded); nil: leaves are free")

  (defvar *tile-index* nil "(tiles . table): the tiles of *tile-source* by the head of their body")

  ;; ---- host tables ---------------------------------------------------------------
  ;; A host ISA declares once, as a table, what every pair onto it uses
  ;; (Liz's choices 1 and 10); the cover's hooks above are bound from it
  ;; (WITH-ISEL-HOST). The keys, each a function or a symbol naming one:
  ;;
  ;;   :tiles         () -> the tiles the cover chooses from
  ;;   :search-tiles  () -> every tile a plan may hold (the search's and the
  ;;                  prover's: x86's forms the recompiler cannot emit yet);
  ;;                  :tiles when absent
  ;;   :leaf-p :cost :leaf-cost :unify-hook :bind-target
  ;;                  *LEAF-P*, *TILE-COST*, *LEAF-COST*, *UNIFY-HOOK*,
  ;;                  *BIND-TARGET*
  ;;   :operand       (kind expr) -> the operand as a tile sees it (PLAN-EXPR)
  ;;   :memory        (:order o :read r :write w :address-width n): the host's
  ;;                  accesses to guest memory, (r n a) and (w n a v), in byte
  ;;                  order O, at addresses of N bits (HOST-MEMORY-MODEL)
  ;;   :emitter       what writes a plan as host code (x86: the recompiler's
  ;;                  GEN-EMITTER; SPIR-V: one SSA step's instruction)
  ;;
  ;; A function loaded after isel (the recompiler's) is named (package name).

  (defvar *isel-hosts* nil "((name . table) ...): the hosts DEFINE-ISEL-HOST declared")

  (defmacro define-isel-host (name &rest table)
    "declare host NAME's table (the keys above)"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *isel-hosts* (cons (cons ',name (list ,@(loop for (k v) on table by #'cddr
                                                          append (list k (if (keywordp k) `',v v)))))
                                (remove ',name *isel-hosts* :key #'car)))
       ',name))

  (defun isel-host (name)
    "the table of host NAME (DEFINE-ISEL-HOST)"
    (or (cdr (assoc name *isel-hosts*))
        (error "no host table ~S: the hosts are ~S" name (mapcar #'car *isel-hosts*))))

  (defun host-entry (host key &optional (default nil default-p))
    "HOST's (a table) entry KEY as a function, DEFAULT when it has none"
    (let ((v (getf host key :absent)))
      (cond ((and (consp v) (= (length v) 2) (stringp (second v)))
             (let ((s (and (find-package (first v)) (find-symbol (second v) (first v)))))
               (unless (and s (fboundp s))
                 (error "the host table's ~S is ~A::~A, which is not loaded" key (first v) (second v)))
               (symbol-function s)))
            ((not (eq v :absent)) (if (and v (symbolp v)) (symbol-function v) v))
            (default-p default)
            (t (error "the host table has no ~S: its keys are ~S" key
                      (loop for k in host by #'cddr collect k))))))

  (defvar *isel-host* nil "the host table WITH-ISEL-HOST bound")

  (defmacro with-isel-host ((host) &body body)
    "BODY with the cover's hooks bound from HOST, a table (*ISEL-HOST*)"
    (let ((h (gensym "HOST")))
      `(let* ((,h ,host) (*isel-host* ,h)
              (*tile-source* (host-entry ,h :tiles))
              (*leaf-p* (host-entry ,h :leaf-p nil))
              (*tile-cost* (host-entry ,h :cost *tile-cost*))
              (*leaf-cost* (host-entry ,h :leaf-cost nil))
              (*unify-hook* (host-entry ,h :unify-hook nil))
              (*bind-target* (host-entry ,h :bind-target nil)))
         ,@body)))

  (defun host-memory-model (x host &optional guest)
    "X, an expression of the ISA GUEST, with its accesses to memory
     (MEM-READ, MEM-WRITE, each in its own byte order, :be when it names
     none) written as HOST's (its table's :memory): at the address wrapped
     to the host's address width, swapped when the orders differ"
    (destructuring-bind (&key ((:order horder)) read write address-width) (getf host :memory)
      (labels ((order (o) (if o (let ((core::*isa-context* guest)) (core::mem-order-key o nil)) :be))
               (swap (n o v) (if (or (= n 8) (eq (order o) horder)) v `(bswap ,n ,v)))
               (walk (y)
                 (cond ((atom y) y)
                       ((eq (car y) 'quote) y)
                       ((and (eq (car y) 'mem-read) (integerp (second y)))
                        (swap (second y) (fourth y)
                              `(,read ,(second y) (wrap ,address-width ,(walk (third y))))))
                       ((and (eq (car y) 'mem-write) (integerp (second y)))
                        (let ((n (second y)))
                          `(,write ,n (wrap ,address-width ,(walk (third y)))
                                   ,(if (= n 8) `(wrap 8 ,(walk (fourth y))) (swap n (fifth y) (walk (fourth y)))))))
                       (t (cons (car y) (mapcar #'walk (cdr y)))))))
        (walk x))))

  (defun tile-key (b)
    "a body's shape for the index: its head, and the head of its first
     operand, or of the second after a constant width ((b2i (< ...)) ->
     (b2i . <), (wrap 64 (rotl ...)) -> (wrap . rotl)); :any for an
     operand"
    (cond ((not (consp b)) :any)
          ((not (consp (cdr b))) (cons (car b) :any))
          (t (let ((sub (if (and (integerp (second b)) (consp (cddr b))) (third b) (second b))))
               (cons (car b)
                     ;; a view of an operand ((wrap 5 v), (sext 32 v)) may
                     ;; match a constant of another shape (the unify hook)
                     (if (and (consp sub) (symbolp (car sub)) (not (keywordp (car sub)))
                              (not (member (car sub) '(wrap sext logand))))
                         (car sub)
                         :any))))))

  ;; A host operation undefined for some operands, (if GUARD (undefined w) DEFINED), still covers a guest
  ;; form whose operands are provably outside GUARD: DEFINED is the pattern, and the guard under the
  ;; binding must be false for every value of the bound operands (a shift by (logand b 31) is below the
  ;; width). Otherwise it never matches (match.lisp: a defined guest result is never made undefined).
  (defun tile-defined-body (tile)
    "-> the body a tile matches with, and the guard under which it is undefined (nil: none)"
    (let ((b (getf tile :body)))
      (if (and (consp b) (eq (car b) 'if) (= (length b) 4) (consp (third b))
               (member (car (third b)) '(undefined undefined-behavior)))
          (values (fourth b) (second b))
          (values b nil))))

  (defun guard-false-p (g)
    "G (a guard with the operands bound) is false for every value: (>= x n) with x provably below n"
    (and (consp g) (eq (car g) '>=) (integerp (third g))
         (let ((w (uwidth (second g)))) (and w (<= (ash 1 w) (third g))))))

  (defun tiles-for (expr)
    "the tiles whose body could match EXPR: those of its shape, those whose
     first operand is an operand (any shape below the head), and bare
     operands. A tile whose body is an operand's view matches more than its
     shape (the unify hook): those are kept with every head they can match"
    (let ((tiles (funcall *tile-source*)))
      (unless (eq (car *tile-index*) tiles)
        (let ((table (make-hash-table :test 'equal)) (any nil))
          (dolist (tl (reverse tiles))
            (let ((k (tile-key (tile-defined-body tl))))
              (if (eq k :any) (push tl any) (push tl (gethash k table)))))
          (setq *tile-index* (list tiles table any))))
      (let ((k (tile-key expr)) (table (second *tile-index*)))
        (if (eq k :any)
            (third *tile-index*)
            (append (gethash k table)
                    (and (not (eq (cdr k) :any)) (gethash (cons (car k) :any) table))
                    (third *tile-index*))))))

  (defun cover (expr kind leaves memo)
    "-> cost and plan of the cheapest cover of EXPR as a lane of KIND; LEAVES
     are the free operands. A plan is (:leaf x) or (:op name kind plan...)."
    (let ((key (list expr kind)))
      (multiple-value-bind (hit found) (gethash key memo)
        (when found
          (when (eq hit :pending)
            (setq *cover-cycle* t)
            (return-from cover (values nil nil)))
          (return-from cover (values (car hit) (cdr hit)))))
      (setf (gethash key memo) :pending) ; cycle guard
      (let ((best nil) (best-plan nil) (outer *cover-cycle*))
        (setq *cover-cycle* nil)
        (when (if *leaf-p*
                  (funcall *leaf-p* expr kind leaves)
                  (and (eq kind :u32)
                       (or (member expr leaves) (integerp expr)
                           (and (consp expr) (not (mentions-p expr leaves))
                                (not (mentions-p expr '(if)))))))
          (setq best (if *leaf-cost* (funcall *leaf-cost* expr kind) 0) best-plan (list :leaf expr)))
        (when (and (consp kind) (null best)) ; an immediate that does not fit
          (setf (gethash key memo) (cons nil nil) *cover-cycle* outer)
          (return-from cover (values nil nil)))
        ;; a choice made when the instruction is translated
        (when (and (null best) *static-p* (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                   (funcall *static-p* (second expr)))
          (multiple-value-bind (ca pa) (cover (third expr) kind leaves memo)
            (multiple-value-bind (cb pb) (cover (fourth expr) kind leaves memo)
              (let ((c (and (or ca cb) (max (or ca 0) (or cb 0)))))
                (if (and (null c) *cover-cycle* *cover-retry-cycles*)
                    (remhash key memo)
                    (setf (gethash key memo) (cons c (and c (list :static (second expr) pa pb)))))
                (setq *cover-cycle* (or outer *cover-cycle*))
                (return-from cover (values c (and c (list :static (second expr) pa pb))))))))
        ;; a 0/1 flag as a lane: select 1 or 0 on the condition
        (when (and (eq kind :u32) (consp expr) (eq (car expr) 'b2i))
          (multiple-value-bind (c plan) (cover `(if (= ,expr 1) 1 0) kind leaves memo)
            (when (and c (or (null best) (< c best)))
              (setq best c best-plan plan))))
        (when *alternatives*
          (dolist (r (funcall *alternatives* expr kind))
            (multiple-value-bind (c plan) (cover r kind leaves memo)
              (when (and c (or (null best) (< c best)))
                (setq best c best-plan plan)))))
        (dolist (r (rewrites-of expr))
          (multiple-value-bind (c plan) (cover (simp (explicit-conditions r)) kind leaves memo)
            (when (and c (or (null best) (< c best)))
              (setq best c best-plan plan))))
        (unless (eql best 0)
          (dolist (tile (tiles-for expr))
            (when (equal (getf tile :rkind) kind)
              (let ((b (multiple-value-bind (body guard) (tile-defined-body tile)
                         (let ((b (unify body expr (getf tile :params) nil)))
                           (if (or (eq b :fail) (null guard) (guard-false-p (sublis b guard))) b :fail)))))
                (unless (eq b :fail)
                  (let ((total (funcall *tile-cost* (getf tile :op) (getf tile :rkind))) (plans nil) (ok t))
                    (loop for p in (getf tile :params) for k in (getf tile :okinds)
                          while ok
                          do (let* ((sub (assoc p b))
                                    (target (and sub (if *bind-target*
                                                         (funcall *bind-target* tile p k (cdr sub))
                                                         (cdr sub)))))
                               (if (or (null sub) (eq target :reject))
                                   (setq ok nil)
                                   (multiple-value-bind (c plan) (cover target k leaves memo)
                                     (if c (progn (incf total c) (push plan plans)) (setq ok nil))))))
                    (when (and ok (or (null best) (< total best)))
                      (setq best total best-plan
                            (list* :op (getf tile :op) kind (getf tile :okinds) (nreverse plans))))))))))
        (if (and (null best) *cover-cycle* *cover-retry-cycles*)
            (remhash key memo)
            (setf (gethash key memo) (cons best best-plan)))
        (setq *cover-cycle* (or outer *cover-cycle*))
        (values best best-plan))))
  (defun plan-children (plan)
    "the sub-plans of PLAN: a form's operands, a static choice's branches"
    (case (car plan)
      (:leaf nil)
      (:static (remove nil (cddr plan)))
      (t (cddddr plan))))

  (defun plan-ssa (plan)
    "a plan as SSA: ((%n op operand...) ...), operands being %m or leaves; a
     static choice is (%n :static test %a %b), a branch with no cover nil"
    (let ((out nil) (n 0))
      (labels ((emit (p)
                 (cond ((null p) nil)
                       ((eq (car p) :leaf) (second p))
                       ((eq (car p) :static)
                        (let* ((a (emit (third p))) (b (emit (fourth p)))
                               (v (intern (format nil "%~D" (incf n)) :isel)))
                          (push (list v :static (second p) a b) out)
                          v))
                       (t
                        (let ((args (mapcar #'emit (cddddr p)))
                              (v (intern (format nil "%~D" (incf n)) :isel)))
                          (push (list* v (second p) args) out)
                          v)))))
        (emit plan)
        (nreverse out))))

  (defun plan-ops (plan)
    "the host operations of PLAN, in post order (both branches of a static choice)"
    (cond ((null plan) nil)
          ((eq (car plan) :leaf) nil)
          ((eq (car plan) :static) (append (plan-ops (third plan)) (plan-ops (fourth plan))))
          (t (append (mapcan #'plan-ops (cddddr plan)) (list (second plan))))))

  (defun plan-static-guards (plan)
    "the conditions under which PLAN has a cover: for each static choice with
     a missing branch, along the choices that lead to it"
    (let ((out nil))
      (labels ((walk (p path)
                 (when (and p (eq (car p) :static))
                   (let ((c (second p)))
                     (cond ((null (third p)) (push (if path `(or (not (and ,@path)) (not ,c)) `(not ,c)) out))
                           ((null (fourth p)) (push (if path `(or (not (and ,@path)) ,c) c) out)))
                     (walk (third p) (cons c path))
                     (walk (fourth p) (cons `(not ,c) path))))
                 (when (and p (not (member (car p) '(:leaf :static))))
                   (dolist (q (cddddr p)) (walk q path)))))
        (walk plan nil))
      (nreverse out)))

  (defun sublis-leaves (alist plan)
    (cond ((null plan) nil)
          ((eq (car plan) :leaf) (list :leaf (sublis alist (second plan))))
          ((eq (car plan) :static)
           (list :static (sublis alist (second plan)) (sublis-leaves alist (third plan))
                 (sublis-leaves alist (fourth plan))))
          (t (list* (first plan) (second plan) (third plan) (fourth plan)
                    (mapcar (lambda (p) (sublis-leaves alist p)) (cddddr plan))))))

  ;; ---- verification: run the guest instruction and the plan on samples ----

  (defvar *seed* 12345)
  (defun rnd (bits)
    "a deterministic pseudo-random integer of BITS bits (ECL and ctil agree)"
    (let ((r 0))
      (loop for i below (ceiling bits 31)
            do (setq *seed* (mod (+ (* *seed* 1103515245) 12345) 2147483648)
                     r (logior (ash r 31) *seed*)))
      (ldb (byte bits 0) r))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *pure-fns* nil "functions whose calls are values (a front-end's state readers, symexec.lisp)")

  ;; ---- constants and their ranges ------------------------------------------

  (defvar *field-widths* nil
    "alist: PPU field -> width, for CONST-RANGE; PC (the instruction's
     address, known when it is translated) too")

  (defun const-range (x)
    "-> lo, hi of the constant expression X, or nil when unknown"
    (cond ((integerp x) (values x x))
          ((symbolp x)
           (let ((w (cdr (assoc x *field-widths*))))
             (cond (w (values 0 (1- (ash 1 w))))
                   ((and (not (keywordp x)) (constantp x) (integerp (symbol-value x)))
                    (values (symbol-value x) (symbol-value x)))
                   (t nil))))
          ((not (consp x)) nil)
          ((and (eq (car x) 'sext) (integerp (second x)))
           (values (- (ash 1 (1- (second x)))) (1- (ash 1 (1- (second x))))))
          ((and (eq (car x) 'wrap) (integerp (second x)))
           (multiple-value-bind (lo hi) (const-range (third x))
             (if (and lo (>= lo 0) (< hi (ash 1 (second x))))
                 (values lo hi)
                 (values 0 (1- (ash 1 (second x)))))))
          ;; a bit, and a test as an integer
          ((member (car x) '(bit-at b2i)) (values 0 1))
          ((and (member (car x) '(bit-field)) (integerp (fourth x)))
           (values 0 (1- (ash 1 (fourth x)))))
          ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
           (multiple-value-bind (lo hi) (const-range (second x))
             (and lo (values (ash lo (third x)) (ash hi (third x))))))
          ((eq (car x) '+)
           (let ((lo 0) (hi 0))
             (dolist (a (cdr x) (values lo hi))
               (multiple-value-bind (l h) (const-range a)
                 (unless l (return nil))
                 (incf lo l) (incf hi h)))))
          ((and (eq (car x) '-) (= (length x) 2))
           (multiple-value-bind (l h) (const-range (second x)) (and l (values (- h) (- l)))))
          ((eq (car x) '-)
           (multiple-value-bind (lo hi) (const-range (second x))
             (and lo
                  (dolist (a (cddr x) (values lo hi))
                    (multiple-value-bind (l h) (const-range a)
                      (unless l (return nil))
                      (decf lo h) (decf hi l))))))
          ((and (eq (car x) '*) (= (length x) 3))
           (multiple-value-bind (l1 h1) (const-range (second x))
             (multiple-value-bind (l2 h2) (const-range (third x))
               (and l1 l2
                    (let ((c (list (* l1 l2) (* l1 h2) (* h1 l2) (* h1 h2))))
                      (values (reduce #'min c) (reduce #'max c)))))))
          ((member (car x) '(logior logxor))
           (let ((his (loop for a in (cdr x)
                            for (l h) = (multiple-value-list (const-range a))
                            collect (and l (>= l 0) h))))
             (and (every #'identity his)
                  (values 0 (1- (ash 1 (reduce #'max (mapcar #'integer-length his))))))))
          ((eq (car x) 'logand)
           ;; below any operand known to be nonnegative
           (let ((his (loop for a in (cdr x)
                            for (l h) = (multiple-value-list (const-range a))
                            when (and l (>= l 0)) collect h)))
             (and his (values 0 (reduce #'min his)))))
          ((and (eq (car x) 'if) (= (length x) 4))
           (multiple-value-bind (l1 h1) (const-range (third x))
             (multiple-value-bind (l2 h2) (const-range (fourth x))
               (and l1 l2 (values (min l1 l2) (max h1 h2))))))
          (t nil)))

  (defun regs-in-p (x)
    (cond ((and (consp x) (eq (car x) :reg)) t)
          ((consp x) (some #'regs-in-p x))
          (t nil)))

  (defparameter *never-static* '(mem-read x86-mem x86-store mem-write)
    "forms whose value is not known when an instruction is translated")

  (defvar *static-memo* nil
    "STATIC-P's answers for the forms of the instruction being searched (an EQ hash table, or nil: none
     kept), each with the *FIELD-WIDTHS*, *PURE-FNS* and *NEVER-STATIC* it was found under")

  (defun static-p (x)
    "is X known when the instruction is translated: built of its fields
     (*FIELD-WIDTHS*, with PC), constants and pure functions of them?"
    (if (and *static-memo* (consp x))
        (let ((m (gethash x *static-memo*)))
          (if (and m (eq (first m) *field-widths*) (eq (second m) *pure-fns*) (eq (third m) *never-static*))
              (fourth m)
              (let ((v (static-p-1 x)))
                (setf (gethash x *static-memo*) (list *field-widths* *pure-fns* *never-static* v))
                v)))
        (static-p-1 x)))

  (defun static-p-1 (x)
    "STATIC-P, without the memo"
    (cond ((integerp x) t)
          ((member x '(t nil)) t)
          ((symbolp x) (or (and (assoc x *field-widths*) t)
                           (and (not (keywordp x)) (constantp x) (integerp (symbol-value x)))))
          ((atom x) nil)
          ((eq (car x) 'quote) t)
          ((or (not (symbolp (car x))) (keywordp (car x))) nil)
          ((member (car x) *never-static*) nil)
          ((member (car x) *pure-fns*) nil)
          ((and (eq (car x) 'byte) (= (length x) 3)) (and (static-p (second x)) (static-p (third x))))
          ;; a choice of static values on a static test (CL's OR and AND expand to it)
          ((and (eq (car x) 'if) (<= 3 (length x) 4)) (every #'static-p (cdr x)))
          (t (and (fboundp (car x)) (every #'static-p (cdr x))))))

  ;; ---- decisions made at translation ----------------------------------------
  ;; A guest instruction's fields are known when it is translated, so every
  ;; test on them is decided then. STATIC-SPLIT lifts the static tests of an
  ;; expression to its top, as a tree of choices, and simplifies each
  ;; branch knowing the test's outcome (a bit of a field compared with
  ;; something else counts as a test of its value): bc's BO bits pick one
  ;; of its shapes, each covered on its own.

  (defun static-decided (x)
    "t, nil, or :unknown: the value of the static test X from the ranges of
     its operands"
    (if (and (consp x) (member (car x) '(< <= > >= = /=)) (= (length x) 3)
             (static-p (second x)) (static-p (third x)))
        (multiple-value-bind (l1 h1) (const-range (second x))
          (multiple-value-bind (l2 h2) (const-range (third x))
            (if (and l1 l2)
                (case (car x)
                  (< (cond ((< h1 l2) t) ((>= l1 h2) nil) (t :unknown)))
                  (<= (cond ((<= h1 l2) t) ((> l1 h2) nil) (t :unknown)))
                  (> (cond ((> l1 h2) t) ((<= h1 l2) nil) (t :unknown)))
                  (>= (cond ((>= l1 h2) t) ((< h1 l2) nil) (t :unknown)))
                  (= (cond ((and (= l1 h1 l2 h2)) t) ((or (< h1 l2) (> l1 h2)) nil) (t :unknown)))
                  (/= (cond ((and (= l1 h1 l2 h2)) nil) ((or (< h1 l2) (> l1 h2)) t) (t :unknown))))
                :unknown)))
        :unknown))

  (defun static-fold (x)
    "X with its choices on constant tests made and static tests the ranges
     decide replaced by their value"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (let ((x (cons (car x) (mapcar #'static-fold (cdr x)))))
               (cond ((and (eq (car x) 'if) (= (length x) 4) (member (second x) '(t nil)))
                      (if (second x) (third x) (fourth x)))
                     ((and (eq (car x) 'not) (member (second x) '(t nil))) (not (second x)))
                     ((and (member (car x) '(< <= > >= = /=)) (= (length x) 3)
                           (integerp (second x)) (integerp (third x)))
                      (and (funcall (car x) (second x) (third x)) t))
                     ((and (eq (car x) 'b2i) (member (second x) '(t nil))) (if (second x) 1 0))
                     ((not (eq (static-decided x) :unknown)) (static-decided x))
                     (t (simp x)))))))

  (defun static-test-of (x)
    "the first static test X decides on: an (if test ...)'s, or (= bit 1)
     for a static bit compared with what is not static; nil when none"
    (cond ((atom x) nil)
          ((eq (car x) 'quote) nil)
          ((and (eq (car x) 'if) (= (length x) 4) (not (member (second x) '(t nil))) (static-p (second x)))
           (second x))
          ((and (member (car x) '(= /=)) (= (length x) 3))
           (flet ((bit-p (y) (and (static-p y) (not (integerp y))
                                  (multiple-value-bind (lo hi) (const-range y) (and lo (= lo 0) (= hi 1))))))
             (cond ((and (bit-p (third x)) (not (static-p (second x)))) `(= ,(third x) 1))
                   ((and (bit-p (second x)) (not (static-p (third x)))) `(= ,(second x) 1))
                   (t (some #'static-test-of (cdr x))))))
          (t (some #'static-test-of (cdr x)))))

  (defun static-assume (x test value)
    "X with TEST known to be VALUE (t or nil); for a test (= b 1), b itself
     is 1 when the test holds, and 0 when it does not only for a bit b (its
     range 0 to 1): a wider b (a shift type of 0 to 4) is then any value but 1"
    (let ((bit (and (consp test) (eq (car test) '=) (eql (third test) 1)
                    (or value
                        (multiple-value-bind (lo hi) (const-range (second test)) (and lo (= lo 0) (= hi 1))))
                    (second test))))
      (labels ((walk (y)
                 (cond ((equal y test) value)
                       ((and bit (equal y bit)) (if value 1 0))
                       ((atom y) y)
                       ((eq (car y) 'quote) y)
                       (t (cons (car y) (mapcar #'walk (cdr y)))))))
        (walk x))))

  (defun vocabulary-alternatives (expr kind)
    "other spellings of EXPR as a 64-bit register operand (KIND :i64),
     identities of the core vocabulary true on any host (a pair's
     *ALTERNATIVES*): a value known to fit 64 bits is also (wrap 64 value)
     (the spelling of a tile whose immediate is sign extended); a sum, and,
     or, xor of several is nested pairs; a bit is (b2i (= bit 1)) (a SETcc);
     (dpb v (byte s p) x) with S and P static is a mask, a shift and an or; a
     choice on a conjunction or disjunction is two choices, on (not c) the
     swapped one"
    (when (and (eq kind :i64) (consp expr))
      (let ((out nil))
        (when (and (not (member (car expr) '(wrap :reg :rf :slot :fpr))) (uwidth expr) (<= (uwidth expr) 64))
          (push `(wrap 64 ,expr) out)
          (when (< (uwidth expr) 64) (push `(wrap ,(uwidth expr) ,expr) out)))
        (when (and (member (car expr) '(+ logand logior logxor)) (> (length expr) 3))
          (push (reduce (lambda (a b) (list (car expr) a b)) (cdr expr)) out))
        ;; ROTL32 doubled into 64 bits (Book I's rotl32x), masked: the
        ;; 32-bit rotate itself when the mask is within the low word
        (when (and (eq (car expr) 'logand) (= (length expr) 3) (static-p (third expr))
                   (consp (second expr)) (eq (car (second expr)) 'logior) (= (length (second expr)) 3))
          (let ((hi (second (second expr))) (lo (third (second expr))))
            (when (and (consp hi) (eq (car hi) 'ash) (eql (third hi) 32) (equal (second hi) lo)
                       (eql (uwidth lo) 32))
              (push `(if (= (ash ,(third expr) -32) 0) (logand ,lo ,(third expr)) ,expr) out))))
        ;; a narrow value as a mask (AND r/m64, r64 with the mask loaded)
        (when (and (eq (car expr) 'wrap) (integerp (second expr)) (< 0 (second expr) 64)
                   (not (static-p (third expr))) (uwidth (third expr)) (<= (uwidth (third expr)) 64)
                   (not (and (consp (third expr)) (eq (car (third expr)) 'logand))))
          (push `(logand ,(third expr) ,(1- (ash 1 (second expr)))) out))
        ;; a halfword byte swap: the word's, shifted down (MOVZX, BSWAP r32, SHR)
        (when (and (eq (car expr) 'bswap) (eql (second expr) 16)
                   (uwidth (third expr)) (<= (uwidth (third expr)) 16))
          (push `(ash (bswap 32 ,(third expr)) -16) out))
        (when (and (eq (car expr) 'bit-at) (static-p (third expr)))
          (push `(b2i (= ,expr 1)) out))
        (when (and (eq (car expr) 'dpb) (consp (third expr)) (eq (car (third expr)) 'byte)
                   (integerp (second (third expr))) (static-p (third (third expr))))
          (let ((sz (second (third expr))) (pos (third (third expr))))
            (when (and (uwidth (fourth expr)) (<= (uwidth (fourth expr)) 64))
              (push (simp `(logior (logand ,(fourth expr) (wrap 64 (lognot (ash ,(1- (ash 1 sz)) ,pos))))
                                   (ash (wrap ,sz ,(second expr)) ,pos)))
                    out))))
        (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr)))
          (let ((c (second expr)) (a (third expr)) (b (fourth expr)))
            (cond ((and (eq (car c) 'if) (= (length c) 4) (null (fourth c)))    ; (and p q)
                   (push `(if ,(second c) (if ,(third c) ,a ,b) ,b) out))
                  ((and (eq (car c) 'if) (= (length c) 4) (eq (third c) t))     ; (or p q)
                   (push `(if ,(second c) ,a (if ,(fourth c) ,a ,b)) out))
                  ((and (eq (car c) 'if) (= (length c) 4) (equal (second c) (third c))) ; (or p q) as (if p p q)
                   (push `(if ,(second c) ,a (if ,(fourth c) ,a ,b)) out))
                  ((eq (car c) 'not) (push `(if ,(second c) ,b ,a) out)))))
        (nreverse out))))

  (defun static-split (x &optional (depth 0))
    "X as a tree of (if static-test a b) whose leaves test no static thing"
    (let* ((x (static-fold x)) (test (and (< depth 8) (static-test-of x))))
      (if test
          (list 'if test
                (static-split (static-assume x test t) (1+ depth))
                (static-split (static-assume x test nil) (1+ depth)))
          x))))

;;; ---- the rewrites --------------------------------------------------------------

;; the carry out of a w-bit addition: the wrapped sum is below an operand
(defrewrite carry-out-compare (w a b)
  (carry-out w a b)
  (b2i (< (wrap w (+ a b)) a)))

;; the carry of a subtraction b - a as ~a + b + 1: b >= a, unsigned
(defrewrite carry-out-sub (w a b)
  (carry-out w (wrap w (lognot a)) b 1)
  (b2i (<= (wrap w a) (wrap w b))))

;; subtract-from: ~a + b + 1 = b - a (modulo 2^w, for any a)
(defrewrite complement-add-is-sub (w a b)
  (wrap w (+ (lognot a) b 1))
  (wrap w (- b a)))

;; negation: ~a + 1 = -a (modulo 2^w)
(defrewrite complement-inc-is-neg (w a)
  (wrap w (+ (lognot a) 1))
  (wrap w (- a)))

;; the same with the complement already a w-bit value (the normal form keeps
;; a same-width wrap: it marks a register value)
(defrewrite wrapped-complement-add-is-sub (w a b)
  (wrap w (+ (wrap w (lognot a)) b 1))
  (wrap w (- b a)))

(defrewrite wrapped-complement-inc-is-neg (w a)
  (wrap w (+ (wrap w (lognot a)) 1))
  (wrap w (- a)))

;; AArch32's AddWithCarry (Arm ARM J1.1.3) spells a subtraction b - a as b +
;; ~a + 1, the complement second, with its carry in written out
(defrewrite complement-second-add-is-sub (w a b)
  (wrap w (+ b (wrap w (lognot a)) 1))
  (wrap w (- b a)))

(defrewrite carry-out-sub-second (w a b)
  (carry-out w b (wrap w (lognot a)) 1)
  (b2i (<= (wrap w a) (wrap w b))))

;; the carry out of a w-bit addition with no carry in
(defrewrite carry-out-compare-cin (w a b)
  (carry-out w a b 0)
  (b2i (< (wrap w (+ a b)) (wrap w a))))

;; the signed overflow of a w-bit addition: the operands' signs agree and the
;; sum's differs [HD13, 2-13]
(defrewrite add-overflow-signs (w a b)
  (add-overflow w a b 0)
  (bit-at (logand (logxor (wrap w a) (wrap w (+ a b))) (logxor (wrap w b) (wrap w (+ a b)))) (- w 1)))

;; the signed overflow of b - a: the operands' signs differ and the
;; difference's differs from b's [HD13, 2-13]
(defrewrite add-overflow-sub (w a b)
  (add-overflow w b (wrap w (lognot a)) 1)
  (bit-at (logand (logxor (wrap w a) (wrap w b)) (logxor (wrap w b) (wrap w (- b a)))) (- w 1)))

;; a bit's complement: 1 - bit k of x is 1 when the bit is 0 (AArch32's
;; conditions negate a flag so, state.lisp's CONDITION-HOLDS)
(defrewrite bit-complement (x k)
  (- 1 (bit-at x k))
  (b2i (= (bit-at x k) 0)))

;; a test of a 0/1 value against 1 is the test itself
(defrewrite b2i-is-one (tt)
  (b2i (= (b2i tt) 1))
  (b2i tt))

;; 1 - a is 1 exactly when a is 0
(defrewrite one-minus-is-one (a)
  (b2i (= (- 1 a) 1))
  (b2i (= a 0)))

;; a 0/1 value is 0 exactly when its test fails
(defrewrite b2i-is-zero (tt)
  (b2i (= (b2i tt) 0))
  (b2i (not tt)))

(defrewrite not-equal (a b)
  (b2i (not (= a b)))
  (b2i (/= a b)))
