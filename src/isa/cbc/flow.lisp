;;;; flow.lisp - the C bitcode's control flow: branches, calls, the end of a program.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A target is the branch's own address plus a signed 32-bit offset in
;;;; bytes, a multiple of 8. A call leaves the address of the instruction
;;;; after it in r254; a function returns with jr 254 once it has put back
;;;; what it saved. Where arguments and results go is tools/xcc's convention
;;;; (README.md), not the instructions'.

(in-package :isa.cbc)

(defcbc br #x30 :i (:asm "br" (rel imm)) (:doc "Branch")
  (branch-to (pc-rel (sext 32 imm))))
(defcbc bnz #x31 :ai (:asm "bnz" ra (rel imm)) (:doc "Branch if not zero")
  (when (/= (reg gpr ra) 0)
    (branch-to (pc-rel (sext 32 imm)))))
(defcbc bz #x32 :ai (:asm "bz" ra (rel imm)) (:doc "Branch if zero")
  (when (= (reg gpr ra) 0)
    (branch-to (pc-rel (sext 32 imm)))))
(defcbc call #x33 :i (:asm "call" (rel imm)) (:doc "Call: the return address to r254")
  (set-reg gpr +reg-lr+ (link-address))
  (branch-to (pc-rel (sext 32 imm))))
(defcbc callr #x34 :a (:asm "callr" ra) (:doc "Call through a register")
  (let ((target (reg gpr ra)))
    (set-reg gpr +reg-lr+ (link-address))
    (branch-to target)))
(defcbc jr #x35 :a (:asm "jr" ra) (:doc "Jump through a register: a return, a switch")
  (branch-to (reg gpr ra)))
(defcbc halt #x3F :none (:asm "halt") (:doc "The program is done")
  (raise :breakpoint))
