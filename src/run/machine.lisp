;;;; machine.lisp - one machine interface: the shared command line, run loop, control mode, save states and summary.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An emulator binary is this file's entry around one machine. The
;;;; machine's main.lisp (its XSPE_MACHINE_MAIN) declares its own options
;;;; with DEFINE-MACHINE-OPTIONS (the shared ones below come first) and
;;;; defines again the hooks this file calls; nothing here knows which
;;;; machine it runs:
;;;;
;;;;   (machine-boot)            boot *OPT-IMAGE* -> 0, or an error (said)
;;;;   (machine-open)            after the presenter opened (its GPU's share) -> 0
;;;;   (machine-frames)          frames shown so far (flips, vblanks)
;;;;   (machine-clock)           the virtual clock, microseconds
;;;;   (machine-insns)           guest instructions run
;;;;   (machine-run until)       run on, at most to the next frame, the
;;;;                             instruction limit and virtual time UNTIL ->
;;;;                             +RUN-GO+, +RUN-EXIT+ (the program ended) or
;;;;                             +RUN-FAULT+ (said why)
;;;;   (machine-status)          the control mode's "ok frame ..." line
;;;;   (machine-trace frames)    the control mode's trace N -> 0, or -1 when the machine has none
;;;;   (machine-before-load)     a state is about to load
;;;;   (machine-state-check r)   host-state-load gave R -> R, or -4 when the machine refuses the globals the
;;;;                             file put in place (they replaced the running machine's), after saying why
;;;;   (machine-loaded)          a state was loaded: settings again, host caches reset
;;;;   (machine-summary real-us) the "run:" lines
;;;;   (machine-peek address)    a guest word, for --peek
;;;;   (machine-stall-dump)      the watchdog fired: every guest thread's
;;;;                             state, for a run that goes on with no new
;;;;                             frame -> T when said now, NIL when the
;;;;                             machine says it in its run's next turn
;;;;                             (where its threads are at work), with the
;;;;                             watchdog's last line
;;;;   (machine-deterministic-p) T when this run's guest threads are on the
;;;;                             deterministic scheduler (or the machine has
;;;;                             none on host threads): states are saved and
;;;;                             loaded only then (state-refused-p)
;;;;
;;;; Time: paced (the default) the virtual clock never runs ahead of real
;;;; time (pace.lisp); --deterministic runs on the virtual clock alone, the
;;;; same run every time. Pads: a pad script applies its lines due at each
;;;; frame (host-pad-script-step); the control mode reads commands between
;;;; runs (host-control-read). Save states: the machine's DEFINE-STATE
;;;; globals with guest memory (host-state-save, -load; docs/run.md).
;;;; Frames: the presenter shows them (src/present), --dump-frames writes
;;;; them, the machine hashes its own (its options).

(in-package :run)

(defconstant +run-go+ 0)
(defconstant +run-exit+ 1)
(defconstant +run-fault+ 2)
(defconstant +run-stopped+ 3)   ; a signal asked the binary to stop (host-stop-requested)

;;; ---- the shared options ----------------------------------------------------------------------

(declaim (type u32 *opt-image*)
         (type u64 *opt-headless* *opt-no-gpu* *opt-frames* *opt-insns* *opt-deterministic* *opt-log*
               *opt-control* *opt-peek* *opt-width* *opt-height* *opt-help* *opt-shot* *opt-watchdog*))
(defparameter *opt-image* arg-none)
(defparameter *opt-headless* 0)
(defparameter *opt-no-gpu* 0)
(defparameter *opt-frames* 0)          ; 0: no limit
(defparameter *opt-insns* 0)           ; 0: no limit
(defparameter *opt-deterministic* 0)
(defparameter *opt-log* 1)
(defparameter *opt-control* 0)
(defparameter *opt-peek* 0)            ; 0: none
(defparameter *opt-width* 0)           ; 0: the machine's (machine-size)
(defparameter *opt-height* 0)
(defparameter *opt-help* 0)
(defparameter *opt-watchdog* 60)       ; seconds of running with no new frame; 0: no watchdog
(defparameter *opt-shot* 0)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *shared-options*
    '((:flag "--headless" *opt-headless* "render offscreen, no window")
      (:flag "--no-gpu" *opt-no-gpu* "no presenter: the GPU draws in the machine, nothing is shown")
      (:number "--frames" *opt-frames* "N" "stop after N frames")
      (:number "--insns" *opt-insns* "N" "stop after N guest instructions")
      (:setting "--dump-frames" "PRESENT_DUMP" "DIR" "headless: write each frame shown as DIR/frame-NNNNN.ppm")
      (:flag "--deterministic" *opt-deterministic* "virtual clock only: as fast as possible, reproducible")
      (:number "--log" *opt-log* "N" "0 quiet, 1 boot and summary, more: the machine's")
      (:setting "--pad-script" "PAD_SCRIPT" "FILE" "pad 0 from FILE (docs/run.md, \"Scripted input\")")
      (:flag "--control" *opt-control* "commands on stdin: run N, press/release B, stick L|R X Y, shot, status, save F, load F, trace N, quit")
      (:setting "--control-log" "CONTROL_LOG" "FILE" "log the pad commands with their frames: a pad script")
      (:setting "--load-state" "LOAD_STATE" "FILE" "start from a save state (written by the control mode's save)")
      (:setting "--fs-root" "FS_ROOT" "DIR" "the platform's file system root (default ./kit-fs)")
      (:number "--width" *opt-width* "N" "the presenter's width")
      (:number "--height" *opt-height* "N" "the presenter's height")
      (:number "--peek" *opt-peek* "ADDR" "at the end: 64 guest words from ADDR (for a disassembler)")
      (:number "--watchdog" *opt-watchdog* "S" "after S seconds of running with no new frame, every guest thread's state, once (default 60; 0: never)")
      (:flag "--shot" *opt-shot* "headless: at the end, the shown frame to kit-shot.ppm")
      (:flag "--help" *opt-help* "this text"))))

