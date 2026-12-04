;; The VR4300 recompiled onto IA-32 against the interpreter: random programs
;; of straight code run by vr4300-step and by the run loop's CPU-STEPS of
;; src/rec/mipsi386.lisp (blocks of i486 code made from the isel's plans,
;; a register as two 32-bit halves) from the same state must end in the
;; same state. Lowered to C with -m32 -march=i486 (tests/rec/tests.cmake)
;; the blocks are real IA-32 code.
;;
;; The programs: the instructions with plans (REC-COVERED-NAMES) and others
;; the blocks call the interpreter for (shifts by a register, the
;; multiplier, 64-bit ones, LW and SW at r29, which holds a KSEG0 data
;; address and which no instruction writes), random register fields (r0
;; among them, and equal fields), random immediates. The registers start as
;; random 64-bit values, half of them sign-extended 32-bit ones. Each
;; program runs whole, then again with budgets that end blocks early.
(in-package :rec)

(defconstant +org+ #x1000 "the code's physical address (KSEG0 80001000h)")
(defconstant +data+ #x40000 "the data's physical address (r29: KSEG0 80040000h)")
(defconstant +nrandom+ 40)
(defconstant +rlen+ 48)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *seed* 20261204)
  (defun lcg (n)
    "a deterministic pseudo-random integer below N (the same in every Lisp)"
    (setq *seed* (ldb (byte 64 0) (+ (* *seed* 6364136223846793005) 1442695040888963407)))
    (mod (ash *seed* -24) n))
  (defun lcg64 () (logior (ash (lcg (ash 1 32)) 32) (lcg (ash 1 32))))

  (defparameter *other-names* '("SLLV" "SRLV" "SRAV" "MULT" "MULTU" "MFHI" "MFLO" "MTHI" "MTLO" "DADDU" "DSUBU"
                                "DSLL" "DSRL" "DSRA" "DSRL32" "SLTI" "SRA" "DADDIU" "LW" "SW" "LBU" "SB"))

  (defun vr-names ()
    (append (mapcar #'symbol-name (rec-covered-names)) *other-names*))

  (defun random-insn ()
    (let* ((names (vr-names))
           (insn (find-insn 'isa.mips::vr4300 (intern (nth (lcg (length names)) names) :isa.mips)))
           (mem (member (symbol-name (insn-name insn)) '("LW" "SW" "LBU" "SB") :test #'string=)))
      (apply #'isa-encode 'isa.mips::vr4300 (insn-name insn)
             (loop for (f nil w) in (insn-fields insn)
                   for n = (symbol-name f)
                   append (list (intern n :keyword)
                                (cond ((and mem (string= n "RS")) 29)
                                      ((and mem (string= n "IMM")) (* 4 (lcg 64)))
                                      ((member n '("RS" "RT" "RD") :test #'string=)
                                       (if (= (lcg 6) 0) 0 (1+ (lcg 28))))
                                      (t (lcg (ash 1 w)))))))))

  (defun all-programs ()
    (loop repeat +nrandom+ collect (loop repeat +rlen+ collect (random-insn)))))

(defmacro define-programs ()
  (let* ((progs (all-programs)) (words (apply #'append progs)))
    `(progn
       (defconstant +nprogs+ ,(length progs))
       (declaim (type (simple-array u32 (,(length words))) *words*)
                (type (simple-array u64 (,(* 32 (length progs)))) *init*))
       (defparameter *words* (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                         :initial-contents ',words))
       (defparameter *init*
         (make-array ,(* 32 (length progs)) :element-type '(unsigned-byte 64)
                     :initial-contents ',(loop repeat (* 32 (length progs))
                                               collect (let ((v (lcg64)))
                                                         (if (= (lcg 2) 0)
                                                             (ldb (byte 64 0) (- (logand v #xFFFFFFFF)
                                                                                 (if (logbitp 31 v) (ash 1 32) 0)))
                                                             v))))))))

(define-programs)

(declaim (type isa.mips::mips *a* *b*))
(defvar *a* (isa.mips::make-mips))
(defvar *b* (isa.mips::make-mips))

(defun load-program (k)
  (declare (type u32 k))
  (dotimes (i +rlen+)
    (isa.mips::mips-bus-write32 (+ +org+ (* 4 i)) (aref *words* (+ (* k +rlen+) i)))))

(defun init (cpu k)
  "the state program K starts from, and its data"
  (declare (type isa.mips::mips cpu) (type u32 k))
  (isa.mips::mips-reset cpu #x80001000)
  (setf (aref (isa.mips::mips-cop0 cpu) 12) 0)            ; Status: kernel mode, no interrupts
  (dotimes (i 32) (setf (aref (isa.mips::mips-gpr cpu) i) (aref *init* (+ (* 32 k) i))))
  (setf (aref (isa.mips::mips-gpr cpu) 0) 0
        (aref (isa.mips::mips-gpr cpu) 29) #xFFFFFFFF80040000
        (isa.mips::mips-hi cpu) 0 (isa.mips::mips-lo cpu) 0)
  (dotimes (i 64) (isa.mips::mips-bus-write32 (+ +data+ (* 4 i)) (wrap 32 (* (+ i 1) #x9E3779B9)))))

(defun mix (h x)
  (declare (type u64 h x))
  (wrap 64 (+ (* h 31) (logxor x (ash h -17)))))

(defun state-hash (cpu)
  (declare (type isa.mips::mips cpu))
  (let ((h 0))
    (declare (type u64 h))
    (dotimes (i 32) (setq h (mix h (aref (isa.mips::mips-gpr cpu) i))))
    (setq h (mix h (isa.mips::mips-hi cpu)))
    (setq h (mix h (isa.mips::mips-lo cpu)))
    (setq h (mix h (isa.mips::mips-pc cpu)))
    (setq h (mix h (isa.mips::mips-npc cpu)))
    (setq h (mix h (isa.mips::mips-nnpc cpu)))
    (setq h (mix h (isa.mips::mips-exc cpu)))
    (dotimes (i 64) (setq h (mix h (isa.mips::mips-bus-read32 (+ +data+ (* 4 i))))))
    h))

(defun same-p (a b)
  (declare (type isa.mips::mips a b))
  (let ((ok t))
    (dotimes (i 32)
      (unless (= (aref (isa.mips::mips-gpr a) i) (aref (isa.mips::mips-gpr b) i))
        (setq ok nil)
        (host-write-string " r") (host-write-dec i) (host-write-string " ")
        (host-write-hex (aref (isa.mips::mips-gpr a) i) 16) (host-write-string "/")
        (host-write-hex (aref (isa.mips::mips-gpr b) i) 16)))
    (and ok (= (isa.mips::mips-hi a) (isa.mips::mips-hi b)) (= (isa.mips::mips-lo a) (isa.mips::mips-lo b))
         (= (isa.mips::mips-pc a) (isa.mips::mips-pc b)) (= (isa.mips::mips-npc a) (isa.mips::mips-npc b))
         (= (isa.mips::mips-nnpc a) (isa.mips::mips-nnpc b)) (= (isa.mips::mips-exc a) (isa.mips::mips-exc b)))))

(defun run-one (k budget)
  "program K interpreted, then recompiled with blocks of at most BUDGET instructions"
  (declare (type u32 k budget))
  (let ((n 0) (ha 0) (hb 0))
    (declare (type u32 n) (type u64 ha hb))
    (load-program k)
    (init *a* k)
    (dotimes (i +rlen+) (isa.mips::vr4300-step *a*))
    (setq ha (state-hash *a*))
    (init *b* k)
    (loop
      (when (>= n +rlen+) (return))
      (setq sys.n64::*budget* (min budget (- +rlen+ n)))
      (setq n (+ n (sys.n64::cpu-steps *b* 1))))
    (setq hb (state-hash *b*))
    (host-write-string "prog ") (host-write-dec k) (host-write-string " budget ") (host-write-dec budget)
    (host-write-string ": state ") (host-write-hex ha 16)
    (if (and (= n +rlen+) (= ha hb) (same-p *a* *b*))
        (host-write-string " same")
        (progn (host-write-string " DIFFER: rec ") (host-write-dec n) (host-write-string " steps, state ")
               (host-write-hex hb 16)))
    (host-newline)))

(define-entry main "main" ()
  (dotimes (k +nprogs+)
    (rec-reset)
    (run-one k 1000)
    (run-one k (+ 3 (mod k 7))))
  (host-write-string "blocks ") (host-write-udec *rec-blocks*)
  (host-write-string ", run ") (host-write-udec *rec-entered*)
  (host-write-string "; instructions native ") (host-write-udec *rec-native*)
  (host-write-string ", interpreted ") (host-write-udec *rec-fallback*)
  (host-newline))

#-ctil (main)
