;;;; package.lisp - the SYS.PS1 package: the PlayStation's hardware around its CPU and GPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.ps1
  (:use :cl :core :lib :isa.mips :isa.psxgpu :dev.rcnt)
  (:export
    ;; the machine (bus.lisp, sched.lisp)
    #:*cpu* #:*gpu* #:*now* #:*frames* #:*vblanks* #:*insns* #:ps1-reset #:ps1-run
    #:*ps1-stop* #:ps1-hle-trap #:+hle-trap-base+ #:+hle-trap-ret+ #:ps1-idle
    #:ram-read8 #:ram-read16 #:ram-read32 #:ram-write8 #:ram-write16 #:ram-write32
    #:bus-read32 #:bus-write32 #:bus-read16 #:bus-write16 #:bus-read8 #:bus-write8
    #:irq-raise #:+irq-vblank+ #:+irq-gpu+ #:+irq-cdrom+ #:+irq-dma+ #:+irq-timer0+ #:+irq-timer1+
    #:+irq-timer2+ #:+irq-sio+ #:*hle-on* #:ps1-load-rom #:+irq-spu+ #:+irq-pio+ #:*i-stat* #:*i-mask* #:irq-update
    #:ps1-pal-p #:*cpi* #:*frame-limit* #:*insn-limit* #:*hash-every* #:*present-every*
    #:io-read32 #:io-read16 #:io-read8 #:io-write32 #:io-write16 #:io-write8 #:host-pad-state
    ;; the disc (disc.lisp)
    #:disc-open #:disc-read-sector #:disc-read-user #:*disc-tracks* #:*disc-open* #:disc-track-start
    #:disc-track-type #:disc-end-lba #:disc-root
    ;; pads and cards (sio.lisp)
    #:pad-buttons #:card-open #:*card-on* #:card-bytes #:*card-data* #:card-save-frame
    ;; the picture (present.lisp)
    #:ps1-frame-hash #:ps1-show
    ;; audio (spu.lisp)
    #:*audio-on*))
