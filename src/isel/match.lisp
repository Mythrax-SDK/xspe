;;;; match.lisp - matching guest semantics against host semantics: canonical forms, unification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Nobody writes guest-to-host rules. Both sides describe their operations
;;;; in the core vocabulary (docs/isel.md); this file has what every pair of
;;;; ISAs uses to find, for a guest instruction, a host operation with the
;;;; same meaning, and how its operands map. A pair's front-end
;;;; (src/isel/<guest><host>.lisp) applies it to its two ISAs.
;;;;
;;;; 1. CANON: the semantics with the area's own macros expanded (the core
;;;;    vocabulary and CL forms stay as written: they are the common
;;;;    language), (gpr r) as the operand (:reg r), declarations dropped.
;;;; 2. LIFT-IMMEDIATES: inside a VMAP, a subform that uses an instruction
;;;;    field but no lane variable (an immediate, such as (sext 10 i10)) is
;;;;    made an extra lane operand, splatted: a guest immediate becomes a
;;;;    host constant vector operand.
;;;; 3. UNIFY: the host operation's lane body is a pattern whose variables
;;;;    are its operands; they must bind to the guest lane variables. Operand
;;;;    order falls out of the binding (rb - ra is (sub b a)).
;;;;
;;;; Whole-register logic, (logand (gpr ra) (gpr rb)), is the same lane-wise
;;;; at any lane width: BITWISE-AS-LANES writes it as a 32-bit vmap.
;;;;
;;;; A host result that is undefined for some input never matches: a defined
;;;; guest result cannot be translated into an undefined one.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun declare-form-p (x) (and (consp x) (eq (car x) 'declare)))

  (defvar *vocabulary-macros* nil
    "names of area macros that count as core vocabulary (core candidates a
     pair's front-end adds): CANON keeps them as written")

  (defun area-macro-p (sym)
    "a macro of a description area: neither CL nor the core vocabulary"
    (and (symbolp sym) (macro-function sym)
         (not (member (symbol-name sym) *vocabulary-macros* :test #'string=))
         (let ((p (symbol-package sym)))
           (and p (not (member (package-name p) '("COMMON-LISP" "CORE") :test #'string=))))))

  ;; ---- the normalized forms (docs/norm.md, "How isel ... read the forms") ----
  ;; With the ISA in scope (*ISA-CONTEXT*: INSN-CANON binds it), the core's
  ;; register forms become places of their own: a GPR (:reg n), another
  ;; file's register (:rf F n) or (:rf F), a flags field (:flag F f [i]) so
  ;; that liveness is per field; the forms that only read the state (the
  ;; model forms, memory in the ISA's order, pc-relative values) are
  ;; expanded, and so is BRANCH-TO: the writes of the control's places
  ;; (npc, or nnpc and taken) that a conditional branch merges like any
  ;; other place; RAISE, NULLIFY, SET-REG-LOAD and END-BLOCK stay as
  ;; written, effects to symexec.

  (defparameter *canon-expand*
    '("MODEL-CASE" "FEATURE-CASE" "MODEL-VALUE" "MODEL-HAS" "BUILD-CASE" "BUILD-HAS" "BUILD-VALUE"
      "MEM" "SET-MEM" "EA" "MEM-ORDER" "INSN-PC" "PC-REL" "LINK-ADDRESS" "SET-REG-EXT"
      "SET-REG-FIELD" "BRANCH-TO" "SET-REG-LOAD"
      ;; arithmetic helpers no host tile names yet: their definitions
      "MULH" "AS-INT")
    "core forms CANON expands (those that depend on it, for the ISA in scope)")

  (defun core-form-p (form name)
    (and (consp form) (symbolp (car form))
         (eq (symbol-package (car form)) (find-package :core))
         (string= (symbol-name (car form)) name)))

  (defun canon-file (file)
    "the register file FILE of the ISA in scope, or nil without one"
    (and *isa-context* (regs-file *isa-context* file nil)))

  (defun canon-reg (file n)
    (let ((f (canon-file file)))
      (cond ((and n (or (and f (eq (rf-role f) :gpr))
                        (and (null f) (string= (symbol-name file) "GPR"))))
             (list :reg (canon n)))
            (n (list :rf file (canon n)))
            (t (list :rf file)))))

  (defun canon-norm (form)
    "FORM, one of the core's normalized forms, as isel reads it; or :none"
    (let ((op (and (consp form) (symbolp (car form))
                   (eq (symbol-package (car form)) (find-package :core))
                   (symbol-name (car form)))))
      (cond
        ((null op) :none)
        ((string= op "REG") (canon-reg (second form) (third form)))
        ((string= op "REG0")
         (let ((n (canon (third form))))
           (list 'if (list '= n 0) 0 (canon-reg (second form) n))))
        ((string= op "SET-REG")
         (let* ((file (second form)) (one (null (cdddr form)))
                (n (if one nil (canon (third form))))
                (v (canon (if one (third form) (fourth form))))
                (f (canon-file file))
                (w (list 'setf (canon-reg file n) v)))
           (if (and f (rf-zero f) n)
               (list 'unless (list '= n (rf-zero f)) w)
               w)))
        ((string= op "REG-FIELD")
         (list* :flag (second form) (third form) (mapcar #'canon (cdddr form))))
        ((string= op "SET-REG-FIELDS")
         ;; every value is read before any field is written
         (let ((binds nil) (sets nil))
           (loop for (spec v) on (cddr form) by #'cddr
                 do (let ((g (gensym "F")))
                      (push (list g (canon v)) binds)
                      (push (if (consp spec)
                                (list* :flag (second form) (first spec) (mapcar #'canon (rest spec)))
                                (list :flag (second form) spec))
                            sets)
                      (push g sets)))
           (list 'let (reverse binds) (cons 'setf (reverse sets)))))
        ((string= op "MODEL-CHOICE") (canon (second form)))
        ((string= op "LANE-BE")
         (destructuring-bind (w v i &optional (total 128)) (cdr form)
           (let ((top (1- (floor total w))) (i (canon i)))
             (list 'lane-le w (canon v) (if (integerp i) (- top i) (list '- top i))))))
        ((string= op "SET-LANE-BE")
         (destructuring-bind (w v i x &optional (total 128)) (cdr form)
           (let ((top (1- (floor total w))) (i (canon i)))
             (list 'set-lane-le w (canon v) (if (integerp i) (- top i) (list '- top i)) (canon x)))))
        ;; an access in a byte order: the core memory's big-endian access,
        ;; swapped for :le (what MEM-READ expands to on that layout)
        ((and (string= op "MEM-READ") (fourth form))
         (let* ((n (second form)) (r (list 'mem-read n (canon (third form)))))
           (if (core::mem-swap-p n (fourth form) nil) (list 'bswap n r) r)))
        ((and (string= op "MEM-WRITE") (fifth form))
         (let ((n (second form)) (v (canon (fourth form))))
           (list 'mem-write n (canon (third form))
                 (if (core::mem-swap-p n (fifth form) nil) (list 'bswap n (list 'wrap n v)) v))))
        ((member op *canon-expand* :test #'string=) (canon (macroexpand-1 form)))
        (t :none))))

  (defun insn-canon (insn)
    "INSN's semantics as isel reads them: CANON with its ISA in scope"
    (let ((*isa-context* (insn-isa insn)))
      (mapcar #'canon (insn-body insn))))

  (defun sign-bit-primitive-p (sym)
    "core's float sign-bit primitives (fneg fabs fcopysign, docs/float.md):
     exact bit operations, which CANON spells as such"
    (and (symbolp sym) (eq (symbol-package sym) (find-package "CORE"))
         (member (symbol-name sym) '("FNEG" "FABS" "FCOPYSIGN") :test #'string=)))

  (defun sign-bit-form (form)
    "a sign-bit primitive as the bit operation it is: fabs a (wrap n a), fneg
     a (logxor a 2^n), -|a| (logior a 2^n); n the sign bit's position"
    (let* ((name (symbol-name (car form)))
           (n (float-sign-bit (second form)))
           (a (third form)))
      (cond ((string= name "FABS") `(wrap ,n ,a))
            ((and (string= name "FNEG") (consp a) (sign-bit-primitive-p (car a))
                  (string= (symbol-name (car a)) "FABS") (eq (second a) (second form)))
             `(logior ,(third a) ,(ash 1 n)))
            ((string= name "FNEG") `(logxor ,a ,(ash 1 n)))
            (t (macroexpand-1 form)))))

  (defun canon (form)
    (if (and (consp form) (member (car form) '(let let*)) (listp (second form)))
        ;; a binding is not a form: (let ((ea ...)) ...) binds a variable that
        ;; may share a name with a core form
        (list* (car form)
               (mapcar (lambda (b) (if (consp b) (list (first b) (canon (second b))) b)) (second form))
               (mapcar #'canon (cddr form)))
        (let ((norm (canon-norm form)))
          (if (eq norm :none) (canon-1 form) norm))))

  (defun canon-1 (form)
    (cond ((atom form) form)
          ((eq (car form) 'quote) form)
          ((and (symbolp (car form)) (string= (symbol-name (car form)) "GPR"))
           (list :reg (canon (second form))))
          ((area-macro-p (car form)) (canon (macroexpand-1 form)))
          ((sign-bit-primitive-p (car form)) (canon (sign-bit-form form)))
          ((eq (car form) 'lambda)
           (list* 'lambda (second form)
                  (mapcar #'canon (remove-if #'declare-form-p (cddr form)))))
          ((symbolp (car form)) (cons (car form) (mapcar #'canon (cdr form))))
          (t (mapcar #'canon form))))

  ;; ---- normalisation: one spelling for equal values ----------------------
  ;; Under (wrap w ...) through + - * and the logic operations only the low w
  ;; bits of each operand count, so an inner (wrap v x) with v > w or
  ;; (sext v x) with v >= w is just x; (sext n (wrap m x)) and (sext n (sext m x)) with m >= n
  ;; are (sext n x).
  (defun strip-mod (x w)
    (cond ((atom x) x)
          ;; a wider wrap, or a sext at least as wide, cannot change the low w
          ;; bits; a wrap of the same width is kept: it marks where a value
          ;; becomes a register value
          ((and (eq (car x) 'wrap) (integerp (second x)) (> (second x) w))
           (strip-mod (third x) w))
          ((and (eq (car x) 'sext) (integerp (second x)) (>= (second x) w))
           (strip-mod (third x) w))
          ((member (car x) '(+ - * logand logior logxor lognot))
           (cons (car x) (mapcar (lambda (y) (strip-mod y w)) (cdr x))))
          ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
           (list 'ash (strip-mod (second x) w) (third x)))
          (t x)))

  (defvar *uwidth-leaf* nil
    "a function (x) -> n when the leaf X is known to lie in [0, 2^n) (a
     64-bit guest register (:reg r), say), or nil")

  (defvar *sized-forms* (list 'bswap 'mem-read)
    "forms (f n ...) whose value is an N-bit unsigned value; a pair's
     front-end adds its host's memory reads")

  (defvar *uwidth-memo* nil
    "UWIDTH's answers for the forms of the instruction being searched (an EQ hash table, or nil: none
     kept), each with the *UWIDTH-LEAF*, *FIELD-WIDTHS* and *SIZED-FORMS* it was found under")

  (defun uwidth (x)
    "n when X is provably in [0, 2^n), else nil"
    (if (and *uwidth-memo* (consp x))
        (let ((m (gethash x *uwidth-memo*)))
          (if (and m (eq (first m) *uwidth-leaf*) (eq (second m) *field-widths*) (eq (third m) *sized-forms*))
              (fourth m)
              (let ((v (uwidth-1 x)))
                (setf (gethash x *uwidth-memo*) (list *uwidth-leaf* *field-widths* *sized-forms* v))
                v)))
        (uwidth-1 x)))

  (defun uwidth-1 (x)
    "UWIDTH, without the memo"
    (cond ((integerp x) (and (>= x 0) (integer-length x)))
          ((and *uwidth-leaf* (funcall *uwidth-leaf* x)))
          ((atom x) nil)
          ((and (member (car x) '(wrap)) (integerp (second x))) (second x))
          ((and (eq (car x) 'ldb) (consp (second x)) (integerp (second (second x)))) (second (second x)))
          ((member (car x) '(b2i bit-at carry-out borrow-out add-overflow sub-overflow even-parity)) 1)
          ((and (member (car x) *sized-forms*) (integerp (second x))) (second x))
          ((and (member (car x) '(rotl rotr)) (integerp (second x))) (second x))
          ((and (eq (car x) 'clz) (integerp (second x))) (integer-length (second x)))
          ((and (eq (car x) 'popcnt) (integerp (second x))) (integer-length (second x)))
          ((eq (car x) 'logand)
           (let ((ws (remove nil (mapcar #'uwidth (cdr x))))) (and ws (reduce #'min ws))))
          ((member (car x) '(logior logxor))
           (let ((ws (mapcar #'uwidth (cdr x)))) (and (every #'identity ws) (reduce #'max ws))))
          ((and (eq (car x) 'ash) (integerp (third x)))
           (let ((w (uwidth (second x)))) (and w (max 1 (+ w (third x))))))
          (t nil)))

  ;; ---- bit permutations: one spelling for a value made of another's bits ----
  ;; Host and guest write byte swaps and plain copies in different ways: a
  ;; host manual may write a byte-swapping load as four DPBs of BIT-FIELDs
  ;; into the destination. BIT-MAP
  ;; reads such a form as where each of its low N bits comes from: a leaf's
  ;; bit (leaf . i) or a constant 0 or 1; any form that is not a bit
  ;; operation is a leaf. BIT-CANON names the map: the leaf itself (wrapped)
  ;; or its byte swap.
  (defun bit-map (x n)
    "the low N bits of X, bit 0 first, as (leaf . i) or 0 or 1; nil when unknown"
    (flet ((zeros (k) (make-list (max 0 k) :initial-element 0)))
      (cond ((integerp x) (loop for i below n collect (ldb (byte 1 i) x)))
            ((or (atom x) (not (symbolp (car x)))) (loop for i below n collect (cons x i)))
            ((and (eq (car x) 'wrap) (integerp (second x)))
             (let ((m (bit-map (third x) (min n (second x)))))
               (and m (append m (zeros (- n (second x)))))))
            ((and (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x)))
             (let* ((pos (third x)) (width (fourth x)) (m (bit-map (second x) (+ pos (min n width)))))
               (and m (append (nthcdr pos m) (zeros (- n width))))))
            ((and (eq (car x) 'dpb) (consp (third x)) (eq (car (third x)) 'byte)
                  (integerp (second (third x))) (integerp (third (third x))))
             (let* ((size (second (third x))) (pos (third (third x)))
                    (v (bit-map (second x) size)) (old (bit-map (fourth x) n)))
               (and v old (loop for i below n
                                collect (if (and (>= i pos) (< i (+ pos size))) (nth (- i pos) v) (nth i old))))))
            ((and (eq (car x) 'ash) (integerp (third x)) (>= (third x) 0))
             (let ((m (bit-map (second x) (max 0 (- n (third x))))))
               (and m (append (zeros (min n (third x))) m))))
            ((eq (car x) 'logior)
             (let ((ms (mapcar (lambda (y) (bit-map y n)) (cdr x))))
               (and (every #'identity ms)
                    (loop for i below n
                          collect (let ((bits (remove 0 (mapcar (lambda (m) (nth i m)) ms))))
                                    (cond ((null bits) 0)
                                          ((null (cdr bits)) (car bits))
                                          ((member 1 bits) 1)
                                          (t (return nil))))))))
            (t (loop for i below n collect (cons x i))))))

  (defun bit-canon (x n)
    "X's low N bits as (wrap n leaf) or (bswap n leaf) when they are those
     of one leaf, in order or byte-swapped; else nil"
    (let ((m (bit-map x n)))
      (when (and m (consp (car m)) (every (lambda (b) (and (consp b) (equal (car b) (car (car m))))) m))
        (let ((leaf (car (car m))) (bits (mapcar #'cdr m)))
          (cond ((equal bits (loop for i below n collect i)) `(wrap ,n ,leaf))
                ((and (> n 8) (= (mod n 8) 0)
                      (equal bits (loop for i below n
                                        collect (+ (* 8 (- (floor n 8) 1 (floor i 8))) (mod i 8)))))
                 `(bswap ,n ,leaf))
                (t nil))))))

  (defun simp (x)
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (let ((x (if (symbolp (car x)) (cons (car x) (mapcar #'simp (cdr x))) (mapcar #'simp x))))
               (cond ;; a constant byte as the shift and wrap the hosts' forms spell (mulh's
                     ;; high half as IMUL's RDX)
                     ((and (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
                           (integerp (second (second x))) (integerp (third (second x))))
                      (let ((w (second (second x))) (p (third (second x))))
                        (simp (list 'wrap w (if (= p 0) (third x) (list 'ash (third x) (- p)))))))
                     ((and (eq (car x) 'wrap) (integerp (second x)) (mentions-p (third x) '(dpb))
                           (let ((c (bit-canon (third x) (second x))))
                             (and c (not (mentions-p (third c) '(dpb))))))
                      (simp (bit-canon (third x) (second x))))
                     ;; a wrap of a choice: the choice of the wraps
                     ((and (eq (car x) 'wrap) (integerp (second x)) (consp (third x))
                           (eq (car (third x)) 'if) (= (length (third x)) 4))
                      (let ((c (third x)))
                        (list 'if (second c) (simp (list 'wrap (second x) (third c)))
                              (simp (list 'wrap (second x) (fourth c))))))
                     ;; forms that read only the low n bits of an operand
                     ((and (member (car x) '(rotl rotr bswap)) (integerp (second x)) (consp (third x))
                           (member (car (third x)) '(wrap sext)) (integerp (second (third x)))
                           (>= (second (third x)) (second x)))
                      (list* (car x) (second x) (third (third x)) (cdddr x)))
                     ;; arithmetic on constants
                     ((and (member (car x) '(+ - * ash logand logior logxor))
                           (cdr x) (every #'integerp (cdr x))
                           (or (not (eq (car x) 'ash)) (<= (third x) 4096)))
                      (apply (car x) (cdr x)))
                     ;; a mask that keeps every bit a value can have
                     ((and (eq (car x) 'logand) (= (length x) 3) (integerp (third x)) (> (third x) 0)
                           (= (logand (third x) (1+ (third x))) 0)
                           (uwidth (second x)) (<= (uwidth (second x)) (integer-length (third x))))
                      (second x))
                     ;; a signed value of fewer bits is the same signed value
                     ((and (eq (car x) 'sext) (integerp (second x)) (consp (third x))
                           (eq (car (third x)) 'sext) (integerp (second (third x)))
                           (<= (second (third x)) (second x)))
                      (third x))
                     ;; signed values are equal when their bits are
                     ((and (member (car x) '(= /=)) (= (length x) 3)
                           (consp (second x)) (eq (car (second x)) 'sext) (integerp (second (second x)))
                           (integerp (third x))
                           (<= (- (ash 1 (1- (second (second x))))) (third x) (1- (ash 1 (1- (second (second x)))))))
                      (simp (list (car x) (list 'wrap (second (second x)) (third (second x)))
                                  (ldb (byte (second (second x)) 0) (third x)))))
                     ((and (member (car x) '(= /=)) (= (length x) 3)
                           (consp (second x)) (consp (third x))
                           (eq (car (second x)) 'sext) (eq (car (third x)) 'sext)
                           (integerp (second (second x))) (integerp (second (third x))))
                      (let ((w (max (second (second x)) (second (third x)))))
                        (simp (list (car x)
                                    (list 'wrap w (if (= (second (second x)) w) (third (second x)) (second x)))
                                    (list 'wrap w (if (= (second (third x)) w) (third (third x)) (third x)))))))
                     ;; neither less nor greater: equal
                     ((and (eq (car x) 'not) (consp (second x)) (eq (car (second x)) 'if)
                           (let ((c (second x)))
                             (and (= (length c) 4) (equal (second c) (third c)) (consp (second c))
                                  (consp (fourth c)) (eq (car (second c)) '<) (eq (car (fourth c)) '>)
                                  (equal (cdr (second c)) (cdr (fourth c))))))
                      (cons '= (cdr (second (second x)))))
                     ;; 0 added
                     ((and (eq (car x) '+) (member 0 (cdr x)))
                      (let ((terms (remove 0 (cdr x))))
                        (cond ((null terms) 0) ((null (cdr terms)) (car terms)) (t (cons '+ terms)))))
                     ((and (eq (car x) 'wrap) (integerp (second x)))
                      (let ((y (strip-mod (third x) (second x))))
                        (cond ((and (uwidth y) (<= (uwidth y) (second x))) y) ; cannot change y
                              ((and (consp y) (eq (car y) 'wrap) (integerp (second y)))
                               (list 'wrap (min (second x) (second y)) (third y)))
                              (t (list 'wrap (second x) y)))))
                     ;; a byte swap undone
                     ((and (eq (car x) 'bswap) (integerp (second x)) (consp (third x))
                           (eq (car (third x)) 'bswap) (eql (second (third x)) (second x)))
                      (simp (list 'wrap (second x) (third (third x)))))
                     ((and (eq (car x) 'sext) (integerp (second x)) (consp (third x))
                           (member (car (third x)) '(wrap sext)) (integerp (second (third x)))
                           (>= (second (third x)) (second x)))
                      (simp (list 'sext (second x) (third (third x)))))
                     (t x))))))

  (defun mentions-p (form syms)
    (cond ((symbolp form) (member form syms))
          ((consp form) (and (not (eq (car form) 'quote))
                             (some (lambda (x) (mentions-p x syms)) form)))
          (t nil)))

  (defun lift-immediates (vmap fields &optional (widths nil))
    "VMAP is (vmap w (lambda params body) args...): immediates in the body (subforms
     that use a field but no lane variable) become extra splatted operands. A
     lane holds an immediate modulo 2^w, so an immediate is lifted only where
     that is exact: in a modular context (under (wrap w ...) through + - *
     and the logic operations), when it is already (wrap w ...), or when it is
     an unsigned field of at most w bits. A signed immediate (sext n ...)
     (n <= w) elsewhere is read as (sext w K) with K = (wrap w imm). WIDTHS
     gives the fields' widths (an alist)."
    (destructuring-bind (w (lam params &rest body) &rest args) (cdr vmap)
      (declare (ignore lam))
      (let ((lifted nil) (n 0))
        (labels ((fresh (value)
                   (let ((k (intern (format nil "K~D" n) :isel)))
                     (incf n)
                     (push (cons k value) lifted)
                     k))
                 (immediate-p (x)
                   (and (not (mentions-p x params)) (mentions-p x fields)))
                 (narrow-sext-p (x)
                   (and (consp x) (eq (car x) 'sext) (integerp (second x)) (<= (second x) w)))
                 (lift (x modular)
                   (cond
                     ((and (immediate-p x) (consp x) (eq (car x) 'sext) (eql (second x) w)
                           (narrow-sext-p (third x)))
                      `(sext ,w ,(fresh `(wrap ,w ,(third x)))))
                     ((and (immediate-p x)
                           (or modular
                               (and (consp x) (eq (car x) 'wrap) (eql (second x) w))
                               (and (symbolp x) (<= (or (cdr (assoc x widths)) 999) w))))
                      (fresh x))
                     ((and (immediate-p x) (narrow-sext-p x))
                      `(sext ,w ,(fresh `(wrap ,w ,x))))
                     ((atom x) x)
                     ((eq (car x) 'quote) x)
                     ((and (eq (car x) 'wrap) (eql (second x) w))
                      (list 'wrap w (lift (third x) t)))
                     ((member (car x) '(+ - * logand logior logxor lognot))
                      (cons (car x) (mapcar (lambda (y) (lift y modular)) (cdr x))))
                     (t (cons (car x) (mapcar (lambda (y) (lift y nil)) (cdr x)))))))
          (let ((new-body (mapcar (lambda (x) (lift x nil)) body)))
            (setq lifted (nreverse lifted))
            `(vmap ,w (lambda (,@params ,@(mapcar #'car lifted)) ,@new-body)
                   ,@args ,@(mapcar (lambda (l) `(vsplat ,w ,(cdr l))) lifted)))))))

  (defun bitwise-as-lanes (form)
    "a whole-register bitwise expression over registers and 32-bit splats as
     a 32-bit vmap, or nil"
    (let ((vars nil) (args nil) (n 0))
      (labels ((leaf (x)
                 (let ((v (intern (format nil "L~D" n) :isel)))
                   (incf n)
                   (push v vars)
                   (push x args)
                   v))
               (lanes (x)
                 (cond ((and (consp x) (eq (car x) :reg)) (leaf x))
                       ((and (consp x) (eq (car x) 'vsplat) (eql (second x) 32)) (leaf x))
                       ((and (consp x) (member (car x) '(logand logior logxor)))
                        (let ((parts (mapcar #'lanes (cdr x))))
                          (and (every #'identity parts) (cons (car x) parts))))
                       ((and (consp x) (eq (car x) 'wrap) (eql (second x) 128)
                             (consp (third x)) (eq (car (third x)) 'lognot))
                        (let ((y (lanes (second (third x)))))
                          (and y `(wrap 32 (lognot ,y)))))
                       (t nil))))
        (let ((body (and (consp form) (member (car form) '(logand logior logxor wrap)) (lanes form))))
          (and body `(vmap 32 (lambda ,(reverse vars) ,body) ,@(reverse args)))))))

  (defvar *unify-hook* nil
    "a function (pattern subject vars bindings) -> bindings, :fail, or :none
     to unify as usual; a pair binds one to read an immediate operand's view
     ((sext 32 imm), (wrap 5 imm)) as any constant that fits it")

  (defun unify (pattern subject vars bindings)
    "bindings (alist) under which PATTERN, with variables VARS, equals SUBJECT,
     or :FAIL"
    (cond ((eq bindings :fail) :fail)
          ((member pattern vars)
           (let ((b (assoc pattern bindings)))
             (cond ((null b) (acons pattern subject bindings))
                   ((equal (cdr b) subject) bindings)
                   (t :fail))))
          (t
           (let ((r (cond ((and (consp pattern) (consp subject))
                           (if (/= (length pattern) (length subject))
                               :fail
                               (let ((b bindings))
                                 (loop for p in pattern for s in subject
                                       do (setq b (unify p s vars b)))
                                 b)))
                          ((equal pattern subject) bindings)
                          (t :fail))))
             ;; as written failed: the pair's own reading of an operand's view
             (if (and (eq r :fail) *unify-hook* (consp pattern))
                 (let ((h (funcall *unify-hook* pattern subject vars bindings)))
                   (if (eq h :none) :fail h))
                 r)))))

  (defun vmap-parts (form)
    "-> width, lane params, lane body (one form), operands; or nil"
    (when (and (consp form) (eq (car form) 'vmap))
      (destructuring-bind (w (lam params &rest body) &rest args) (cdr form)
        (when (and (eq lam 'lambda) (integerp w) (= (length body) 1))
          (list w params (car body) args)))))

  (defun lane-lambda (form)
    "-> params and the single body form of the lane lambda of a VMAP or
     SPV-VMAP form (SPIR-V's vmap of any lane count and widths), or nil"
    (when (consp form)
      (let ((lam (cond ((eq (car form) 'vmap) (third form))
                       ((string= (symbol-name (car form)) "SPV-VMAP") (fifth form)))))
        (when (and (consp lam) (eq (car lam) 'lambda) (= (length (cddr lam)) 1))
          (values (second lam) (third lam))))))

  (defun match-vmap (pattern subject)
    "operands of the host operation PATTERN, (lambda ops (vmap w (lambda ops
     body) ops...)), that compute the guest vmap SUBJECT, or :FAIL"
    (let ((p (vmap-parts (car (last (cddr pattern)))))
          (s (vmap-parts subject)))
      (if (not (and p s (= (first p) (first s))))
          :fail
          (destructuring-bind (pw pparams pbody pargs) p
            (declare (ignore pw pargs))
            (destructuring-bind (sw sparams sbody sargs) s
              (declare (ignore sw))
              (let ((b (unify pbody sbody pparams nil)))
                (if (or (eq b :fail)
                        (some (lambda (pp) (not (member (cdr (assoc pp b)) sparams))) pparams))
                    :fail
                    (mapcar (lambda (pp) (nth (position (cdr (assoc pp b)) sparams) sargs))
                            pparams)))))))))
