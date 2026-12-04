;; isel reading the normalized vocabulary (docs/norm.md, "How isel ... read
;; the forms"): the test ISA of tests/core/nisa.lisp, each instruction as
;; CANON gives it with its ISA in scope (INSN-CANON), and what it writes and
;; when it traps (SYMEXEC-TRAPS) with its register fields 1, 2, 3

(in-package :isel)

(defun tidy (x)
  "X with uninterned symbols named G1 G2 ... in order"
  (let ((seen nil))
    (labels ((walk (y)
               (cond ((and (symbolp y) y (null (symbol-package y)))
                      (or (cdr (assoc y seen))
                          (let ((g (make-symbol (format nil "G~D" (1+ (length seen))))))
                            (push (cons y g) seen) g)))
                     ((consp y) (cons (walk (car y)) (walk (cdr y))))
                     (t y))))
      (walk x))))

(dolist (name '(li add addz rvi mvi mac sxx adds incz scr rcr addo teq chka bnz bnzl jal sync
                undv mch ldw stw ldbe which))
  (let* ((insn (find-insn 'core::nrm (intern (symbol-name name) :core)))
         (body (insn-canon insn))
         (*assume* (loop for f in (insn-fields insn)
                         for v = (cdr (assoc (symbol-name (first f)) '(("RD" . 1) ("RA" . 2) ("RB" . 3))
                                             :test #'string=))
                         when v collect (cons (first f) v))))
    (format t "~(~A~): ~S~%" name (tidy body))
    (multiple-value-bind (writes traps) (symexec-traps body)
      (format t "  writes ~S~%" (tidy (reverse writes)))
      (when traps (format t "  traps ~S~%" (tidy traps))))))

;; The guest front (guest.lisp): the fields used as GPR numbers (rvi's ra
;; numbers a vi register, sxw's rd a wide one: not GPR fields) and the values
;; assumed for them, by the field's name among the ISA's (ra 1, rb 2, rd 3)
(dolist (name '(li add rvi sxw stw teq))
  (let ((insn (find-insn 'core::nrm (intern (symbol-name name) :core))))
    (format t "guest ~(~A~): registers ~(~S~), assumed ~(~S~)~%"
            name (guest-register-fields insn) (guest-assumptions insn))))

;; A field is its register's declared bits, and the field writes of one
;; register fold into one write of it (adds writes c z n v of flags)
(format t "guest flags.c at ~S, flags.crf[rb] at ~S~%"
        (multiple-value-list (field-position 'core::nrm '(:flag core::flags core::c)))
        (multiple-value-list (field-position 'core::nrm '(:flag core::flags core::crf core::rb))))
(let* ((insn (find-insn 'core::nrm 'core::adds)) (*assume* (guest-assumptions insn)))
  (format t "guest adds merged: ~S~%" (reverse (merge-field-writes 'core::nrm (symexec (insn-canon insn))))))

;; The test ISA as a host (host.lisp): its instructions that write one GPR
;; or memory and nothing else are tiles, register fields :i64 operands,
;; other fields immediates, bodies in the normal form of its 32-bit GPRs
(let ((*print-pretty* nil))
  (dolist (tl (insn-tiles 'core::nrm))
    (when (member (getf tl :op) '(core::add core::addi core::ldw core::stw core::teq))
      (format t "host ~(~A~): ~S ~S ~S traps ~S~%" (getf tl :op) (getf tl :params) (getf tl :okinds)
              (getf tl :body) (getf tl :traps)))))

;; A test on fields (static) whose one branch raises is left out, and the
;; test becomes a guard; under earlier static tests the guard says that the
;; way there was not taken: (= k 2) alone would leave out k = 1
(let ((*static-test-p* (lambda (x) (and (consp x) (eq (second x) 'k)))))
  (dolist (body '(((if (= k 3) (core::raise :trap) (setf (:reg 1) 5)))
                  ((cond ((= k 1) (setf (:reg 1) 10)) ((= k 2) (setf (:reg 1) 20)) (t (core::raise :trap))))))
    (let ((*static-guards* nil))
      (let ((w (symexec body)))
        (format t "static: writes ~S guards ~S~%" (reverse w) (reverse *static-guards*))))))

;; A local variable named as a flag field (core::c here, a 6502 body's V) is
;; not read in the place (:flag F f): the flag written and the flag read stay c
(let ((*print-pretty* nil))
  (format t "flag name vs variable: ~S~%"
          (reverse (symexec '((let ((core::c 7))
                                (setf (:flag core::flags core::c) (logand core::c (:flag core::flags core::c)))))))))

;; The prover reads the normalized places (prove.lisp) from the test ISA's
;; declarations: a field is its register's bits, a file's registers are one
;; register when their numbers are equal, vi0 reads 0
(let ((*prove-isa* 'core::nrm) (*print-pretty* nil))
  (flet ((show (what r) (format t "~A: ~(~A~)~%" what (car r))))
    (show "flags.c is bit 0 of flags"
          (prove-same '(:flag core::flags core::c) '(ldb (byte 1 0) (:rf core::flags))))
    (show "flags.crf[i] is bits 28 - 4i of flags"
          (prove-same '(:flag core::flags core::crf (wrap 1 (:reg core::rb)))
                      '(ldb (byte 4 (- 28 (* 4 (wrap 1 (:reg core::rb))))) (:rf core::flags))))
    (show "flags.c is bit 1 of flags (false)"
          (prove-same '(:flag core::flags core::c) '(ldb (byte 1 1) (:rf core::flags))))
    (show "vi0 reads 0" (prove-same '(:rf core::vi 0) 0))
    (show "vi1 reads 0 (false)" (prove-same '(:rf core::vi 1) 0))
    (show "wide[a] = wide[b] when a = b"
          (prove-same '(:rf core::wide a) '(:rf core::wide b) :fields '((a . 2) (b . 2)) :assume '(= a b)))
    (show "wide[a] = vi[a] (false)"
          (prove-same '(:rf core::wide a) '(:rf core::vi a) :fields '((a . 2))))
    (show "a 16-bit vi register is below 2^16"
          (prove-same '(b2i (< (:rf core::vi a) 65536)) 1 :fields '((a . 2))))
    ;; CASE's test is EQL (AArch32's T32ExpandImm); unsupported before the fix
    (show "eql of integers is ="
          (prove-same '(if (eql (:rf core::vi a) '3) 1 0) '(b2i (= (:rf core::vi a) 3)) :fields '((a . 2))))
    (show "eql of integers is = (false)"
          (prove-same '(if (eql (:rf core::vi a) '3) 1 0) '(b2i (= (:rf core::vi a) 2)) :fields '((a . 2)))))
  (format t "no ISA in scope: ~(~A~)~%"
          (car (let ((*prove-isa* nil)) (prove-same '(:rf core::acc) '(:rf core::acc))))))

;; The sampling verifier (verify.lisp) reads the guest's state through the
;; declarations: a read of the pc (DEFCONTROL's :pc place) in an address is
;; the sample's pc, the variable PC, as for AArch32's literal loads; before
;; the fix it stayed (nrm-pc cpu), and the sample stopped on "unbound
;; variable: CPU"
(let ((*print-pretty* nil))
  (format t "verify pc read: ~S~%"
          (state-reads '(wrap 16 (+ (core::nrm-pc core::cpu) (:reg core::ra))) 'core::nrm)))

;; The cover's static split (tile.lisp, STATIC-SPLIT): under (= b 1) false,
;; a bit b is 0, but a wider b (k of 3 bits, a shift type of 0 to 4) is any
;; value but 1, so the test (= k 2) stays; before the fix k became 0 there,
;; and the split lost the choices of k 2 and more (AArch32's ASR and ROR of
;; mov-r-a1)
(let ((*print-pretty* nil) (*static-p* #'static-p) (*field-widths* '((k . 3) (b . 1))))
  (format t "split wide: ~S~%"
          (static-split '(if (= k 1) (:reg core::ra) (if (= k 2) (:reg core::rb) (+ k (:reg core::rd))))))
  (format t "split bit: ~S~%"
          (static-split '(if (= b 1) (:reg core::ra) (+ b (:reg core::rd)))))
  ;; a BIT-AT is a bit too (CONST-RANGE 0 to 1), as bc's BO bits
  (format t "split bit-at: ~S~%"
          (static-split '(if (= (bit-at k 1) 1) (:reg core::ra) (+ (bit-at k 1) (:reg core::rd))))))