;; (define-machine-options "what IMAGE is" option...): the command line, the
;; image, the shared options then the machine's (cli.lisp's forms):
;; PARSE-ARGS and USAGE
(defmacro define-machine-options (image &rest options)
  `(define-options parse-args usage (:arg *opt-image* "IMAGE" ,image) ,@*shared-options* ,@options))

;;; ---- the hooks ---------------------------------------------------------------------------------
;;; Defined again by the machine's main.lisp: no direct calls.

(declaim (notinline machine-boot machine-open machine-frames machine-clock machine-insns machine-run
                    machine-status machine-trace machine-loaded machine-summary machine-peek machine-size machine-stall-dump
                    machine-before-load machine-state-check machine-deterministic-p))

(defun machine-boot () -1)
(defun machine-open () 0)
(defun machine-frames () 0)
(defun machine-clock () 0)
(defun machine-insns () 0)
(defun machine-run (until) (declare (type u64 until) (ignorable until)) +run-exit+)
(defun machine-status () (host-write-string "ok") (host-newline) nil)
(defun machine-trace (frames) (declare (type u64 frames) (ignorable frames)) -1)
(defun machine-loaded () nil)
(defun machine-stall-dump ()
  (host-write-string "run: watchdog: this machine shows no thread state")
  (host-newline)
  t)
(defun machine-deterministic-p () t)
(defun machine-before-load () nil)
(defun machine-state-check (r) (declare (type (signed-byte 32) r)) r)
(defun machine-summary (real-us) (declare (type u64 real-us) (ignorable real-us)) nil)
(defun machine-peek (address) (declare (type u32 address) (ignorable address)) 0)
(defun machine-size () "the presenter's default width + 65536 * height" (+ 640 (* 65536 480)))

;;; ---- the run --------------------------------------------------------------------------------

(defun limit-reached-p ()
  (or (and (/= *opt-frames* 0) (>= (machine-frames) *opt-frames*))
      (and (/= *opt-insns* 0) (>= (machine-insns) *opt-insns*))
      (= (present:present-poll) 1)))

;;; ---- the watchdog --------------------------------------------------------------------------------
;;; A run that goes on with no new frame (its guest threads run, livelocked, and show nothing) says once, after
;;; --watchdog seconds of it, what every guest thread is doing (machine-stall-dump), and goes on; the summary
;;; says it fired. The seconds are those the guest ran (machine-run): the control mode's pauses and the
;;; pacer's sleeps do not count, and a guest that runs no instruction (stopped, or deadlocked) does not fire it.

(declaim (type u64 *wd-frames* *wd-insns* *wd-run-us* *wd-fired-frame* *wd-fired-insns*) (type u8 *wd-fired*))
(defparameter *wd-frames* 0 "the frames at the last new one")
(defparameter *wd-insns* 0 "the instructions run at the last new frame")
(defparameter *wd-run-us* 0 "microseconds of running since the last new frame")
(defparameter *wd-fired* 0 "1: the watchdog fired (once a run)")
(defparameter *wd-fired-frame* 0 "the frame it fired at")
(defparameter *wd-fired-insns* 0 "the instructions run with no new frame when it fired")

(defun watchdog-step (frames insns us)
  "a machine-run of US real microseconds ended at FRAMES and INSNS -> T when the watchdog fires now"
  (declare (type u64 frames insns us))
  (if (/= frames *wd-frames*)
      (progn (setq *wd-frames* frames *wd-insns* insns *wd-run-us* 0) nil)
      (progn
        (setq *wd-run-us* (wrap 64 (+ *wd-run-us* us)))
        (when (and (/= *opt-watchdog* 0) (= *wd-fired* 0) (> insns *wd-insns*)
                   (>= *wd-run-us* (wrap 64 (* *opt-watchdog* 1000000))))
          (setq *wd-fired* 1 *wd-fired-frame* frames *wd-fired-insns* (- insns *wd-insns*))
          t))))

(defun run-loop ()
  "run until a limit or the end -> the last stop code"
  (pace-reset (machine-clock))
  (loop
    (when (/= (host-stop-requested) 0) (return +run-stopped+))
    (when (limit-reached-p) (return +run-go+))
    (host-pad-script-step (machine-frames))
    (let ((until (if (= *opt-deterministic* 1)
                     #xFFFFFFFFFFFFFFFF
                     (progn (pace-wait (machine-clock)) (pace-limit)))))
      (let* ((t0 (host-real-usec)) (stop (machine-run until)))
        (declare (type u64 t0))
        (when (watchdog-step (machine-frames) (machine-insns) (wrap 64 (- (host-real-usec) t0)))
          (say 0 "run: watchdog: " (udec *opt-watchdog*) " s of running with no new frame, at frame "
               (udec *wd-fired-frame*) ", " (udec *wd-fired-insns*) " instructions run meanwhile; the guest's threads:")
          (when (machine-stall-dump)
            (say 0 "run: watchdog: the run goes on")))
        (unless (= stop +run-go+)
          (return stop))))))

(defconstant +state-refused+ -4)   ; machine-state-check refused the globals loaded: the machine cannot go on

(defun load-state ()
  "load the state file (host-state-load) -> 0 loaded, 1 none, negative an error (+STATE-REFUSED+: the machine's
   own check, after the file replaced its globals)"
  (machine-before-load)
  (let ((r (machine-state-check (host-state-load))))
    (when (= r 0)
      (machine-loaded))
    r))

(defun state-refused-p (what)
  "T, after saying why, when WHAT (a state's save or load: --load-state, or the control mode's save or load)
   cannot be done in this run: its guest threads are host threads, whose places in their code a state does not
   hold; on the deterministic scheduler a state holds the whole machine"
  (declare (type string what))
  (if (machine-deterministic-p)
      nil
      (progn
        (host-write-string what)
        (host-write-string " needs the deterministic scheduler, and this run's guest threads are host threads: ")
        (host-write-string "run it with --deterministic")
        (host-newline)
        t)))

(defun control-loop ()
  "commands from the platform until quit or the end of the run -> the last stop code"
  (loop
    (when (/= (host-stop-requested) 0) (return +run-stopped+))
    (let ((code (host-control-read (machine-frames))))
      (case code
        (0 (return +run-go+))
        (1 (setq *opt-frames* (+ (machine-frames) (host-control-arg)))
           (let ((stop (run-loop)))
             (unless (= stop +run-go+)
               (when (= stop +run-exit+) (say 0 "ok the program ended"))
               (return stop)))
           (say 0 "ok frame " (udec (machine-frames))))
        (2 (say 0 "ok"))
        (3 (when (shot-or-say "error: ")
             (say 0 "ok shot kit-shot.ppm frame " (udec (machine-frames)))))
        (4 (machine-status))
        (6 (unless (state-refused-p "error: save")
             (let ((r (host-state-save)))
               (if (= r 0)
                   (say 0 "ok saved frame " (udec (machine-frames)))
                   (say 0 "error: the state was not saved (" (dec r) ")")))))
        (7 (unless (state-refused-p "error: load")
             (let ((r (load-state)))
               (cond ((= r 0) (say 0 "ok loaded frame " (udec (machine-frames))))
                     ((= r +state-refused+)
                      (say 0 "error: the state was not loaded (" (dec r) "): it replaced the machine's globals, so the run stops")
                      (return +run-fault+))
                     (t (say 0 "error: the state was not loaded (" (dec r) ")"))))))
        (8 (if (= (machine-trace (+ (machine-frames) (host-control-arg))) 0)
               (say 0 "ok trace to frame " (udec (+ (machine-frames) (host-control-arg))))
               (say 0 "error: no trace on this machine")))
        (otherwise (say 0 "error: not a command"))))))

(defun run-main ()
  "the binary: the command line, boot, the presenter, a state, the run, the summary -> the exit status"
  (when (or (/= (parse-args) 0) (= *opt-help* 1) (= *opt-image* arg-none))
    (host-write-string "usage: kit [options] IMAGE")
    (host-newline)
    (usage)
    (return-from run-main (if (= *opt-help* 1) 0 2)))
  (when (and (= (host-state-given) 1) (state-refused-p "run: --load-state"))
    (return-from run-main 2))
  (let ((r (machine-boot)))
    (unless (= r 0)
      (say 0 "run: the image did not boot (" (dec r) ")")
      (return-from run-main 1)))
  (unless (= *opt-no-gpu* 1)
    (let* ((size (machine-size))
           (r (present:present-open (if (= *opt-width* 0) (ldb (byte 16 0) size) *opt-width*)
                                    (if (= *opt-height* 0) (ldb (byte 16 16) size) *opt-height*)
                                    (if (= *opt-headless* 1) 2 0))))
      (cond ((= r 0) (machine-open))
            ((= r -5)
             (say 0 "run: refused: a display is there and this binary has no window, built without SDL3 "
                  "(XSPE_WITH_SDL3=OFF, or SDL3 not found); give --headless or --no-gpu, or build it with SDL3")
             (return-from run-main 2))
            (t (say 0 "run: no presenter (" (dec r) "): frames are not shown")))))
  (let ((r (load-state)))
    (cond ((= r 0) (say 1 "run: state loaded at frame " (udec (machine-frames))))
          ((< r 0)
           (say 0 "run: the state was not loaded (" (dec r) ")")
           (present:present-close)
           (return-from run-main 1))))
  (let* ((v0 (machine-clock))
         (t0 (host-real-usec))
         (stop (if (= *opt-control* 1) (control-loop) (run-loop)))
         (real (wrap 64 (- (host-real-usec) t0))))
    (when (= stop +run-exit+) (say 1 "run: the program ended"))
    (when (= stop +run-stopped+) (say 0 "run: stopped by signal " (dec (host-stop-requested))))
    (machine-summary real)
    (unless (= *wd-fired* 0)
      (say 0 "run: the watchdog fired at frame " (udec *wd-fired-frame*) ": " (udec *opt-watchdog*)
           " s of running with no new frame (--watchdog), " (udec *wd-fired-insns*) " instructions run meanwhile"))
    ;; the control mode waits for its commands in real time, which no machine time stands for
    (when (and (= *opt-deterministic* 0) (= *opt-control* 0))
      (say-pace (wrap 64 (- (machine-clock) v0)) real))
    (unless (= *opt-peek* 0)
      (dotimes (i 64)
        (let ((a (wrap 32 (+ *opt-peek* (* 4 i)))))
          (say 0 "peek " (hex a 8) " " (hex (machine-peek a) 8)))))
    (when (and (= *opt-shot* 1) (shot-or-say "run: "))
      (say 0 "run: shot kit-shot.ppm"))
    (present:present-close)
    (cond ((= stop +run-fault+) 3)
          ((= stop +run-stopped+) (+ 128 (host-stop-requested)))   ; as the signal's default would
          (t 0))))

(defun shot-or-say (prefix)
  "the shown frame to kit-shot.ppm -> T, or NIL after saying (PREFIX first) why no file was written"
  (declare (type string prefix))
  (let ((r (present:present-shot "kit-shot.ppm")))
    (cond ((= r 0) t)
          ((= *opt-no-gpu* 1)
           (host-write-string prefix)
           (host-write-string "shot kit-shot.ppm not written: --no-gpu, so no presenter holds a frame")
           (host-newline)
           nil)
          (t
           (host-write-string prefix)
           (host-write-string "shot kit-shot.ppm not written: ")
           (host-write-string (if (= r -1) "no presenter is open" "the presenter's read-back failed"))
           (host-write-string " (")
           (host-write-dec r)
           (host-write-string ")")
           (host-newline)
           nil))))

(defun say-pace (virtual real)
  "a paced run's line: whether the machine kept up with real time (its VIRTUAL microseconds at least 98% of the
   REAL ones it took), both times, and when it fell behind, the fraction of real speed it ran at"
  (declare (type u64 virtual real))
  (let ((kept (>= (* virtual 100) (* real 98))))
    (host-write-string (if kept "run: paced, kept up with real time: virtual " "run: paced, fell behind real time: virtual "))
    (say-hundredths (ratio100 virtual 1000000))
    (host-write-string " s in real ")
    (say-hundredths (ratio100 real 1000000))
    (host-write-string " s")
    (unless kept
      (host-write-string ", ")
      (say-hundredths (ratio100 virtual real))
      (host-write-string " of real speed"))
    (host-newline))
  nil)

;; the binary's entry: in the machine's main.lisp, after its hooks
(defmacro define-machine-entry ()
  `(define-entry main "main" ()
     (host-exit-status (run-main))
     nil))

;;; ---- for the machines' summaries ---------------------------------------------------------------

(defun ratio100 (n d)
  "N / D with two decimals, as hundredths"
  (declare (type u64 n d))
  (if (= d 0) 0 (floor (* n 100) d)))

(defun say-hundredths (x)
  (declare (type u64 x))
  (host-write-udec (floor x 100))
  (host-write-string ".")
  (host-write-udec (floor (mod x 100) 10))
  (host-write-udec (mod x 10)))
