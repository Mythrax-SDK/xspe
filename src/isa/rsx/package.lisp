;;;; package.lisp - the ISA.RSX package: the RSX (the PS3's GPU), described as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.rsx
  (:use :cl :core)
  (:export
    ;; the method form and its table (defrsx.lisp)
    #:defmethod-rsx #:defmethods-rsx #:define-rsx-registers #:defrsx-derive #:define-rsx-enum
    #:rsx->gfx #:mreg
    #:*rsx-methods* #:rsx-find-method #:rsx-method-at #:rsx-method-name-at #:rsx-sem-body #:rsx-writes
    #:rmi-name #:rmi-class #:rmi-base #:rmi-count #:rmi-stride #:rmi-fn #:rmi-doc
    #:*rsx-memory-fields* #:rsx-host-fields
    ;; the machine (state.lisp)
    #:rsx #:make-rsx #:rsx-gfx #:rsx-program #:rsx-program-uploads #:rsx-regs #:rsx-io-base #:rsx-io-size #:rsx-local-base #:rsx-control
    #:rsx-label-base #:rsx-driver-info #:rsx-status #:rsx-commands #:rsx-flips #:rsx-flip-buffer
    #:rsx-transfers #:rsx-call-return #:rsx-address #:rsx-io
    #:rsx-program #:rsx-constants #:rsx-program-words #:rsx-constant-words #:rsx-program-uploads
    #:rsx-io-map #:rsx-io-mapped #:rsx-map-io #:rsx-unmap-io
    #:rsx-display-offset #:rsx-display-pitch #:rsx-display-width #:rsx-display-height #:rsx-display-count
    #:rsx-flip-status #:rsx-flip-handlers #:rsx-flip #:rsx-reset
    #:rsx-user-count #:rsx-take-user-cause
    #:rsx-vertex-component-bytes #:rsx-vertex-element-bytes
    ;; formats (format.lisp) and textures (texture.lisp)
    #:rsx-texture-format-code #:rsx-vertex-format-code #:rsx-color-format-code #:rsx-depth-format-code
    #:rsx-format-bytes #:rsx-derive-texture #:rsx-derive-vertex-texture #:rsx-format-block-side
    #:rsx-level-extent #:rsx-level-blocks #:rsx-texture-row-bytes #:rsx-texture-level-bytes
    #:rsx-texture-face-bytes #:rsx-texture-level-offset #:rsx-texel-offset
    #:rsx-event #:+rsx-event-clear+ #:+rsx-event-draw+ #:+rsx-event-flip+
    #:+rsx-running+ #:+rsx-idle+ #:+rsx-spin+ #:+rsx-blocked+ #:+rsx-limit+ #:+rsx-error+
    ;; the vertex program (vp.lisp): two ISAs over one word, the interpreter
    #:rsx-vpv #:rsx-vps #:vp-decode-vec #:vp-decode-sca #:vp-execute-vec #:vp-execute-sca #:vp-word
    #:vp-step #:vp-run #:vp-swizzle-sel #:vp-target #:vp-encoding
    ;; the fragment program (fp.lisp)
    #:rsx-fp #:fp-decode #:fp-execute #:fp-fetch #:fp-fetch-word #:fp-opcode #:fp-has-constant #:fp-length
    #:fp-flow-p #:fp-run #:fp-encoding
    ;; the command processor (fifo.lisp, dispatch.lisp)
    #:rsx-method #:rsx-command #:rsx-run #:rsx-assemble #:rsx-assemble-labels))
