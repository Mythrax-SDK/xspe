;;;; package.lisp - the CORE package: the shared vocabulary of every guest and host description.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :core
  (:use :cl)
  (:export
    ;; the abstract graphics state (gfx.lisp), shared by the RSX and Vulkan
    #:defgfxenum #:defgfxstate #:gfx #:make-gfx #:copy-gfx #:gs #:gfx-ref #:gfx-code #:gfx-draw #:gfx-flip
    #:defgpu #:defgfxop #:defgfxread #:find-gpu #:gpu-name #:gpu-state #:gpu-doc #:*gpus* #:*gfx-ops* #:gfx-op #:gop-name #:gop-fn
    #:gop-params #:gop-body #:gop-writes #:gop-doc #:gfx-type-width #:defgfxrewrite #:*gfx-rewrites*
    #:gfx-rewrite-topology #:gfx-rewrite-indexed #:gfx-rewrite-count #:gfx-rewrite-source
    #:gfx-draw-indirect #:gfx-clear #:gfx-clear-masked #:gfx-descriptor #:gfx-collect-writes #:*gfx-fields* #:*gfx-enums* #:gfx-enum-names #:gfx-enum-code
    #:gfx-find-field
    ;; cost models (cost.lisp): one per host ISA, chosen at build time
    #:defcostmodel #:cost-entry #:make-cost-entry #:cost-entry-p #:cost-lat #:cost-rtp #:cost-uops
    #:cost-ports #:cost-src #:cost-model #:cost-model-p #:costm-name #:costm-isa #:costm-role #:costm-unit
    #:costm-doc #:costm-props #:*cost-models* #:*cost-cpu* #:*cost-gpu* #:find-cost-model
    #:cost-class-entry #:cost-model-classes #:cost-units
    #:*cost-sem-kinds* #:cost-sem-kinds #:cost-sem-entry #:generic-cpu #:generic-gpu
    #:copy-gfx-field #:gff-group #:gff-name #:gff-slot #:gff-type #:gff-index #:gff-count #:gff-binding #:gff-event #:gff-part #:gff-default #:gfx-field #:gfx-field-p #:gfx-lisp-type #:gfx-slot-spec #:gfx-sym #:make-gfx-field
    #:u1 #:u2 #:u3 #:u4 #:u5 #:u6 #:u7 #:u8 #:u16 #:u24 #:u32 #:u64 #:u128 #:s8 #:s16 #:s32 #:s64 #:f32 #:f64 #:v128
    #:*ctil-entries* #:*ctil-hosts* #:*ctil-state* #:*ctil-state-except* #:*guest-memory* #:*isas* #:add-overflow #:b2i #:bit-at
    #:bit-field #:bits-f32 #:bits-f64 #:bswap #:carry-out #:clz #:copy-insn-info #:copy-isa-info
    #:cpu #:ctz #:decode-tree #:defhost #:define-decoder #:define-entry #:define-executor #:define-state #:definsn
    #:defisa #:f32-bits #:f64-bits #:find-insn #:find-isa #:guest-page #:host-mem-read128
    #:host-mem-read16 #:host-mem-read32 #:host-mem-read64 #:host-mem-read8 #:host-mem-write128
    #:host-mem-hash #:host-mem-write16 #:host-mem-write32 #:host-mem-write64 #:host-mem-write8 #:host-newline
    #:*guest-wide-memory* #:*wmem-layout* #:guest-wide-page #:wmem-read #:wmem-write #:host-wmem-reserve
    #:host-wmem-read8 #:host-wmem-read16 #:host-wmem-read32 #:host-wmem-read64 #:host-wmem-read128
    #:host-wmem-write8 #:host-wmem-write16 #:host-wmem-write32 #:host-wmem-write64 #:host-wmem-write128
    #:host-mem-cas32 #:host-mem-cas64 #:host-wmem-cas8 #:host-wmem-cas16 #:host-wmem-cas32 #:host-wmem-cas64
    #:host-wmem-cas128 #:mem-cas #:wmem-cas #:wmem-cas128 #:cas-mem #:cas-mem128
    #:host-line-lock #:host-line-unlock #:line-locked
    #:host-write-dec #:host-write-hex #:host-write-string #:host-write-udec #:insn #:insn-asm #:insn-body
    #:insn-doc #:insn-encoding #:insn-fields #:insn-fn #:insn-fn-name #:insn-index #:insn-info
    #:insn-info-p #:insn-isa #:insn-mask #:insn-match #:insn-name #:isa-doc #:isa-encode
    #:isa-endian #:isa-fields-of #:isa-info #:isa-info-p #:isa-insn-list #:isa-insns #:isa-name
    #:isa-state #:isa-width #:lane #:lowest-run #:make-insn-info #:make-isa-info #:mem-read
    #:mem-write #:ones #:parse-encoding #:popcnt #:register-insn #:rotl
    #:rotr #:saturate #:set-lane #:sext #:vlanes #:vmap #:vsplat #:wrap
    ;; texel formats, layouts and their derived matches (texfmt.lisp)
    #:deftexfmt #:texfmt-code #:texfmt #:texfmt-p #:make-texfmt #:tf-name #:tf-code #:tf-words #:tf-codec
    #:tf-block #:tf-channels #:tf-usage #:tf-host #:tf-props #:*texfmts* #:texfmt-register #:texfmt-find
    #:texfmt-fields #:texfmt-field #:texfmt-block-bytes #:texfmt-used-fields #:texfmt-plan #:texfmt-select
    #:texfmt-cost #:texfmt-swizzle #:texfmt-repack-form #:texfmt-widen #:texfmt-f16-f32-bits
    #:texfmt-f24-f32-bits #:texfmt-f32-unorm #:texfmt-uf-f32-bits #:define-texfmt-texel #:bc1-texel #:bc2-texel #:bc3-texel #:texfmt-texel #:texfmt-texel-p #:texfmt-texel-bytes #:texfmt-morton-2d #:texfmt-morton-3d #:texfmt-gs-addr32 #:texfmt-gs-addr16 #:texfmt-gs-addr8 #:texfmt-gs-addr4 #:texfmt-field-bits #:texfmt-fits
    #:*texfmt-guest-code*
    ;; the programmable pipeline (shade.lisp): values, interfaces, the shading machine
    #:fmap #:deflane #:*shade-lanes* #:defvec #:*shade-vecs* #:vec4 #:vec4-bits #:vec4-splat #:vec4-ref #:vec4-float #:vec4-swizzle #:vec4-merge #:vec4-dot #:fsat
    #:fmax2 #:fmin2 #:fclamp #:fconst #:fexp2 #:fexp #:flog2 #:fsin #:fcos #:fpow
    #:f32-floor #:f32-fract #:f32-sign #:shade-cond-mask #:shade-cond-lane #:shade-write-merge #:f16-bits #:bits16-f32
    #:shade-iface #:make-shade-iface #:shade-iface-reset #:shade-iface-input #:shade-iface-output
    #:shade-slots #:shade-samplers #:+shade-sample-project+ #:+shade-sample-shadow+
    #:shade #:make-shade #:shade-reset #:shade-sample #:shade-derivative #:shade-temps #:shade-consts
    #:shade-stack #:shade-pack-unorm8 #:shade-pack-snorm8 #:shade-pack-unorm16 #:shade-pack-half
    #:shade-unpack-unorm8 #:shade-unpack-snorm8 #:shade-unpack-unorm16 #:shade-unpack-half
    #:shade-srgb-encode #:shade-srgb-decode
    #:shade-temp #:shade-set-temp #:shade-in #:shade-set-in #:shade-out #:shade-set-out
    #:shade-const #:shade-set-const #:shade-cc #:shade-set-cc #:shade-addr #:shade-set-addr
    ;; the ISA in scope (isa.lisp) and register files (regs.lisp): docs/norm.md, topic 1
    #:with-isa #:%isa #:*isa-context* #:isa-in-scope #:isa-key #:static-value
    #:defregs #:reg #:reg0 #:set-reg #:set-reg-ext #:find-regs #:regs-file #:regs-files
    #:regfile #:regfile-p #:rf-name #:rf-count #:rf-width #:rf-storage #:rf-zero #:rf-zero-reads
    #:rf-slot #:rf-role #:rf-scratch #:rf-fields #:rf-doc
    ;; flags as registers (regs.lisp): docs/norm.md, topic 2
    #:reg-field #:set-reg-field #:set-reg-fields #:rf-field
    ;; exceptions and traps (exc.lisp): docs/norm.md, topic 3
    #:raise #:defexceptions #:find-exceptions #:exception-kinds #:exception-code #:*exception-kinds*
    ;; control flow and delay slots (flow.lisp): docs/norm.md, topic 4
    #:defcontrol #:find-control #:insn-pc #:branch-to #:pc-rel #:link-address #:nullify #:branch-now
    #:set-reg-load #:end-block #:step-begin #:step-end
    ;; lanes (vec.lisp): docs/norm.md, topic 5; LSB-0 canonical, big-endian a view
    #:lane-le #:set-lane-le #:vlanes-le #:lane-be #:set-lane-be #:vlanes-be
    ;; undefined values and a model's choices (undef.lisp): docs/norm.md, topic 6
    #:undefined #:undefined-behavior #:model-choice #:*undefined*
    ;; arithmetic helpers moved from the ISAs (bits.lisp): docs/norm.md, topic 7
    #:borrow-out #:sub-overflow #:even-parity #:sats #:satu #:sats-p #:satu-p #:as-int
    #:avgr #:absdiff #:cls #:bitrev #:mulh
    ;; memory and byte order (mem.lisp): docs/norm.md, topic 8
    #:*mem-layout* #:defmem #:find-mem #:mem #:set-mem #:ea #:mem-order
    #:host-ea #:host-ea-r4o28 #:host-mem-alias #:host-map-kind #:defmem-host-map
    ;; CPU models (model.lisp): docs/norm.md, topic 9
    #:defmodel #:with-model #:model-case #:feature-case #:model-value #:model-has
    #:build-case #:build-has #:build-value
    #:find-model #:isa-model #:model-prop #:model-features #:model-has-all #:family-models #:*models*
    ;; the IEEE 754 primitives on bit patterns (float.lisp, docs/float.md)
    #:fadd #:fsub #:fmul #:fdiv #:fsqrt #:ffma #:frem #:fround-int #:fmin #:fmax #:fminnum #:fmaxnum
    #:fcvt #:fcvt-to-int #:int-to-f #:feq #:flt #:fle #:funord #:fcmp-signals #:fneg #:fabs #:fcopysign
    #:fnan-p #:fsnan-p #:finf-p #:fzero-p #:fsubnormal-p #:fsign #:fquiet #:fdefault-nan #:fflags
    #:fdaz #:fftz #:+fflag-invalid+ #:+fflag-divzero+ #:+fflag-overflow+ #:+fflag-underflow+
    #:+fflag-inexact+ #:*float-formats* #:*rounding-modes* #:float-format
    #:float-sign-bit #:float-desc #:fround-parts #:fsig #:funit-exp #:fcanon #:finfinity
    ;; host facts for code that writes machine code (native.lisp)
    #:slot-offset #:entry-address))
