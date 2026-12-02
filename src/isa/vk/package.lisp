;;;; package.lisp - the ISA.VK package: host target Vulkan, described as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.vk
  (:use :cl :core)
  (:export
    ;; the Vulkan ISA (defvk.lisp, cost.lisp)
    #:defvk #:vk-sem-body #:vk-writes #:vk-cost #:*vk-cost-hook* #:vk-state-change-plan #:vk-op-commands #:vk-op-plan #:vk-format-op-plan
    ;; the registry and layouts (registry.lisp, layout.lisp)
    #:vk-value #:vk-sizeof #:vk-offsetof #:vk-find-type #:vk-find-command
    ;; the build's limits, features and extensions (limits.lisp, gen/limits.lisp)
    #:vk-limit #:vk-feature #:vk-extension
    ;; the run-time emitter and its arena (emit.lisp, arena.lisp, host.lisp, defvk.lisp)
    #:vk-arena #:make-vk-arena #:vka-init #:vka-reset #:vka-overflow #:vk-alloc #:vk-set #:vk-read #:vk-elt
    #:gfx->vk #:vk-dynamic-bit-of #:*vk-trace* #:*vk-reference-model* #:make-vk-model #:vkm-arena #:vkm-gfx
    #:vk-emit-viewport #:vk-emit-scissor #:vk-emit-depth #:vk-emit-raster #:vk-emit-stencil-reference
    #:vk-emit-blend-constants #:vk-emit-bind-pipeline #:vk-emit-vertex-buffer #:vk-emit-index-buffer
    #:vk-emit-begin-rendering #:vk-emit-end-rendering #:vk-emit-clear #:vk-emit-draw #:vk-emit-draw-indexed
    #:vk-emit-graphics-pipeline #:vk-emit-shader-module
    #:host-vk-destroy-pipeline #:host-vk-destroy-shader-module
    ;; formats (format.lisp): guest formats lowered to Vulkan's, derived
    #:vk-format-of #:vk-format-transform #:vk-format-host-bytes #:vk-texture-channel #:vk-repack
    #:vk-srgb-format #:vk-depth-format-p #:vk-format-report #:vk-format-feature-p
    ;; samplers, views, pushed textures (sampler.lisp)
    #:vk-emit-sampler #:vk-emit-image-view #:vk-texture-writes #:vk-emit-push-textures #:vk-destroy-sampler #:vk-destroy-image-view))
