;;;; package.lisp - the DEV.SPU2 package: the PS2's sound processor, as its IOP sees it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.spu2
  (:use :cl :core)
  (:export
    #:spu2 #:make-spu2 #:spu2-ram #:spu2-regs #:+spu2-never+
    #:spu2-reset #:spu2-read16 #:spu2-write16 #:spu2-dma-start #:spu2-advance #:spu2-to-event
    #:spu2-take-irq #:spu2-take-dma-ends #:spu2-tsa #:spu2-statx))
