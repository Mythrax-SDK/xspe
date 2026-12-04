;;;; deci2.lisp - tests of Deci2Call as a console answers it: no DECI2 host, sends refused.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A small EE program calls Deci2Call (syscall #x7C) as libkernel's
;;;; sceDeci2* wrappers do, its arguments in an array in RAM (ps2sdk
;;;; deci2.c): two opens give two sockets; a send (reqsend, exsend,
;;;; exreqsend) is refused with DECI2_ERR_NOROUTE (-10), there being no
;;;; host; poll, close and the locks answer 0; kputs's string goes to the
;;;; log (--log 1); an unknown function answers -1 and is counted.

(in-package :sys.ps2)

(declaim (type (unsigned-byte 32) *fails*))
(defparameter *fails* 0)

(defmacro check (label got want)
  `(let ((g ,got) (w ,want))
     (if (= g w)
         (progn (host-write-string ,(format nil "ok ~A" label)) (host-newline))
         (progn (setq *fails* (+ *fails* 1))
                (host-write-string ,(format nil "FAIL ~A: got " label)) (host-write-hex g 8)
                (host-write-string " want ") (host-write-hex w 8) (host-newline)))))

(defmacro put (words org)
  `(progn ,@(loop for w in (symbol-value words) for a from (symbol-value org) by 4
                  collect `(ram-write32 ,a ,w))))

(defconstant +org+ #x100000)
;; data at #x200000: +0.. the results; +#x100 the arguments; +#x200 kputs's string
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *main*
    (isa.mips:mips-assemble
     :r5900
     '((lui 16 #x20) (addiu 17 16 #x100)
       (addiu 4 0 1) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 0 16)       ; open
       (addiu 4 0 1) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 4 16)       ; open
       (lw 8 0 16) (sw 8 0 17) (addiu 8 0 72) (sw 8 4 17)                          ; {socket, 'H'}
       (addiu 4 0 3) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 8 16)       ; reqsend
       (addiu 4 0 4) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 12 16)      ; poll
       (addiu 4 0 -6) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 16 16)     ; exsend
       (addiu 4 0 -7) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 20 16)     ; exreqsend
       (addiu 4 0 -8) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 24 16)     ; exlock
       (addiu 4 0 2) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 28 16)      ; close
       (addiu 8 16 #x200) (sw 8 0 17)
       (addiu 4 0 16) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 32 16)     ; kputs
       (addiu 4 0 99) (addiu 5 17 0) (addiu 3 0 #x7C) (syscall 0) (sw 2 36 16)     ; unknown
       (addiu 3 0 4) (syscall 0))
     #x100000)))

(define-entry main "main" ()
  (put *main* +org+)
  (ram-write32 #x200200 #x6C6C6568) (ram-write32 #x200204 #x6F)                    ; "hello"
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (setq *kern-log* 1 *fmt-verbose* 1)
  (kern-boot +org+ 0)
  (ps2-run 100000 0 #xFFFFFFFFFFFFFFFF)
  (check "stopped at the exit" *run-stop* 1)
  (check "open: a socket" (ram-read32 #x200000) 1)
  (check "open again: another" (ram-read32 #x200004) 2)
  (check "reqsend: no host, DECI2_ERR_NOROUTE" (ram-read32 #x200008) #xFFFFFFF6)
  (check "poll: 0" (ram-read32 #x20000C) 0)
  (check "exsend: no host" (ram-read32 #x200010) #xFFFFFFF6)
  (check "exreqsend: no host" (ram-read32 #x200014) #xFFFFFFF6)
  (check "exlock: 0" (ram-read32 #x200018) 0)
  (check "close: 0" (ram-read32 #x20001C) 0)
  (check "kputs: 0" (ram-read32 #x200020) 0)
  (check "an unknown function: -1" (ram-read32 #x200024) #xFFFFFFFF)
  (check "and counted" *kern-unknown* 1)
  nil)

#-ctil (main)
