;;;; intc.lisp - tests of the INTC's interrupt as the EE takes it: a program polling I_STAT sees the line.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A small EE program, run by the machine's loop with the HLE kernel: it
;;;; installs a handler for VBLANK start (INTC line 2) and enables it, then
;;;; three times clears the line's I_STAT bit and polls I_STAT until the
;;;; next VBLANK start sets it, as libgraph's sceGsSyncV does without a
;;;; callback. The core takes the interrupt after the read of I_STAT that
;;;; sees the line (src/sys/ps2/io.lisp), so the loop reads the bit the
;;;; kernel's handler then clears, and the handler runs for each VBLANK
;;;; before the loop clears the bit itself.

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
(defconstant +handler+ #x102000)
;; data at #x200000: +#x204 the VBLANKs the loop saw, +#x300 the handler's count
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *main*
    (isa.mips:mips-assemble
     :r5900
     '(;; AddIntcHandler(2 VBLANK start, handler, 0, 0), EnableIntc(2)
       (addiu 4 0 2) (lui 5 #x10) (ori 5 5 #x2000) (addiu 6 0 0) (addiu 7 0 0)
       (addiu 3 0 #x10) (syscall 0)
       (addiu 4 0 2) (addiu 3 0 #x14) (syscall 0)
       (lui 16 #x20) (lui 9 #x1000) (ori 9 9 #xF000) (addiu 17 0 0)
       again (addiu 8 0 4) (sw 8 0 9)                    ; I_STAT: VBLANK start cleared
       poll (lw 8 0 9) (andi 8 8 4) (sll 0 0 0) (beq 8 0 poll) (sll 0 0 0)
       (addiu 17 17 1) (sltiu 8 17 3) (bne 8 0 again) (sll 0 0 0)
       (sw 17 #x204 16)
       ;; a while longer, for the third VBLANK's handler, then Exit
       (addiu 10 0 1000) wait (addiu 10 10 -1) (bne 10 0 wait) (sll 0 0 0)
       (addiu 3 0 4) (syscall 0))
     #x100000))
  (defparameter *handler*
    (isa.mips:mips-assemble
     :r5900
     '((lui 8 #x20) (lw 9 #x300 8) (addiu 9 9 1) (sw 9 #x300 8)
       (jr 31) (addiu 2 0 0))
     #x102000)))

(define-entry main "main" ()
  (put *main* +org+)
  (put *handler* +handler+)
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (setq *kern-log* 0 *fmt-verbose* 0)
  (kern-boot +org+ 0)
  (ps2-run 12000000 0 #xFFFFFFFFFFFFFFFF)
  (check "stopped at the exit" *run-stop* 1)
  (check "the loop saw three VBLANK starts" (ram-read32 #x200204) 3)
  (check "the handler ran for each" (ram-read32 #x200300) 3)
  (check "three VBLANKs" *vblanks* 3)
  (check "nothing todo or unknown" (+ *kern-todo* *kern-unknown*) 0)
  nil)

#-ctil (main)
