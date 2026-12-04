;;;; package.lisp - the SYS.PS2 package: the PlayStation 2 machine, its EE kernel and IOP modules as HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One package for the machine's areas (src/sys/ps2/README.md): the EE's
;;;; bus and devices, the kernel (ee/), the IOP's modules (iop/), the
;;;; loader and the binary's entry.

(defpackage :sys.ps2
  (:use :cl :core :lib :isa.mips :isa.gs :dev.rcnt :dev.spu2)
  (:export
    ;; the machine (mem.lisp ... dmac.lisp)
    #:*ee* #:*gsm* #:ps2-reset #:ee-cycles #:*ee-cycles* #:*vblanks*
    #:ram-read32 #:ram-write32 #:ram-read8 #:ram-write8
    #:intc-raise #:*intc-stat* #:*intc-mask* #:dmac-write #:io-read32 #:io-write32
    ;; the kernel (ee/kern.lisp)
    #:kern-boot #:kern-syscall #:kern-step #:*kern-log* #:*kern-todo* #:*kern-unknown*
    ;; the loader (load.lisp)
    #:ps2-boot-image #:ps2-load-elf
    ;; the picture (present.lisp)
    #:ps2-frame-hash #:ps2-show))
