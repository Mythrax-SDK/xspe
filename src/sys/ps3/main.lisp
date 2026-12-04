;;;; main.lisp - the PS3 as a program: boot an image, run it, show its frames.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS3's part of the emulator binary (docs/run.md); the command line's
;;;; shared options, the run loop, the control mode and save states are the
;;;; run interface's (src/run/machine.lisp). Here: its options, boot (a disc
;;;; image, SELF or ELF with the loader), runs of the process's threads with
;;;; the scheduler, the recompiler on unless --interp, which stop at the
;;;; process's exit, a fault or a deadlock, its status, trace and summary.
;;;; The platform's own events (the RSX, vblanks, audio, handlers:
;;;; lv2/plat.lisp) run between slices on the virtual clock.
;;;;
;;;; Time. Paced (the default), the virtual clock never runs ahead of real
;;;; time (src/run/pace.lisp): each sched-run stops at the pace limit, and
;;;; the run loop sleeps until real time catches up, so vblanks come at 60 Hz
;;;; real and an idle game sleeps. --deterministic runs on the virtual
;;;; clock alone, as fast as the host goes: the same instructions, the
;;;; same frames, every time (the tests' mode). The PPU's time base
;;;; (mftb) and the guest's date are the virtual clock's on the
;;;; deterministic scheduler (from 2026-01-01 00:00:00 UTC), the host's on
;;;; host threads (src/sys/ps3/lv2/sched.lisp, thread.lisp).
;;;;
;;;; HLE functions without a body, unknown imports and syscalls are
;;;; logged when called and the run goes on with the HLE's default result;
;;;; the summary counts them. The summary's lines start with "run:" and
;;;; are what the tests check.

(defpackage :sys.ps3.main
  (:use :cl :core :lib :isa.ppc :sys.ps3.lv2 :sys.ps3.loader :run))

(in-package :sys.ps3.main)

;;; ---- options ---------------------------------------------------------------------------------

(declaim (type u64 *opt-interp* *opt-quantum* *opt-profile*) (type u32 *opt-watch*))
(defparameter *opt-interp* 0)
(defparameter *opt-watch* arg-none)    ; the argument ADDR[,LEN] of --watch
(declaim (type u64 *opt-flip-log*))
(defparameter *opt-flip-log* 0)

;; the flip log's clock (src/sys/ps3/lv2/timeline.lisp)
(defun sched-usec () (host-real-usec))
(defparameter *opt-profile* 0)
(defparameter *opt-quantum* 0)         ; 0: the scheduler's default

(define-machine-options "IMAGE: a disc image (.iso), or a SELF or ELF executable"
  (:setting "--dump-programs" "RSX_DUMP" "DIR" "write each RSX vertex/fragment program to DIR")
  (:flag "--interp" *opt-interp* "interpret every instruction (no recompiler)")
  (:number "--quantum" *opt-quantum* "N" "instructions a thread runs before the next one")
  (:setting "--dkey" "DISC_KEY" "KEY" "the disc key: 32 hex digits, or a .dkey file")
  (:setting "--keys" "KEYS_DIR" "DIR" "where <image name>.dkey is looked for")
  (:setting "--app-home" "APP_HOME" "DIR" "the guest's /app_home (default FS-ROOT/app_home)")
  (:setting "--tty" "TTY_OUT" "FILE" "append the guest's TTY to FILE instead of stdout")
  (:flag "--profile" *opt-profile* "at the end: HLE calls and where threads spend their slices")
  (:flag "--flip-log" *opt-flip-log* "a line per flip: wall and virtual time, the RSX's counts, PPU, SPU and platform time")
  (:path "--watch" *opt-watch* "ADDR[,LEN]" "log each write to LEN bytes (4; 1 to 64) from ADDR, its writer and pc; the PPU runs interpreted"))

;;; ---- the run --------------------------------------------------------------------------------
;;;
;;; Save states (docs/run.md): the machine is the HLE's globals (the
;;; scheduler, threads, kernel objects, the RSX), the boot thread's PPU and
;;; the run's counters, with guest memory and the platform's share (pad 0,
;;; open host files). The loader's globals are not in it (the same image
;;; boots to the same ones, and they hold keys), nor the presenter's and
;;; the recompiler's (host objects; the recompiler starts empty).

(defconstant run-chunk 2000000)        ; instructions per sched-run call at most

(declaim (type ppu *cpu*))
(defvar *cpu* (make-ppu))

(declaim (type u64 *run-total* *run-todo* *run-unknown*))
(defparameter *run-total* 0)           ; instructions run
(defparameter *run-todo* 0)            ; calls of HLE functions and syscalls without a body
(defparameter *run-unknown* 0)         ; calls of unknown imports and syscalls

