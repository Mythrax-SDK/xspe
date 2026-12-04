;;;; rcnt.lisp - tests of the root counters' description: a bank of a 16-bit and a 32-bit counter on the test's clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A bank with counter 0 of 16 bits (no gate signal) and counter 1 of 32
;;;; bits (gated by the vblank, MODE.13-14 written), brought up to a clock
;;;; the test moves, one count a cycle unless a case says another rate: the
;;;; rates, the target with and without zero return, a target below the
;;;; count, a count stepped through its target, a free-running counter's
;;;; target at each lap, a zero-return target at the top, the top at the
;;;; wrap, one shot and repeat, the toggle, the reads and writes, the gates ([PSXSPX] "Timers", [PS2TEK] "IOP Timers").

(in-package :dev.rcnt)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defvar *b* (make-rcnt))
(defvar *t* 0)

(defun at (n &optional (i 0) (num 1) (den 1))
  "the clock N cycles on, counter I brought up to it -> the counters whose interrupt came"
  (setq *t* (+ *t* n))
  (rcnt-sync *b* i *t* num den)
  (rcnt-take-fired *b*))

(defun cnt (i) (rcnt-reg-read *b* i 0))
(defun mode (i) (rcnt-reg-read *b* i 4))

(defun rcnt-main ()
  (rcnt-setup *b* 0 #xFFFF #x3FF +rcnt-gate-none+)
  (rcnt-setup *b* 1 #xFFFFFFFF #x63FF +rcnt-gate-vblank+)
  (rcnt-reg-write *b* 0 4 0) (rcnt-reg-write *b* 1 4 0)
  ;; ---- rates
  (at 1000)
  (check "a count a cycle: 1000" (cnt 0) 1000)
  (rcnt-reg-write *b* 0 4 0) (at 10 0 1 8)
  (check "1 in 8: 1 after 10 cycles, 2 kept for later" (list (cnt 0) (aref (rcnt-frac *b*) 0)) '(1 2))
  (at 6 0 1 8)
  (check "2 after 16" (cnt 0) 2)
  (rcnt-reg-write *b* 0 4 0) (at 1024 0 375 1024)
  (check "375 in 1024" (cnt 0) 375)
  ;; ---- the target, zero return, repeat
  (rcnt-reg-write *b* 0 8 100) (rcnt-reg-write *b* 0 4 #x58)
  (check "to the target: 100" (rcnt-to-event *b* 0) 100)
  (check "reached at 100: its interrupt, MODE.11" (list (at 100) (logand (mode 0) #x800)) '(1 #x800))
  (check "the read cleared MODE.11" (logand (mode 0) #x800) 0)
  (check "TARGET + 1 a period: the next 101 on" (rcnt-to-event *b* 0) 101)
  (check "1 after: count 0, then 100 on again" (list (at 1) (cnt 0) (at 100)) '(0 0 1))
  ;; ---- one shot: one interrupt, MODE.10 a pulse; a MODE write rearms it, a TARGET write does not
  (rcnt-reg-write *b* 0 4 #x18)
  (check "one shot: its interrupt once" (list (at 100) (at 101)) '(1 0))
  (check "MODE.10 still set; no event" (list (logand (mode 0) #x400) (rcnt-to-event *b* 0)) (list #x400 +rcnt-never+))
  (rcnt-reg-write *b* 0 8 50)
  (check "a TARGET write: still none" (rcnt-to-event *b* 0) +rcnt-never+)
  (rcnt-reg-write *b* 0 4 #x18)
  (check "a MODE write: 50 on" (rcnt-to-event *b* 0) 50)
  ;; ---- toggle: MODE.10 inverts, the interrupt when it falls
  (rcnt-reg-write *b* 0 8 10) (rcnt-reg-write *b* 0 4 #xD8)
  (check "toggle: raised, not, raised" (list (at 10) (at 11) (at 11)) '(1 0 1))
  ;; ---- the top: its interrupt at the wrap, once
  (rcnt-reg-write *b* 0 4 #x60) (rcnt-reg-write *b* 0 0 #xFFF0)
  (check "16 to the wrap" (rcnt-to-event *b* 0) 16)
  (check "at FFFF already flagged, at the wrap not again; count 0"
         (list (at 15) (logand (mode 0) #x1000) (at 1) (logand (mode 0) #x1000) (cnt 0)) '(1 #x1000 0 0 0))
  ;; ---- a target below the count, without and with zero return: reached after the wrap
  (rcnt-reg-write *b* 0 4 #x50) (rcnt-reg-write *b* 0 0 #xFFF0) (rcnt-reg-write *b* 0 8 5)
  (check "target 5 from FFF0: 21 on, reached" (list (rcnt-to-event *b* 0) (at 21)) '(21 1))
  (rcnt-reg-write *b* 0 4 #x58) (rcnt-reg-write *b* 0 0 #xFFF0) (rcnt-reg-write *b* 0 8 5)
  (check "zero return: reached after the wrap, 3 past it: 2, then 3 on" (list (at 24) (cnt 0) (rcnt-to-event *b* 0))
         '(1 2 3))
  ;; ---- zero return, one count at a time through the target (as hblank-clocked counts come): back to 0
  (rcnt-reg-write *b* 0 8 3) (rcnt-reg-write *b* 0 4 #x08)
  (check "1, 2, 3 (the target), then 0" (list (progn (rcnt-advance *b* 0 1) (cnt 0)) (progn (rcnt-advance *b* 0 1) (cnt 0))
                                               (progn (rcnt-advance *b* 0 1) (cnt 0)) (progn (rcnt-advance *b* 0 1) (cnt 0)))
         '(1 2 3 0))
  ;; ---- free running past its target: the target again after each wrap, its interrupt each time
  (rcnt-reg-write *b* 0 8 100) (rcnt-reg-write *b* 0 4 #x50)
  (check "at 100, then a turn (65536) later, then another" (list (at 100) (rcnt-to-event *b* 0) (at #x10000) (at #x10000))
         '(1 #x10000 1 1))
  ;; ---- zero return with the target at the top: it restarts there, which sets no MODE.12
  (rcnt-reg-write *b* 0 8 #xFFFF) (rcnt-reg-write *b* 0 4 #x38) (rcnt-reg-write *b* 0 0 #xFFF0)
  (check "at FFFF: the target's flag, not the top's; then 0" (list (at 15) (logand (mode 0) #x1800) (at 1) (cnt 0))
         '(1 #x800 0 0))
  ;; ---- 32 bits, the MODE bits a write keeps
  (at 0 1)                                     ; counter 1 brought up to the clock before its registers
  (rcnt-reg-write *b* 1 4 #xFFFF) (rcnt-reg-write *b* 1 0 #xFFFFFFFE)
  (check "MODE keeps its counter's bits: #x63FF and MODE.10" (logand (mode 1) #xFFFF) #x67FF)
  (rcnt-reg-write *b* 1 4 #x20) (rcnt-reg-write *b* 1 0 #xFFFFFFFE)
  (check "32 bits: 2 to the wrap, its interrupt there" (list (rcnt-to-event *b* 1) (at 2 1)) '(2 2))
  ;; ---- the gates
  (rcnt-reg-write *b* 0 4 1) (at 100)
  (check "no gate signal, mode 0: stopped" (list (cnt 0) (rcnt-paused-p *b* 0)) '(0 t))
  (rcnt-reg-write *b* 0 4 7) (at 100)
  (check "mode 3: stopped" (cnt 0) 0)
  (rcnt-reg-write *b* 0 4 3) (at 100)
  (check "mode 1: it runs" (cnt 0) 100)
  (check "no gate signal, mode 1: the vblank does not restart it" (rcnt-vblank-resets-p *b* 0) nil)
  (rcnt-reg-write *b* 1 4 3)
  (check "gated by the vblank, mode 1: it restarts there; mode 0 not"
         (list (rcnt-vblank-resets-p *b* 1) (progn (rcnt-reg-write *b* 1 4 1) (rcnt-vblank-resets-p *b* 1))) '(t nil))
  nil)

(rcnt-main)
