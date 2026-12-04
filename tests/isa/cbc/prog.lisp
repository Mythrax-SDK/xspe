;; The C bitcode as a guest: a program assembled at compile time, run by the
;; interpreter (cbc-run). The same file is evaluated (cbc_prog: ctil --eval,
;; with run.lisp calling main) and lowered to C (lower_cbc): both must print
;; the same. It is what tools/xcc would make of
;;
;;   static uint32_t sum(const uint8_t *p, unsigned long n)
;;   { uint32_t s = 0; unsigned long i; for (i = 0; i < n; i++) s += p[i]; return s; }
;;   ... r20 = sum(table, 4); r21 = (int8_t)table[3] / 3;
;;
;; with arguments in r0 and r1 and the result in r0.
(in-package :isa.cbc)

(defconstant +org+ #x10000)
(defconstant +table+ #x20000)

(defparameter *prog*
  (coerce (cbc-assemble
           '((li 255 #x30000)                           ; the stack
             (li 0 #x20000) (li 1 4) (call sum)
             (zext32 20 0)
             (li 2 #x20000) (ld8 3 3 2) (sext8 3 3) (li 4 3) (divs32 21 3 4)
             (halt)
             sum                                        ; r0 = p, r1 = n
             (addi 255 255 -16) (st64 254 8 255)        ; a frame: the return address kept
             (li 2 0) (li 3 0)                          ; s, i
             (br test)
             body
             (add64 4 0 3) (ld8 4 0 4) (add32 2 2 4)    ; s += p[i]
             (li 5 1) (add64 3 3 5)                     ; i++
             test
             (ltu64 4 3 1) (bnz 4 body)
             (zext32 0 2)
             (ld64 254 8 255) (addi 255 255 16) (jr 254))
           +org+)
          'vector))
(declaim (type (simple-array (unsigned-byte 64) (27)) *prog*))

(defvar *cpu* (make-cbc))
(declaim (type cbc *cpu*))

(defun show (r)
  (declare (type (unsigned-byte 8) r))
  (host-write-string "r")
  (host-write-dec r)
  (host-write-string " ")
  (host-write-hex (aref (cbc-r *cpu*) r) 16)
  (host-newline))

(define-entry main "main" ()
  (let ((cpu *cpu*))
    (dotimes (i (length *prog*))
      (cbc-store 64 (+ +org+ (* 8 i)) (aref *prog* i)))
    ;; the table: 10, 20, 30 and 250, which is -6 as a signed char
    (cbc-store 32 +table+ #xFA1E140A)
    (setf (cbc-pc cpu) +org+)
    (let ((n (cbc-run cpu 1000)))
      (host-write-string "ran ")
      (host-write-dec n)
      (host-write-string " exc ")
      (host-write-dec (cbc-exc cpu))
      (host-write-string " pc ")
      (host-write-hex (cbc-pc cpu) 8)
      (host-newline))
    (show 20)                           ; 310
    (show 21)                           ; -6 / 3 = -2 at 32 bits
    (show 255)))                        ; the stack back where it was

#-ctil (main)