;; the call counters are for profiles and hang reports, not the machine's: a state keeps none, so it does not
;; depend on how many HLE functions the build has (the list itself is checked: hle-state-after-load)
(define-state :packages (:sys.ps3.lv2) :variables (*cpu* *run-total* *run-todo* *run-unknown*)
  :except (sys.ps3.lv2::*hle-calls* sys.ps3.lv2::*lv2-calls* sys.ps3.lv2::*hle-table-kept*))

;;; ---- --watch ADDR[,LEN] (src/sys/ps3/lv2/watch.lisp) -------------------------------------------

(declaim (type u32 *watch-arg-ea* *watch-arg-len* *watch-k*))
(defparameter *watch-arg-ea* 0)
(defparameter *watch-arg-len* 0)        ; 0: no watch
(defparameter *watch-k* 0)              ; the byte of the argument being read

(defun watch-digit (c base)
  "the value of character code C as a digit of BASE, or 255"
  (declare (type s32 c) (type u8 base))
  (let ((d (cond ((and (>= c 48) (<= c 57)) (- c 48))
                 ((and (>= c 97) (<= c 102)) (- c 87))
                 ((and (>= c 65) (<= c 70)) (- c 55))
                 (t 255))))
    (if (< d base) d 255)))

(defun watch-field (i)
  "the number of argument I from byte *WATCH-K* up to a comma or the end
   (decimal, or hex after 0x or #x), *WATCH-K* past it -> ARG-BAD-NUMBER when
   there is none or it does not fit 32 bits"
  (declare (type u32 i))
  (let ((base 10) (v 0) (digits 0))
    (declare (type u8 base) (type u64 v) (type u32 digits))
    (when (and (or (= (host-arg-byte i *watch-k*) 35) (= (host-arg-byte i *watch-k*) 48))
               (= (host-arg-byte i (+ *watch-k* 1)) 120))
      (setq *watch-k* (+ *watch-k* 2) base 16))
    (loop
      (let ((d (watch-digit (host-arg-byte i *watch-k*) base)))
        (when (or (= d 255) (> v #xFFFFFFFF)) (return))
        (setq v (+ (* v base) d) *watch-k* (+ *watch-k* 1) digits (+ digits 1))))
    (let ((c (host-arg-byte i *watch-k*)))
      (if (or (= digits 0) (> v #xFFFFFFFF) (not (or (= c -1) (= c 44)))) arg-bad-number v))))

(defun watch-refuse ()
  "the start of the line refusing --watch's argument"
  (host-write-string "run: --watch ")
  (say-arg *opt-watch*)
  (host-write-string ": "))

(defun watch-option ()
  "read --watch's ADDR[,LEN] -> 0, or 1 after saying what is wrong"
  (if (= *opt-watch* arg-none)
      0
      (progn
        (setq *watch-k* 0)
        (let ((ea (watch-field *opt-watch*)) (len 4))
          (declare (type u64 ea len))
          (when (= ea arg-bad-number)
            (watch-refuse)
            (host-write-string "ADDR is not a number (decimal, or hex after 0x or #x)")
            (host-newline)
            (return-from watch-option 1))
          (when (= (host-arg-byte *opt-watch* *watch-k*) 44)
            (setq *watch-k* (+ *watch-k* 1) len (watch-field *opt-watch*))
            (when (or (= len arg-bad-number) (/= (host-arg-byte *opt-watch* *watch-k*) -1))
              (watch-refuse)
              (host-write-string "LEN is not a number (decimal, or hex after 0x or #x)")
              (host-newline)
              (return-from watch-option 1)))
          (when (or (= len 0) (> len 64))
            (watch-refuse)
            (host-write-string "LEN ")
            (host-write-udec len)
            (host-write-string " is not from 1 to 64")
            (host-newline)
            (return-from watch-option 1))
          (when (> (+ ea len) #x100000000)
            (watch-refuse)
            (host-write-string "the range ends past the 4 GiB of guest addresses")
            (host-newline)
            (return-from watch-option 1))
          (setq *watch-arg-ea* ea *watch-arg-len* len)
          0))))

(defun apply-options ()
  "the options that set the HLE's globals (again after a state is loaded)"
  (setq *fmt-verbose* (min *opt-log* 2)
        *sched-log* (if (>= *opt-log* 3) 1 0)
        *sched-profile* (if (= *opt-profile* 1) 1 0)
        ;; a watch sees the PPU's stores only interpreted: recompiled blocks store straight to memory
        rec:*rec-enabled* (if (or (= *opt-interp* 1) (/= *watch-arg-len* 0)) 0 1)
        ;; the guest threads on host threads, unless the run is to be the same every time
        sched:*sched-host* (if (= *opt-deterministic* 1) 0 1))
  (unless (= *opt-quantum* 0)
    (setq *sched-quantum* *opt-quantum*)))

(defun flips ()
  "the flips the RSX has done"
  (isa.rsx:rsx-flips *gcm-rsx*))

(defun run-budget ()
  "the instructions the next sched-run may run"
  (if (= *opt-insns* 0)
      run-chunk
      (min run-chunk (- *opt-insns* *run-total*))))

(defun say-stop (what)
  "the run ended for a reason other than a limit or the exit"
  (declare (type u8 what))
  (cond ((= what sched-stop-exception)
         (let ((c (sched-current-cpu)))
           (say 0 "run: exception " (dec (ppu-exc c)) " at pc " (hex (ppu-pc c) 8)
                " insn " (hex *sched-insn* 8) " lr " (hex (ppu-lr c) 8))))
        ((= what sched-stop-deadlock) (say 0 "run: deadlock: every thread waits"))
        (t (say 0 "run: stopped (" (dec what) ")"))))

;;; ---- the run interface's hooks (src/run/machine.lisp) ----------------------------------------

(defun machine-size () (+ 1280 (* 65536 720)))
(defun machine-frames () (flips))
(defun machine-clock () (clock-now))
(defun machine-insns () *run-total*)
(defun machine-peek (address) (declare (type u32 address)) (mem-read 32 address))

(defun watch-begin ()
  "start the watch of --watch, after a boot or a state's load"
  (unless (= *watch-arg-len* 0)
    (watch-start *watch-arg-ea* *watch-arg-len*)
    (say 1 "run: watching " (udec *watch-arg-len*) " bytes from " (hex *watch-arg-ea* 8)
         "; the PPU runs interpreted")))

(defun machine-boot ()
  (if (or (/= (watch-option) 0)
          ;; the watch checks the PPU's stores between the deterministic scheduler's slices
          (and (/= *opt-watch* arg-none) (not (machine-deterministic-p))
               (progn (watch-refuse)
                      (host-write-string "the watch needs the deterministic scheduler, and this run's guest threads ")
                      (host-write-string "are host threads: run it with --deterministic")
                      (host-newline)
                      t)))
      2
      (progn
        (apply-options)
        (cond ((sched:sched-host-mode-p)
               (say 1 "run: the guest threads on host threads (--deterministic: on the deterministic scheduler)"))
              ((build-has :threads-host)
               (say 1 "run: the guest threads on the deterministic scheduler (--deterministic)"))
              (t (say 1 "run: the guest threads on the deterministic scheduler (a build without host threads, "
                      "XSPE_THREADS_HOST=OFF)")))
        (let ((r (ldr-boot-arg *cpu* *opt-image*)))
          (when (= r 0)
            (watch-begin)
            (when (= *opt-flip-log* 1) (time-start *gcm-rsx*)))
          r))))

(defun machine-stall-dump () (lv2-stall-report))

(defun machine-deterministic-p ()
  "the guest threads on the deterministic scheduler: --deterministic, or a build without host threads"
  (or (= *opt-deterministic* 1) (not (build-has :threads-host))))

(defun machine-before-load () (hle-state-before-load))
(defun machine-state-check (r) (declare (type (signed-byte 32) r)) (hle-state-after-load r))

(defun machine-loaded ()
  "a state was loaded: the recompiler starts empty, the options again"
  (rec:rec-reset)
  (apply-options)
  (watch-begin)
  (setq *time-log* 0)
  (when (= *opt-flip-log* 1) (time-start *gcm-rsx*))
  nil)

(defun machine-run (until)
  "the threads up to virtual time UNTIL or a chunk of instructions"
  (declare (type u64 until))
  (setq *sched-until* until)
  (setq *run-total* (+ *run-total* (sched-run *cpu* (run-budget))))
  (let ((stop *sched-stop*))
    (cond ((= stop sched-stop-max-steps) +run-go+)
          ((or (= stop sched-stop-hle-todo) (= stop sched-stop-syscall-todo))
           (setq *run-todo* (+ *run-todo* 1))
           +run-go+)
          ((or (= stop sched-stop-hle-unknown) (= stop sched-stop-syscall-unknown))
           (setq *run-unknown* (+ *run-unknown* 1))
           +run-go+)
          ((= stop sched-stop-exit) +run-exit+)
          (t (say-stop stop) +run-fault+))))

(defun machine-trace (frames)
  "the control mode's trace N: a line per draw up to frame FRAMES (src/sys/ps3/present.lisp)"
  (declare (type u64 frames))
  (setq rsxvk::*trace-until* (wrap 32 frames))
  0)

(defun machine-status ()
  "the control mode's status line: the frame, instructions, threads, the current thread's pc"
  (let ((c (sched-current-cpu)))
    (say 0 "ok frame " (udec (flips)) " insns " (udec *run-total*) " threads " (udec *thr-created*)
         " pc " (hex (ppu-pc c) 8) " draws " (udec (present:pr-draws present:*present*))
         " skipped " (udec (present:pr-skipped present:*present*))
         " (programs " (udec (aref (present:pr-skip-why present:*present*) 0))
         " target " (udec (aref (present:pr-skip-why present:*present*) 1))
         " indices " (udec (aref (present:pr-skip-why present:*present*) 2))
         " vertices " (udec (aref (present:pr-skip-why present:*present*) 3))
         " pipeline " (udec (aref (present:pr-skip-why present:*present*) 4)) ")"
         " modules " (udec (rsxvk:psh-made rsxvk:*present-shaders*))
         " failed " (udec (rsxvk:psh-failed rsxvk:*present-shaders*))
         " untranslated " (udec (rsxvk:psh-untranslated rsxvk:*present-shaders*))
         " textures " (udec (rsxvk:tc-uploads rsxvk:*texcache*))
         " without a format " (udec (rsxvk:tc-no-format rsxvk:*texcache*))
         " decoded " (udec (rsxvk:tc-decoded rsxvk:*texcache*))
         " full " (udec (rsxvk:tc-full rsxvk:*texcache*))
         ;; the RSX's own counts, which --no-gpu keeps too (the presenter's above stay 0)
         " rsx draws " (udec (isa.rsx:rsx-draws *gcm-rsx*)) " clears " (udec (isa.rsx:rsx-clears *gcm-rsx*))
         " transfers " (udec (isa.rsx:rsx-transfers *gcm-rsx*)) " blits " (udec (isa.rsx:rsx-blits *gcm-rsx*))
         " cpu frames " (udec (isa.rsx:rsx-cpu-frames *gcm-rsx*)))))

(defun machine-summary (real-us)
  "the run's summary lines"
  (declare (type u64 real-us))
  (lv2-stall-pending)
  (let ((virtual (clock-now)) (n (flips)))
    ;; what made the frames, from the RSX itself: with --no-gpu the presenter counts nothing
    (say 0 "run: instructions " (udec *run-total*) ", threads " (udec *thr-created*)
         ", flips " (udec n) ", draws " (udec (isa.rsx:rsx-draws *gcm-rsx*))
         ", clears " (udec (isa.rsx:rsx-clears *gcm-rsx*)) ", transfers " (udec (isa.rsx:rsx-transfers *gcm-rsx*))
         ", blits " (udec (isa.rsx:rsx-blits *gcm-rsx*)) ", frames the CPU wrote " (udec (isa.rsx:rsx-cpu-frames *gcm-rsx*)))
    (unless (= (isa.rsx:rsx-first-draw *gcm-rsx*) 0)
      (say 0 "run: first draw in frame " (udec (isa.rsx:rsx-first-draw *gcm-rsx*))))
    (unless (= (isa.rsx:rsx-first-content *gcm-rsx*) 0)
      (say 0 "run: first flip showing more than one colour: " (udec (isa.rsx:rsx-first-content *gcm-rsx*))))
    (say 0 "run: todo calls " (udec *run-todo*) ", unknown calls " (udec *run-unknown*))
    (if (sched:sched-host-mode-p)
        (say 1 "run: the guest's date and the PPU's time base (mftb) are the host's (host threads)")
        (say 1 "run: the guest's date and the PPU's time base (mftb) are the virtual clock's, from "
             "2026-01-01 00:00:00 UTC (the deterministic scheduler)"))
    (host-write-string "run: virtual ")
    (say-hundredths (ratio100 virtual 1000000))
    (host-write-string " s, real ")
    (say-hundredths (ratio100 real-us 1000000))
    (host-write-string " s; fps emulated ")
    (say-hundredths (ratio100 (* n 1000000) virtual))
    (host-write-string ", real ")
    (say-hundredths (ratio100 (* n 1000000) real-us))
    (host-write-string "; ")
    (host-write-udec (if (= real-us 0) 0 (floor *run-total* real-us)))
    (host-write-string " M instructions/s")
    (host-newline)
    (say 1 "run: blocks " (udec rec:*rec-blocks*) ", entered " (udec rec:*rec-entered*)
         ", native " (udec rec:*rec-native*) ", interpreted " (udec rec:*rec-fallback*)
         ", code cache full " (udec rec:*rec-resets*))
    (say 1 "run: instructions in blocks " (udec rec:*rec-ran*) ", native " (udec rec:*rec-ran-native*))
    (when (= *opt-profile* 1)
      (hle-write-calls (max 1 (floor *run-total* 1000000)))
      (sched-profile-report 50))))

(define-machine-entry)
