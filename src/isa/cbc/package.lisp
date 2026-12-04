;;;; package.lisp - the ISA.CBC package: the C bitcode, what tools/xcc lowers C to; exports its state contract.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.cbc
  (:use :cl :core)
  (:export
    ;; the state (state.lisp)
    #:cbc #:make-cbc #:cbc-p #:copy-cbc #:cbc-r #:cbc-pc #:cbc-npc #:cbc-exc
    #:+exc-none+ #:+exc-illegal+ #:+exc-divide+ #:+exc-halt+
    #:+reg-sp+ #:+reg-lr+ #:+reg-fp+
    ;; the guest role (exec.lisp, asm.lisp)
    #:cbc-execute #:cbc-decode #:cbc-step #:cbc-run #:cbc-fetch
    #:cbc-assemble #:cbc-load-program))
