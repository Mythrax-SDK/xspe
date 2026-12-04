;;;; prove.lisp - proofs, not samples: a host plan equals the guest's semantics, by SAT.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Method: bit-blasting to an and-inverter graph and CDCL [GRASP99] [CHAFF01],
;;;; after ucas 7677671a src/sat.c and src/nodesat.c (docs/refs.md, docs/meta.md).
;;;;
;;;; A covering (tile.lisp) is a tree of host operations meant to compute what
;;;; a guest instruction writes. Both sides are expressions in the core
;;;; vocabulary, over exact integers (docs/lisp.md). PROVE-SAME asks whether
;;;; two such expressions differ for some value of their inputs:
;;;;
;;;;  - every integer is a vector of AIG literals, least significant first, in
;;;;    two's complement with its last bit repeated forever (a sign-extended
;;;;    vector): (- x), (lognot x), comparisons and right shifts are exact on
;;;;    negative values too;
;;;;  - an operation computes only the low bits its consumer needs: under
;;;;    (wrap 64 ...) a product is 64 bits wide, not 128 (NEED);
;;;;  - a sum's or a product's operands, nested sums or products flattened,
;;;;    are added or multiplied in one order whatever grouping and order the
;;;;    expression writes, so (a + b) + c and c + (b + a), or a * b and b * a,
;;;;    are one circuit: two adder or multiplier structures would otherwise
;;;;    have to be proved equal, which is hard for CDCL. A product is as wide
;;;;    as its operands' widths summed (32-bit signed operands: 64 bits, the
;;;;    bits above copies of its sign), as a host's 64-bit product read as
;;;;    signed is;
;;;;  - inputs: a guest register (:reg r) is an unsigned value of the pair's
;;;;    register width, an instruction field an unsigned value of its width;
;;;;    with an ISA in scope (*PROVE-ISA*), a register of another file (:rf F
;;;;    n) or (:rf F) is an input of the file's declared width (0 for its
;;;;    :zero-reads register), (:fpr n) the PowerPC pair's name for (:rf fpr
;;;;    n), and a flags field (:flag F f [i]) the declared bits of its
;;;;    register (docs/norm.md), so a field and its register agree;
;;;;    LET-bound variables hold vectors, so a plan's shared operands are
;;;;    blasted once;
;;;;  - memory is a function from addresses to bytes. Each byte read gets
;;;;    fresh inputs, and Ackermann's constraints (equal addresses, equal
;;;;    bytes) make every counterexample a real memory. A store is the list
;;;;    of its bytes and their addresses: two stores are the same effect when
;;;;    their bytes and addresses are equal, whatever their byte order;
;;;;  - the miter "the two sides differ, and the memory is a function" goes to
;;;;    the solver: UNSAT is a proof for every input, SAT a counterexample.
;;;;
;;;; ctil has the graph and the solver in C (tools/ctil/src/sat.c: %AIG-AND,
;;;; %AIG-SAT ...). Another Common Lisp (ECL, the oracle) gets the reference
;;;; below: the same graph and a plain DPLL, slower but equal in its answers.
;;;;
;;;; What is proved is the expression symexec.lisp extracts from the guest's
;;;; semantics body against the composition of the host tiles' bodies (each
;;;; also found by symexec); symexec itself is trusted. An operation outside
;;;; the vocabulary below makes the question :UNSUPPORTED, never a proof.
;;;; Floats are not bit-blasted: see docs/meta.md, "Floats".

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(prove-same prove-store-same plan-expr prove-report *prove-budget*))

  ;; ---- the graph ---------------------------------------------------------------
  ;; A literal is 2 * node + negated; 0 is false, 1 is true.

  #+ctil
  (progn
    (defun aig-reset () (%aig-reset))
    (defun aig-input () (%aig-input))
    (defun aig-and (a b) (%aig-and a b))
    (defun aig-or (a b) (%aig-or a b))
    (defun aig-xor (a b) (%aig-xor a b))
    (defun aig-mux (s a b) (%aig-mux s a b))
    (defun aig-sat (l budget) (%aig-sat l budget))
    (defun aig-value (l) (%aig-value l))
    (defun aig-stats () (%aig-stats))
    ;; the evaluator runs ctil's own versions of the gates and the bit vectors below (tools/ctil/src/blast.c)
    (%native-eval 'aig-and)
    (%native-eval 'aig-or)
    (%native-eval 'aig-xor)
    (%native-eval 'aig-mux))

  #-ctil
  (progn
    ;; the reference: one graph in adjustable vectors, structurally hashed;
    ;; a DPLL with unit propagation over the Tseitin clauses of the cone
    (defvar *aig-f0* nil)
    (defvar *aig-f1* nil)
    (defvar *aig-hash* nil)
    (defvar *aig-model* nil)
    (defun aig-reset ()
      (setq *aig-f0* (make-array 1 :adjustable t :fill-pointer 1 :initial-element 0)
            *aig-f1* (make-array 1 :adjustable t :fill-pointer 1 :initial-element 0)
            *aig-hash* (make-hash-table :test 'equal) *aig-model* nil)
      t)
    (defun aig-node (a b)
      (unless *aig-f0* (aig-reset))
      (vector-push-extend a *aig-f0*)
      (vector-push-extend b *aig-f1*)
      (1- (length *aig-f0*)))
    (defun aig-input () (* 2 (aig-node 0 0)))
    (defun aig-and (a b)
      (when (> a b) (rotatef a b))
      (cond ((or (= a 0) (= a (logxor b 1))) 0)
            ((or (= a 1) (= a b)) b)
            (t (let ((k (list a b)))
                 (or (gethash k *aig-hash*)
                     (setf (gethash k *aig-hash*) (* 2 (aig-node a b))))))))
    (defun aig-or (a b) (logxor 1 (aig-and (logxor a 1) (logxor b 1))))
    (defun aig-xor (a b)
      (cond ((= a 0) b) ((= b 0) a) ((= a 1) (logxor b 1)) ((= b 1) (logxor a 1))
            ((= a b) 0) ((= a (logxor b 1)) 1)
            (t (let ((x (aig-and a (logxor b 1))) (y (aig-and (logxor a 1) b))) (aig-or x y)))))
    (defun aig-mux (s a b)
      (cond ((or (= s 1) (= a b)) a) ((= s 0) b)
            (t (let ((x (aig-and s a)) (y (aig-and (logxor s 1) b))) (aig-or x y)))))
    (defun aig-eval (l vals)
      (logxor (logand l 1) (aref vals (ash l -1))))
    (defun aig-sat (goal budget)
      (declare (ignore budget))
      (if (= goal 0)
          :unsat
          (let* ((n (length *aig-f0*)) (cone nil) (seen (make-array n :initial-element nil)))
            (labels ((visit (v)
                       (unless (or (= v 0) (aref seen v))
                         (setf (aref seen v) t)
                         (push v cone)
                         (unless (and (= (aref *aig-f0* v) 0) (= (aref *aig-f1* v) 0))
                           (visit (ash (aref *aig-f0* v) -1))
                           (visit (ash (aref *aig-f1* v) -1))))))
              (visit (ash goal -1)))
            (let ((clauses (list (list goal) (list 1))))
              (dolist (v cone)
                (let ((a (aref *aig-f0* v)) (b (aref *aig-f1* v)) (o (* 2 v)))
                  (unless (and (= a 0) (= b 0))
                    (push (list (logxor o 1) a) clauses)
                    (push (list (logxor o 1) b) clauses)
                    (push (list o (logxor a 1) (logxor b 1)) clauses))))
              (let ((as (make-array n :initial-element nil)))
                (setf (aref as 0) 0)
                (labels ((val (l) (let ((x (aref as (ash l -1)))) (and x (logxor x (logand l 1)))))
                         (unit (trail)
                           ;; propagate to a fixed point; nil on a conflict
                           (loop
                             (let ((changed nil))
                               (dolist (c clauses)
                                 (let ((free nil) (nfree 0) (sat nil))
                                   (dolist (l c)
                                     (let ((x (val l)))
                                       (cond ((eql x 1) (setq sat t))
                                             ((null x) (incf nfree) (setq free l)))))
                                   (unless sat
                                     (cond ((= nfree 0) (return-from unit nil))
                                           ((= nfree 1)
                                            (setf (aref as (ash free -1)) (logxor 1 (logand free 1)))
                                            (push (ash free -1) (car trail))
                                            (setq changed t))))))
                               (unless changed (return t)))))
                         (undo (trail) (dolist (v (car trail)) (setf (aref as v) nil)))
                         (dpll ()
                           (let ((trail (list nil)))
                             (if (not (unit trail))
                                 (progn (undo trail) nil)
                                 (let ((v (find-if (lambda (v) (null (aref as v))) cone)))
                                   (if (null v)
                                       t
                                       (or (progn (setf (aref as v) 1) (dpll))
                                           (progn (setf (aref as v) 0) (dpll))
                                           (progn (setf (aref as v) nil) (undo trail) nil))))))))
                  (if (dpll)
                      (let ((vals (make-array n :initial-element 0)))
                        (dotimes (v n)
                          (setf (aref vals v)
                                (if (and (= (aref *aig-f0* v) 0) (= (aref *aig-f1* v) 0))
                                    (or (aref as v) 0)
                                    (logand (aig-eval (aref *aig-f0* v) vals) (aig-eval (aref *aig-f1* v) vals)))))
                        (setq *aig-model* vals)
                        :sat)
                      :unsat)))))))
    (defun aig-value (l)
      (if (and *aig-model* (< (ash l -1) (length *aig-model*))) (aig-eval l *aig-model*) 0))
    (defun aig-stats () (list (if *aig-f0* (length *aig-f0*) 0) 0 0)))

  ;; ---- bit vectors ------------------------------------------------------------
  ;; A vector of literals, least significant first, sign-extended: bit i of a
  ;; vector shorter than i is its last bit.

  (defun bv-bit (v i) (svref v (min i (1- (length v)))))

  (defun bv-make (n fn)
    "a vector of N bits, bit i being (FN i)"
    (let ((v (make-array (max n 1) :initial-element 0)))
      (dotimes (i n v) (setf (svref v i) (funcall fn i)))))

  (defun bv-const (k)
    "the integer K"
    (let ((n (1+ (integer-length k))))
      (bv-make n (lambda (i) (if (logbitp i k) 1 0)))))

  (defun bv-trim (v)
    "V without the top bits that repeat the one below them: the same value,
     its shortest vector"
    (let ((n (length v)))
      (loop while (and (> n 1) (eql (svref v (1- n)) (svref v (- n 2)))) do (decf n))
      (if (= n (length v)) v (bv-make n (lambda (i) (svref v i))))))

  (defun bv-before (a b)
    "a total order on vectors (shorter first, then by literals from bit 0)"
    (cond ((/= (length a) (length b)) (< (length a) (length b)))
          (t (dotimes (i (length a) nil)
               (unless (eql (svref a i) (svref b i)) (return (< (svref a i) (svref b i))))))))

  (defun bv-unsigned (bits)
    "BITS (a vector of literals) as an unsigned value: a 0 sign bit appended"
    (bv-make (1+ (length bits)) (lambda (i) (if (< i (length bits)) (svref bits i) 0))))

  (defun bv-input (n)
    "a fresh unsigned N-bit input"
    (bv-make (1+ n) (lambda (i) (if (< i n) (aig-input) 0))))

  (defun bv-width (len need) (if need (max 1 (min need len)) len))

  (defun bv-low (v n)
    "the low N bits of V, as an unsigned value"
    (bv-make (1+ n) (lambda (i) (if (< i n) (bv-bit v i) 0))))

  (defun bv-sext (v n)
    "the low N bits of V read as an N-bit two's complement value"
    (bv-make n (lambda (i) (bv-bit v i))))

  (defun bv-not (v) (bv-make (length v) (lambda (i) (logxor 1 (svref v i)))))

  (defun bv-logic (fn a b need)
    (bv-make (bv-width (max (length a) (length b)) need)
             (lambda (i) (funcall fn (bv-bit a i) (bv-bit b i)))))

  (defun bv-add (a b cin need)
    "A + B + CIN (a literal)"
    (let* ((n (bv-width (1+ (max (length a) (length b))) need))
           (v (make-array n :initial-element 0)) (c cin))
      (dotimes (i n v)
        (let* ((x (bv-bit a i)) (y (bv-bit b i)) (xy (aig-xor x y)))
          (setf (svref v i) (aig-xor xy c))
          (setq c (aig-or (aig-and x y) (aig-and xy c)))))))

  (defun bv-neg (a need) (bv-add (bv-not a) (bv-const 0) 1 need))
  (defun bv-sub (a b need) (bv-add a (bv-not b) 1 need))

  (defun bv-mul (a b need)
    "A * B: modulo 2^w, two's complement products are those of the w-bit
     truncations, so a w-bit shift-and-add array is exact for w >= the sum of
     the widths"
    (let* ((n (bv-width (+ (length a) (length b)) need))
           (acc (bv-make n (lambda (i) (declare (ignore i)) 0))))
      (dotimes (j n acc)
        (let ((bj (bv-bit b j)))
          (unless (eql bj 0)
            (let ((pp (bv-make n (lambda (i) (if (< i j) 0 (aig-and bj (bv-bit a (- i j))))))))
              (setq acc (bv-add acc pp 0 n))))))))

  (defun bv-mux (s a b need)
    (bv-make (bv-width (max (length a) (length b)) need)
             (lambda (i) (aig-mux s (bv-bit a i) (bv-bit b i)))))

  (defun bv-eq (a b)
    "the literal a = b"
    (let ((r 1))
      (dotimes (i (max (length a) (length b)) r)
        (setq r (aig-and r (logxor 1 (aig-xor (bv-bit a i) (bv-bit b i))))))))

  (defun bv-lt (a b)
    "the literal a < b (signed, exact vectors)"
    (bv-bit (bv-sub a b nil) (max (length a) (length b))))

  (defun bv-zerop (a)
    (let ((r 1))
      (dotimes (i (length a) r) (setq r (aig-and r (logxor 1 (svref a i)))))))

  (defun bv-shl-const (v k need)
    (if (and need (>= k need))
        (bv-const 0)
        (bv-make (bv-width (+ (length v) k) need) (lambda (i) (if (< i k) 0 (bv-bit v (- i k)))))))

  (defun bv-shr-const (v k)
    (bv-make (max 1 (- (length v) k)) (lambda (i) (bv-bit v (+ i k)))))

  (defun bv-shl-var (v c need)
    "V shifted left by the unsigned value C (an exact vector, sign 0)"
    (when (and (null need) (> (1- (length c)) 8))
      (throw 'unprovable '(:unsupported "a left shift by a count of more than 8 bits, in an exact context")))
    (let* ((cbits (1- (length c)))
           (w (or need (+ (length v) (1- (ash 1 cbits)))))
           (x (bv-make w (lambda (i) (bv-bit v i))))
           (big 0))
      (dotimes (j cbits)
        (if (< (ash 1 j) w)
            (let ((s (svref c j)) (k (ash 1 j)) (y x))
              (setq x (bv-make w (lambda (i) (aig-mux s (if (< i k) 0 (svref y (- i k))) (svref y i))))))
            (setq big (aig-or big (svref c j)))))
      (bv-make w (lambda (i) (aig-and (logxor big 1) (svref x i))))))

  (defun bv-shr-var (v c)
    "V shifted right (arithmetically) by the unsigned value C"
    (let* ((cbits (1- (length c))) (w (length v)) (x v) (big 0) (sign (svref v (1- w))))
      (dotimes (j cbits)
        (if (< (ash 1 j) w)
            (let ((s (svref c j)) (k (ash 1 j)) (y x))
              (setq x (bv-make w (lambda (i) (aig-mux s (bv-bit y (+ i k)) (svref y i))))))
            (setq big (aig-or big (svref c j)))))
      (bv-make w (lambda (i) (aig-mux big sign (svref x i))))))

  (defun bv-integer-length (v)
    "(integer-length v): the position after the highest bit unlike the sign"
    (let* ((n (length v)) (sign (svref v (1- n))) (r (bv-const 0)))
      (dotimes (i (1- n) r)
        (setq r (bv-mux (aig-xor (svref v i) sign) (bv-const (1+ i)) r nil)))))

  (defun bv-logcount (v)
    "(logcount v): the bits unlike the sign, summed by an adder chain"
    (let* ((n (length v)) (sign (svref v (1- n))) (r (bv-const 0)))
      (dotimes (i (1- n) r)
        (setq r (bv-add r (bv-unsigned (vector (aig-xor (svref v i) sign))) 0 nil)))))

  (defun lits-equal (a b)
    (and (= (length a) (length b))
         (dotimes (i (length a) t) (unless (eql (svref a i) (svref b i)) (return nil)))))

  #+ctil
  (dolist (f '(bv-bit bv-const bv-trim bv-before bv-unsigned bv-input bv-low bv-sext bv-not bv-logic bv-add bv-neg
               bv-sub bv-mul bv-mux bv-eq bv-lt bv-zerop bv-shl-const bv-shr-const bv-shl-var bv-shr-var
               bv-integer-length bv-logcount lits-equal))
    (%native-eval f))

  ;; ---- blasting expressions ---------------------------------------------------

  (defvar *prove-fields* nil "alist: field symbol -> width (an unsigned input)")
  (defvar *prove-reg-width* 64 "the width of a guest register (:reg r)")
  (defvar *prove-isa* nil "the ISA whose register files (:rf F n) and fields (:flag F f [i]) name; nil: none")
  (defvar *prove-slots* nil "alist: state slot name -> width ((:slot s) leaves, unsigned inputs)")
  (defvar *prove-inputs* nil "alist: leaf -> vector, made on first use")
  (defvar *prove-bytes* nil "((address-vector . byte-vector) ...): memory reads, for Ackermann's constraints")
  (defvar *prove-budget* 200000 "conflicts before a question is :unknown")

  (defun unprovable (why x)
    (throw 'unprovable (list :unsupported (format nil "~A: ~S" why x))))

  (defun leaf-input (key width)
    (or (cdr (assoc key *prove-inputs* :test #'equal))
        (let ((v (bv-input width)))
          (push (cons key v) *prove-inputs*)
          v)))

  (defun prove-file (x)
    "the register file X ((:rf F ...) or (:flag F ...)) names, of *PROVE-ISA*"
    (unless *prove-isa* (unprovable "a register file with no ISA in scope (*PROVE-ISA*)" x))
    (or (core::regs-file *prove-isa* (second x) nil)
        (unprovable (format nil "a register file ~S does not declare" *prove-isa*) x)))

  (defun rf-input (x)
    "(:rf F n) or (:rf F): an input of F's width; its :zero-reads register 0"
    (let* ((f (prove-file x)) (w (core::rf-width f)) (n (third x)))
      (unless (integerp w) (unprovable "a register file whose width is a model's value" x))
      (cond ((and (cddr x) (not (core::rf-count f))) (unprovable "a number for a single register" x))
            ((and (null (cddr x)) (core::rf-count f)) (unprovable "a file's register without its number" x)))
      (let ((v (leaf-input (if (cddr x) (list :rf (core::rf-name f) n) (list :rf (core::rf-name f))) w))
            (z (core::rf-zero-reads f)))
        (if z
            (bv-mux (bv-eq (blast n nil nil) (bv-const z)) (bv-const 0) v nil)
            v))))

  (defun flag-bits (x)
    "(:flag F f [i]) as the bits of its register: (ldb (byte width pos) (:rf F))"
    (let* ((f (prove-file x))
           (field (prove-field f (third x) x)))
      (when (core::rf-count f) (unprovable "a field of a file of several registers" x))
      `(ldb (byte ,(third field) ,(core::field-pos field (fourth x))) (:rf ,(second x)))))

  (defun prove-field (f name x)
    "field NAME of register file F, (name lsb width count stride); X names it"
    (or (find name (core::rf-fields f) :key #'first :test #'core::same-name-p)
        (unprovable "a field its register does not declare" x)))

  (defun const-int (x env)
    "X as a constant integer when it is one (a number or a constant
     expression without leaves), else nil"
    (cond ((integerp x) x)
          ((and (consp x) (member (car x) '(+ - * ash)) (null env))
           (let ((args (mapcar (lambda (a) (const-int a nil)) (cdr x))))
             (and (every #'integerp args) (apply (symbol-function (car x)) args))))
          (t nil)))

  (defun mem-byte (addr)
    "the byte at ADDR (a 32-bit address vector): fresh inputs per address"
    (let ((hit (find-if (lambda (b) (lits-equal (car b) addr)) *prove-bytes*)))
      (if hit
          (cdr hit)
          (let ((v (bv-input 8)))
            (push (cons addr v) *prove-bytes*)
            v))))

  (defun byte-address (a j)
    "the address of byte J of an access at A: (wrap 32 (+ a j))"
    (bv-low (bv-add a (bv-const j) 0 33) 32))

  (defun mem-value (n addr big-endian)
    "the N-bit value at ADDR"
    (let* ((k (floor n 8)) (v (make-array (1+ n) :initial-element 0)))
      (dotimes (j k v)
        (let ((b (mem-byte (byte-address addr j))) (pos (if big-endian (- k 1 j) j)))
          (dotimes (i 8) (setf (svref v (+ (* 8 pos) i)) (svref b i)))))))

  (defun head-name (x) (and (consp x) (symbolp (car x)) (symbol-name (car x))))

  (defun blast (x env need)
    "the vector of integer expression X; only its low NEED bits (all when
     nil) are wanted. ENV: alist symbol -> vector (LET variables)"
    (cond
      ((integerp x) (bv-const x))
      ((symbolp x)
       (let ((b (assoc x env)))
         (cond (b (cdr b))
               ((assoc x *prove-fields*) (leaf-input x (cdr (assoc x *prove-fields*))))
               ((and (constantp x) (boundp x) (integerp (symbol-value x))) (bv-const (symbol-value x)))
               (t (unprovable "a free variable" x)))))
      ((atom x) (unprovable "not an integer" x))
      ;; a quoted integer (CASE's keys) is the integer
      ((and (eq (car x) 'quote) (integerp (second x))) (bv-const (second x)))
      ((eq (car x) :reg) (leaf-input x *prove-reg-width*))
      ((eq (car x) :fpr) (rf-input (list :rf :fpr (second x))))
      ((eq (car x) :rf) (rf-input x))
      ((eq (car x) :flag) (blast (flag-bits x) env need))
      ((eq (car x) :slot)
       (let ((w (cdr (assoc (second x) *prove-slots*))))
         (unless w (unprovable "a state slot of unknown width" x))
         (leaf-input x w)))
      ((not (symbolp (car x))) (unprovable "not a form" x))
      (t (blast-form x env need))))

  (defun blast-args (args env need)
    (mapcar (lambda (a) (blast a env need)) args))

  (defun flatten-args (op args)
    "ARGS of an associative OP with each nested (OP ...) spliced in"
    (loop for a in args
          append (if (and (consp a) (eq (car a) op)) (flatten-args op (cdr a)) (list a))))

  (defun blast-form (x env need)
    (let ((op (car x)) (name (head-name x)) (args (cdr x)))
      (cond
        ((eq op '+)
         (let ((vs (sort (mapcar #'bv-trim (blast-args (flatten-args '+ args) env need)) #'bv-before)))
           (if vs
               (let ((r (car vs))) (dolist (v (cdr vs) r) (setq r (bv-add r v 0 need))))
               (bv-const 0))))
        ((eq op '-)
         (let ((vs (blast-args args env need)))
           (if (null (cdr vs))
               (bv-neg (car vs) need)
               (let ((r (car vs))) (dolist (v (cdr vs) r) (setq r (bv-sub r v need)))))))
        ((eq op '*)
         (let ((vs (sort (mapcar #'bv-trim (blast-args (flatten-args '* args) env need)) #'bv-before)))
           (if vs
               (let ((r (car vs))) (dolist (v (cdr vs) r) (setq r (bv-mul r v need))))
               (bv-const 1))))
        ((eq op '1+) (bv-add (blast (car args) env need) (bv-const 1) 0 need))
        ((eq op '1-) (bv-sub (blast (car args) env need) (bv-const 1) need))
        ((member op '(logand logior logxor))
         (let* ((fn (cond ((eq op 'logand) #'aig-and) ((eq op 'logior) #'aig-or) (t #'aig-xor)))
                (vs (blast-args args env need))
                (r (bv-const (if (eq op 'logand) -1 0))))
           (dolist (v vs r) (setq r (bv-logic fn r v need)))))
        ((eq op 'lognot) (bv-not (blast (car args) env need)))
        ((member op '(logandc1 logandc2 logorc1 logorc2 lognand lognor logeqv))
         (let ((a (blast (first args) env need)) (b (blast (second args) env need)))
           (case op
             (logandc1 (bv-logic #'aig-and (bv-not a) b need))
             (logandc2 (bv-logic #'aig-and a (bv-not b) need))
             (logorc1 (bv-logic #'aig-or (bv-not a) b need))
             (logorc2 (bv-logic #'aig-or a (bv-not b) need))
             (lognand (bv-not (bv-logic #'aig-and a b need)))
             (lognor (bv-not (bv-logic #'aig-or a b need)))
             (t (bv-not (bv-logic #'aig-xor a b need))))))
        ((eq op 'ash) (blast-ash (first args) (second args) env need))
        ((eq op 'ldb)
         (let ((spec (first args)))
           (unless (and (consp spec) (eq (car spec) 'byte))
             (unprovable "a byte specifier" spec))
           (let ((s (const-int (second spec) nil)) (p (const-int (third spec) nil)))
             (unless s (unprovable "a variable field size" spec))
             (if p
                 (bv-low (bv-shr-const (blast (second args) env (+ s p)) p) s)
                 (bv-low (blast-ash (second args) `(- ,(third spec)) env s) s)))))
        ((eq op 'dpb)
         (let ((spec (second args)))
           (let ((s (and (consp spec) (const-int (second spec) nil)))
                 (p (and (consp spec) (const-int (third spec) nil))))
             (unless s (unprovable "a variable field size" spec))
             (unless p
               ;; at a variable place: mask, shift and or
               (let ((m (1- (ash 1 s))))
                 (return-from blast-form
                   (blast `(logior (logand ,(third args) (lognot (ash ,m ,(third spec))))
                                   (ash (logand ,(first args) ,m) ,(third spec)))
                          env need))))
             (let ((v (blast (first args) env s)) (old (blast (third args) env need)))
               (bv-make (bv-width (max (length old) (+ s p 1)) need)
                        (lambda (i) (if (and (>= i p) (< i (+ s p))) (bv-bit v (- i p)) (bv-bit old i))))))))
        ((eq op 'if)
         (let ((c (blast-bool (first args) env)))
           (cond ((eql c 1) (blast (second args) env need))
                 ((eql c 0) (blast (or (third args) 0) env need))
                 (t (bv-mux c (blast (second args) env need) (blast (or (third args) 0) env need) need)))))
        ((member op '(let let*))
         (let ((new env))
           (dolist (b (first args))
             (let ((var (if (consp b) (car b) b)) (init (if (consp b) (second b) nil)))
               (push (cons var (blast init (if (eq op 'let*) new env) nil)) new)))
           (blast-body (cdr args) new need)))
        ((eq op 'progn) (blast-body args env need))
        ((eq op 'the) (blast (second args) env need))
        ((eq op 'integer-length) (bv-integer-length (blast (car args) env nil)))
        ((eq op 'logcount) (bv-logcount (blast (car args) env nil)))
        ((member op '(mod floor truncate rem))
         (let ((m (const-int (second args) nil)))
           (unless (and m (> m 0) (= (logcount m) 1) (or (member op '(mod floor))))
             (unprovable "a division by other than a power of two" x))
           (let ((k (1- (integer-length m))))
             (if (eq op 'mod)
                 (bv-low (blast (first args) env k) k)
                 (bv-shr-const (blast (first args) env nil) k)))))
        ((member op '(min max))
         (let ((a (blast (first args) env nil)) (b (blast (second args) env nil)))
           (bv-mux (bv-lt a b) (if (eq op 'min) a b) (if (eq op 'min) b a) need)))
        ((eq op 'abs)
         (let ((a (blast (first args) env nil)))
           (bv-mux (svref a (1- (length a))) (bv-neg a nil) a need)))
        ;; memory: a function from addresses to bytes
        ((and name (or (string= name "MEM-READ") (string= name "X86-MEM")))
         (let ((n (const-int (first args) nil)))
           (unless n (unprovable "a variable access width" x))
           (mem-value n (bv-low (blast (second args) env 32) 32)
                      (and (string= name "MEM-READ") (not (member (third args) '(:le :little)))))))
        ((and name (> (length name) 13) (string= (subseq name 0 13) "HOST-MEM-READ"))
         (mem-value (parse-integer (subseq name 13)) (bv-low (blast (first args) env 32) 32) t))
        ;; an undefined result is any value
        ((and name (string= name "UNDEFINED"))
         (bv-input (or (const-int (first args) nil) 64)))
        ((and (macro-function op) (not (member name '("MEM-WRITE" "X86-STORE") :test #'string=)))
         (blast (macroexpand-1 x) env need))
        (t (unprovable "an operation the prover does not know" op)))))

  (defun blast-body (forms env need)
    (let ((v (bv-const 0)))
      (dolist (f forms v) (setq v (blast f env need)))))

  (defun blast-ash (x c env need)
    (let ((k (const-int c nil)))
      (cond ((and k (>= k 0)) (bv-shl-const (blast x env (and need (max 0 (- need k)))) k need))
            (k (bv-shr-const (blast x env (and need (+ need (- k)))) (- k)))
            (t
             (let* ((cv (blast c env nil)) (sign (svref cv (1- (length cv)))))
               (cond ((eql sign 0) (bv-shl-var (blast x env need) cv need))
                     ((eql sign 1) (bv-shr-var (blast x env nil) (bv-neg cv nil)))
                     (t (let ((v (blast x env nil)))
                          (bv-mux sign (bv-shr-var v (bv-low (bv-neg cv nil) (length cv)))
                                  (bv-shl-var v (bv-low cv (length cv)) need)
                                  need)))))))))

  (defun blast-bool (x env)
    "the literal of test X"
    (cond
      ((eq x t) 1)
      ((null x) 0)
      ((integerp x) 1)
      ((symbolp x)
       (unprovable "a variable as a test" x))
      ((atom x) (unprovable "a test" x))
      (t
       (let ((op (car x)) (args (cdr x)))
         (cond
           ((member op '(not null)) (logxor 1 (blast-bool (car args) env)))
           ((eq op 'and) (let ((r 1)) (dolist (a args r) (setq r (aig-and r (blast-bool a env))))))
           ((eq op 'or) (let ((r 0)) (dolist (a args r) (setq r (aig-or r (blast-bool a env))))))
           ((eq op 'if)
            (aig-mux (blast-bool (first args) env) (blast-bool (second args) env) (blast-bool (third args) env)))
           ((member op '(= /= < > <= >=))
            (let ((vs (blast-args args env nil)) (r 1))
              (loop for (a b) on vs while b
                    do (setq r (aig-and r (case op
                                            (= (bv-eq a b))
                                            (/= (logxor 1 (bv-eq a b)))
                                            (< (bv-lt a b))
                                            (> (bv-lt b a))
                                            (<= (logxor 1 (bv-lt b a)))
                                            (t (logxor 1 (bv-lt a b)))))))
              (if (and (eq op '/=) (cddr vs)) (unprovable "/= of more than two" x) r)))
           ;; EQL of two integers (CASE's test) is =: the prover's values are integers
           ((and (eq op 'eql) (= (length args) 2))
            (let ((vs (blast-args args env nil))) (bv-eq (first vs) (second vs))))
           ((eq op 'zerop) (bv-zerop (blast (car args) env nil)))
           ((eq op 'plusp) (let ((v (blast (car args) env nil)))
                             (aig-and (logxor 1 (svref v (1- (length v)))) (logxor 1 (bv-zerop v)))))
           ((eq op 'minusp) (let ((v (blast (car args) env nil))) (svref v (1- (length v)))))
           ((eq op 'oddp) (bv-bit (blast (car args) env 1) 0))
           ((eq op 'evenp) (logxor 1 (bv-bit (blast (car args) env 1) 0)))
           ((eq op 'logbitp)
            (let ((i (const-int (first args) nil)))
              (if i
                  (bv-bit (blast (second args) env (1+ i)) i)
                  (bv-bit (blast-ash (second args) `(- ,(first args)) env 1) 0))))
           ((eq op 'logtest)
            (logxor 1 (bv-zerop (bv-logic #'aig-and (blast (first args) env nil) (blast (second args) env nil) nil))))
           ((member op '(let let*))
            (let ((new env))
              (dolist (b (first args))
                (let ((var (if (consp b) (car b) b)) (init (if (consp b) (second b) nil)))
                  (push (cons var (blast init (if (eq op 'let*) new env) nil)) new)))
              (let ((r 1)) (dolist (f (cdr args) r) (setq r (blast-bool f new))))))
           ((eq op 'progn) (let ((r 1)) (dolist (f args r) (setq r (blast-bool f env)))))
           ((and (symbolp op) (macro-function op)) (blast-bool (macroexpand-1 x) env))
           (t (unprovable "a test the prover does not know" op)))))))

  ;; ---- stores: lists of (address . byte) ----------------------------------------

  (defun blast-store (x env)
    "the bytes a store expression writes, in address order: ((addr . byte) ...)"
    (let ((name (head-name x)))
      (cond
        ((null name) (unprovable "not a store" x))
        ((member (car x) '(let let*))
         (let ((new env))
           (dolist (b (second x))
             (push (cons (if (consp b) (car b) b) (blast (if (consp b) (second b) nil) (if (eq (car x) 'let*) new env) nil))
                   new))
           (blast-store (car (last (cddr x))) new)))
        ((or (string= name "MEM-WRITE") (string= name "X86-STORE"))
         (let* ((n (const-int (second x) nil)) (k (floor n 8)) (be (string= name "MEM-WRITE"))
                (a (bv-low (blast (third x) env 32) 32)) (v (blast (fourth x) env n)))
           (loop for j below k
                 collect (cons (byte-address a j)
                               (let ((pos (if be (- k 1 j) j)))
                                 (bv-make 9 (lambda (i) (if (< i 8) (bv-bit v (+ (* 8 pos) i)) 0))))))))
        (t (unprovable "not a store" x)))))

  ;; ---- the questions -------------------------------------------------------------

  (defun register-number (x)
    "the vector of a register's number X: a constant, a field's value or an
     expression of fields ((wrap 2 ra)); nil for anything else"
    (cond ((integerp x) (bv-const x))
          ((and (symbolp x) (assoc x *prove-fields*)) (leaf-input x (cdr (assoc x *prove-fields*))))
          ((and (consp x) (static-p x) (not (eq (car x) 'quote)))
           (let ((v (catch 'unprovable (blast x nil nil))))
             (and (vectorp v) v)))
          (t nil)))

  (defun ackermann ()
    "the literal: equal addresses read equal bytes (memory is a function),
     and registers whose numbers are equal hold equal values (each register
     file is one too: (:reg ra) and (:reg rb) are one register when ra = rb,
     (:rf F a) and (:rf F b) likewise, a register of one file never one of
     another)"
    (let ((r 1))
      (flet ((file (kind)
               (loop for (k . v) in *prove-inputs*
                     when (and (consp k) (eq (car k) kind) (register-number (second k)))
                       collect (cons (register-number (second k)) v)))
             (rf-files ()
               ;; (:rf F n) inputs, one group per file F
               (let ((groups nil))
                 (loop for (k . v) in *prove-inputs*
                       when (and (consp k) (eq (car k) :rf) (cddr k) (register-number (third k)))
                         do (let ((g (assoc (second k) groups)))
                              (if g
                                  (push (cons (register-number (third k)) v) (cdr g))
                                  (push (list (second k) (cons (register-number (third k)) v)) groups))))
                 (mapcar #'cdr groups))))
        (dolist (bytes (list* *prove-bytes* (file :reg) (rf-files)) r)
          (loop for (b1 . rest) on bytes
                do (dolist (b2 rest)
                     (setq r (aig-and r (aig-or (logxor 1 (bv-eq (car b1) (car b2)))
                                                (bv-eq (cdr b1) (cdr b2)))))))))))

  (defun bv-value (v)
    "V's value in the last model"
    (let ((n 0))
      (dotimes (i (length v))
        (when (= (aig-value (svref v i)) 1) (setq n (logior n (ash 1 i)))))
      (if (= (aig-value (svref v (1- (length v)))) 1) (- n (ash 1 (length v))) n)))

  (defun counterexample ()
    (append (mapcar (lambda (i) (cons (car i) (bv-value (cdr i)))) (reverse *prove-inputs*))
            (and *prove-bytes*
                 (list (cons :memory (mapcar (lambda (b) (cons (bv-value (car b)) (bv-value (cdr b))))
                                             (reverse *prove-bytes*)))))))

  (defun miter (differ assume)
    "solve DIFFER (a literal) under ASSUME and memory as a function"
    (let* ((goal (aig-and differ (aig-and assume (ackermann))))
           (r (aig-sat goal *prove-budget*)))
      (case r
        (:unsat (list :proved))
        (:sat (list :refuted (counterexample)))
        (t (list :unknown)))))

  (defmacro with-prover ((fields reg-width slots isa) &body body)
    `(let ((*prove-fields* ,fields) (*prove-reg-width* ,reg-width) (*prove-slots* ,slots)
           (*prove-isa* ,isa) (*prove-inputs* nil) (*prove-bytes* nil))
       (aig-reset)
       (catch 'unprovable ,@body)))

  (defun prove-same (a b &key fields (reg-width 64) slots assume (isa *prove-isa*))
    "-> (:proved), (:refuted counterexample), (:unknown) or (:unsupported
     why): is integer expression A equal to B for every value of the guest
     registers (:reg r) (REG-WIDTH bits), of FIELDS ((symbol . width) ...),
     of the state SLOTS ((name . width) ...: (:slot name) leaves), of ISA's
     other registers (:rf F n) and of memory, where ASSUME (a test, or nil)
     holds?"
    (with-prover (fields reg-width slots isa)
      (let* ((va (blast a nil nil)) (vb (blast b nil nil))
             (pre (if assume (blast-bool assume nil) 1)))
        (miter (logxor 1 (bv-eq va vb)) pre))))

  (defun prove-store-same (a b &key fields (reg-width 64) slots assume (isa *prove-isa*))
    "as PROVE-SAME for two stores: the same bytes at the same addresses"
    (with-prover (fields reg-width slots isa)
      (let ((sa (blast-store a nil)) (sb (blast-store b nil))
            (pre (if assume (blast-bool assume nil) 1)))
        (if (/= (length sa) (length sb))
            (list :refuted (list (cons :bytes (list (length sa) (length sb)))))
            (let ((same 1))
              (loop for (aa . ab) in sa for (ba . bb) in sb
                    do (setq same (aig-and same (aig-and (bv-eq aa ba) (bv-eq ab bb)))))
              (miter (logxor 1 same) pre))))))

  ;; ---- plans as expressions --------------------------------------------------------

  (defvar *host-trapped* nil
    "set when a tile of a plan run (PLAN-EXPR's :traps) met its trap conditions")

  (defun plan-expr (plan tiles operand &key (uncovered 0) traps)
    "the expression a PLAN (tile.lisp) computes: each tile's body with its
     operands LET-bound to what its children compute, as the machine sees
     them: (OPERAND kind expr) (a register holds (wrap 64 x), an immediate
     its encoded bits...). TILES: the tile set the plan was made from. A
     static choice (:static test a b) is (if test a b); a branch with no
     cover (nil) is UNCOVERED, 0 for a proof (the guards exclude it). With
     TRAPS, a tile whose trap conditions (its :traps, each 1 when it traps)
     hold sets *HOST-TRAPPED* when the expression runs."
    (labels ((expr (plan)
               (cond
                 ((null plan) uncovered)
                 ((eq (car plan) :leaf) (second plan))
                 ((eq (car plan) :static)
                  `(if ,(second plan) ,(expr (third plan)) ,(expr (fourth plan))))
                 (t
                  (let ((tile (find (second plan) tiles :key (lambda (x) (getf x :op)) :test #'equal)))
                    (unless tile (throw 'unprovable (list :unsupported (format nil "no tile ~S" (second plan)))))
                    `(let ,(loop for p in (getf tile :params)
                                 for k in (fourth plan)
                                 for c in (cddddr plan)
                                 collect (list p (funcall operand k (expr c))))
                       ,@(when (and traps (getf tile :traps))
                           `((when (or ,@(mapcar (lambda (tr) `(= ,tr 1)) (getf tile :traps)))
                               (setq *host-trapped* t))))
                       ,(getf tile :body)))))))
      (expr plan)))

  ;; ---- reports ---------------------------------------------------------------------

  (defun prove-report (title rows)
    "ROWS: ((name status microseconds) ...); prints the counts (times only
     with KIT_PROVE_TIMES set: golden files stay stable)"
    (let ((times (%getenv-safe "KIT_PROVE_TIMES")) (*print-pretty* nil))
      (dolist (r rows)
        (format t "~(~A~): ~(~A~)~@[ ~A~]~@[ ~Dus~]~%" (first r) (car (second r))
                (and (member (car (second r)) '(:refuted :unsupported)) (format nil "~S" (second (second r))))
                (and times (third r))))
      (format t "~A: ~D coverings, ~D proved, ~D refuted, ~D unknown, ~D unsupported~@[, ~D ms~]~%"
              title (length rows)
              (count :proved rows :key #'caadr) (count :refuted rows :key #'caadr)
              (count :unknown rows :key #'caadr) (count :unsupported rows :key #'caadr)
              (and times (round (reduce #'+ (mapcar #'third rows)) 1000)))))

  (defun %getenv-safe (name)
    #+ctil (%getenv name)
    #-ctil (declare (ignore name))
    #-ctil nil)

  (defmacro timed (&body body)
    "-> BODY's value and the microseconds it took"
    (let ((t0 (gensym "T")))
      `(let ((,t0 (get-internal-real-time)))
         (values (progn ,@body)
                 (round (* (- (get-internal-real-time) ,t0) 1000000) internal-time-units-per-second))))))
