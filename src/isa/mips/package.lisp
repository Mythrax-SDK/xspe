;;;; package.lisp - the ISA.MIPS package: MIPS (the PS1's R3000A, the PS2's R5900, the N64's VR4300) on one abstract machine; its state contract.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.mips
  (:use :cl :core)
  (:export
    ;; CPU models (model.lisp, model/*.lisp)
    #:mips-models #:mips-model-isa #:mips-model-prop #:mips-model-features #:with-mips-model
    #:r3000a #:r5900 #:vr4300 #:mips-order
    ;; the state (state.lisp): one struct for every model
    #:mips #:make-mips #:mips-p #:copy-mips
    #:mips-gpr #:mips-gprhi #:mips-hi #:mips-lo #:mips-hi1 #:mips-lo1 #:mips-sa
    #:mips-pc #:mips-npc #:mips-nnpc #:mips-bd #:mips-jmp #:mips-exc
    #:mips-ldr #:mips-ldv #:mips-lfr #:mips-lfv #:mips-bt
    #:mips-cop0 #:mips-fpr #:mips-fcr31 #:mips-facc #:mips-cop2d #:mips-cop2c #:mips-vf
    #:mips-cop0w #:mips-tlbw #:mips-fpd #:mips-llbit #:mips-c0latch #:mips-cop2l
    #:mips-cycles #:mips-retired #:mips-rndbase #:mips-rndprev #:mips-rndpwired
    #:mips-re #:mips-cached #:mips-lastva #:mips-ictag #:mips-icdata #:mips-dctag
    #:mips-dcdata #:mips-ce #:mips-why #:mips-gaps #:vr4300-gap-name
    #:+exc-none+ #:+exc-illegal+ #:+exc-syscall+ #:+exc-break+ #:+exc-overflow+
    #:+exc-adel+ #:+exc-ades+ #:+exc-trap+ #:+exc-cpu+ #:+exc-ibe+ #:+exc-dbe+
    #:+exc-mod+ #:+exc-tlbl+ #:+exc-tlbs+ #:+exc-tlbl-miss+ #:+exc-tlbs-miss+ #:+exc-fpe+
    #:+exc-unsupported+
    ;; a machine's bus (bus.lisp, XSPE_MIPS_BUS): defined again by the machine
    #:mips-bus-read8 #:mips-bus-read16 #:mips-bus-read32 #:mips-bus-read64 #:mips-bus-read128
    #:mips-bus-write8 #:mips-bus-write16 #:mips-bus-write32 #:mips-bus-write64 #:mips-bus-write128
    #:mips-bus-fetch32
    ;; the R5900's (ee.lisp, cop0.lisp, fpu.lisp, vu0.lisp)
    #:mips-cpcond0 #:mips-cop0x #:mips-tlb #:mips-vacc
    #:r5900-exc-code #:r5900-take-exception #:r5900-take-level2
    #:r5900-interrupt-p #:r5900-take-interrupt #:r5900-reset-cop0
    ;; the encodings (defmips.lisp, gen/opcodes.lisp)
    #:defmipsenc #:defmips #:mips-encoding #:mips-encodings
    ;; the guest role (exec.lisp, asm.lisp), per model: r3000a-step, r5900-run ...
    #:mips-fetch #:mips-assemble #:mips-load-program #:mips-reset
    ;; the R3000A's coprocessor 0 (cop0r3k.lisp): exceptions and interrupts
    #:+exc-interrupt+ #:r3000a-exc-code #:r3000a-take-exception #:r3000a-interrupt
    #:r3000a-interrupt-pending-p #:r3000a-sys-step #:r3000a-sys-run #:r3000a-reset
    ;; the R3000A's coprocessor 2, the GTE (gte.lisp): its registers 0-63
    #:gte-read #:gte-write
    ;; the N64 RSP (model rsp: rsp.lisp, rspvu.lisp): the step and run are
    ;; exec.lisp's rsp-step, rsp-run
    #:rsp #:rsp-step #:rsp-run #:rsp-set-pc #:rsp-cop0-read #:rsp-cop0-write #:+rsp-halt+
    #:+rsp-dmem+ #:+rsp-imem+ #:rsp-load-program
    #:mips-rspvr #:mips-rspacc #:mips-rspvco #:mips-rspvcc #:mips-rspvce
    #:mips-rspdivin #:mips-rspdivout #:mips-rspdph
    ;; the VR4300's (mmu4k.lisp, cop0r4k.lisp, cache4k.lisp, fpu4k.lisp)
    #:vr4300-reset #:vr4300-step #:vr4300-run #:vr4300-take-exception #:vr4300-exc-code #:vr4300-interrupt-p
    #:vr4300-take-interrupt #:vr4300-set-ip #:vr4300-count #:vr4300-random
    #:vr4300-cop0-read #:vr4300-cop0-write #:vr4300-tlb-write #:vr4300-lookup
    #:vr4300-translate #:vr4300-vtop #:vr4300-fetch-word #:vr4300-cache-op
    #:vr4300-gap #:vr4300-refuse #:+vr-gap-pc64+ #:+vr-gap-hle-mode+ #:+vr-gap-div-sign+
    #:+vr-gap-watch+ #:+vr-gap-ksu3+
    #:vr4300-fpr-read32 #:vr4300-fpr-write32 #:vr4300-fpr-read64 #:vr4300-fpr-write64
    ;; the host role (enc.lisp)
    #:mips-emit32 #:mips-encoder-name))
