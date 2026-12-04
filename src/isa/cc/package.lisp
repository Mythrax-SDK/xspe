;;;; package.lisp - the ISA.CC package: the C bitcode, what tools/cc lowers C to; exports its state contract.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.cc
  (:use :cl :core)
  (:export
    ;; the state (state.lisp)
    #:cc #:make-cc #:cc-p #:copy-cc #:cc-r #:cc-pc #:cc-npc #:cc-exc
    #:+exc-none+ #:+exc-illegal+ #:+exc-divide+ #:+exc-halt+
    #:+reg-sp+ #:+reg-lr+ #:+reg-fp+
    ;; the guest role (exec.lisp, asm.lisp)
    #:cc-execute #:cc-decode #:cc-step #:cc-run #:cc-fetch
    #:cc-assemble #:cc-load-program))
