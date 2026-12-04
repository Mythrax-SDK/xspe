;;;; package.lisp - the 3dfx Voodoo Graphics (SST-1) and Voodoo2, described as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.voodoo
  (:use :cl :core)
  (:export
   ;; the machine and its state
   #:voodoo #:vd #:make-vd #:vd-gfx #:vd-fb #:vd-tex #:vd-reg #:vd-reset #:vd-model-tmus
   #:vd-pixels-in #:vd-pixels-out #:vd-zfunc-fail #:vd-afunc-fail #:vd-chroma-fail #:vd-triangles
   #:vd-swaps #:vd-front #:vd-refused
   ;; the register table and the fields
   #:vd-register-table #:vd-bit-table #:vd-registers #:vd-bit-tables #:vd-reg-address #:vd-reg-name
   #:vd-field #:vd-fields #:vd-field-list #:vd-set-field
   ;; the instructions: register writes and the memory ports
   #:defvd #:vd-write #:vd-read #:vd-write-float #:vd-lfb-write16 #:vd-lfb-read16 #:vd-tex-write
   #:vd-commands #:vd-sem-body #:vd-writes #:vd-command-of
   ;; the combine units, as semantics
   #:vd-cc #:vd-combine #:vd-combine-expr #:vd-combine-config #:vd-combine-configs #:vd-tc
   ;; the reference rasterizer
   #:vd-pixel #:vd-buffer-base #:vd-row-pixels #:vd-texel #:vd-dither #:vd-fog-alpha #:vd-wfloat
   ;; costs and plans
   #:vd-cost #:vd-op-plan #:vd-op-commands #:*vd-cost-classes*
   ;; the platform
   #:host-pci-find #:host-pci-read32 #:host-pci-write32 #:host-phys-map #:host-phys-unmap
   #:host-vd-write32 #:host-vd-read32 #:vd-card-open
   ;; the card as a display (display.lisp)
   #:vd-display-open #:vd-display-begin #:vd-display-put2 #:vd-display-swap #:vd-display-close
   #:vd-rgb565 #:vd-out #:vd-in #:vd-fifo-wait #:vd-idle #:*vd-card* #:*vd-ref*))
