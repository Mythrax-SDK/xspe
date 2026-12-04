;;;; package.lisp - the DEV.RCNT package: root counters, as the PS1 and the PS2's IOP have them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.rcnt
  (:use :cl :core)
  (:export
    #:rcnt #:make-rcnt #:rcnt-count #:rcnt-mode #:rcnt-target #:rcnt-frac #:rcnt-last
    #:+rcnt-never+ #:+rcnt-gate-none+ #:+rcnt-gate-hblank+ #:+rcnt-gate-vblank+
    #:rcnt-setup #:rcnt-advance #:rcnt-sync #:rcnt-to-event #:rcnt-take-fired
    #:rcnt-reg-read #:rcnt-reg-write #:rcnt-vblank-resets-p #:rcnt-paused-p))
