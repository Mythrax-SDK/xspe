;;;; package.lisp - the PRESENT package: the abstract graphics state on Vulkan, whatever GPU wrote it; frames shown.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present
  (:use :cl :core :isa.vk)
  (:export
    ;; the presenter (frame.lisp): open it, render the state's targets, clears, pipelines, show
    #:present #:*present* #:*present-arena* #:*present-gfx* #:present-open #:present-close #:present-poll
    #:present-frame #:present-frame-end #:present-end-pass #:present-pass #:present-clear #:present-pipeline #:present-pipeline-key
    #:present-copy-gfx #:present-align #:present-skip #:present-mix #:present-surface-vk-format
    #:present-image-attach #:present-max-images #:present-gpu-open #:present-gpu-close
    #:pr-open #:pr-quit #:pr-device #:pr-layout #:pr-cb #:pr-upload #:pr-upload-buffer #:pr-upload-size
    #:pr-pass-color #:pr-pass-depth #:pr-pass-width #:pr-pass-height #:pr-pipeline #:pr-sampled
    #:pr-target-address #:pr-target-count #:pr-target-format #:pr-target-width #:pr-target-height
    #:pr-target-image #:pr-frames #:pr-draws #:pr-clears #:pr-skipped #:pr-skip-why
    ;; pictures a machine makes itself (picture.lisp)
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-shot
    ;; a rasterizer's primitives drawn exactly by compute shaders (raster.lisp, sx.lisp)
    #:present-flush #:present-raster-open #:present-raster-draw #:present-raster-upload-begin
    #:present-raster-upload #:present-raster-show #:present-raster-read #:*raster* #:rs-open #:rs-draws
    #:rs-skipped #:rs-dispatches
    ;; the device layer (hosts.lisp), declared once for every machine
    #:host-vkp-open #:host-vkp-close #:host-vkp-device #:host-vkp-pipeline-layout #:host-vkp-format-features #:host-vkp-say #:*ref-missing-formats* #:host-vkp-say-depth-formats #:host-vkp-poll
    #:host-vkp-image #:host-vkp-image-view #:host-vkp-upload-buffer #:host-vkp-upload-size
    #:host-vkp-put8 #:host-vkp-put16 #:host-vkp-put32 #:host-vkp-frame-begin #:host-vkp-pass-barrier
    #:host-vkp-frame-end #:host-vkp-pixel #:host-vkp-dump #:host-vkp-texture #:host-vkp-image-free
    #:host-vkp-image-handle #:host-vkp-image-use #:host-vkp-texture-copy #:host-vkp-put-guest
    #:host-vkp-read-image #:host-vkp-wait #:host-vkp-get-guest #:host-vkp-get #:host-vkp-bind-programs
    #:host-vkp-shade-debug #:host-vkp-flush #:host-vkp-raster-open #:host-vkp-raster-pipeline
    #:host-vkp-raster-dispatch #:host-vkp-raster-upload #:host-vkp-raster-read #:host-vkp-raster-output
    #:*present-trace*))
