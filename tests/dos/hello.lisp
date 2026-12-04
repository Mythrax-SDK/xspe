;;;; hello.lisp - a program for the dos resolute: the console, the arguments, guest memory, the clock,
;;;; a host file, the guest file system, the exit status (tests/dos/tests.cmake, run in 86Box).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; It prints:
;;;;   - its first two arguments, one a line (the third names the host file)
;;;;   - an FNV-1a checksum (host-mem-hash) of 1 MiB of guest memory filled with (i * 7 + i / 256) mod 256
;;;;     at 0x00100000: pages the loader gives on the first touch
;;;;   - a byte at 0x3FFFF000, near the end of the window: zero, untouched before
;;;;   - the size and the checksum of the host file named by argument 2 (the data disk)
;;;;   - a file written in the guest file system (KITFS\HELLO.TXT) and read back
;;;;   - whether the real clock went forward
;;;; and exits with status 3.
(defpackage :dostest (:use :cl :core :lib :run))
(in-package :dostest)

;; the guest file system (as src/sys/ps3/lv2/hosts.lisp declares it; no reference here)
(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32 -1)
(defhost host-fs-close ((h u32)) s32 0)
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64 0)
(defhost host-fs-write ((h u32) (ea u32) (n u64)) s64 n)
(defhost host-fs-mkdir ((path u32) (len u32)) s32 0)

(defun put-arg (i ea)
  "argument I's bytes at EA -> its length, -1 when there is none"
  (declare (type u32 i ea))
  (let ((k 0))
    (declare (type u32 k))
    (loop
      (let ((c (host-arg-byte i k)))
        (declare (type s32 c))
        (when (= c -2) (return -1))
        (when (< c 0) (return k))
        (host-mem-write8 (+ ea k) (ldb (byte 8 0) c))
        (setq k (+ k 1))))))

(defun say (s v)
  (declare (type u64 v))
  (host-write-string s)
  (host-write-hex v 16)
  (host-newline))

(defmacro put-string (s ea)
  "the literal string S at EA -> its length"
  (let ((forms nil))
    (dotimes (i (length s))
      (push `(host-mem-write8 (+ ,ea ,i) ,(char-code (char s i))) forms))
    `(progn ,@(reverse forms) ,(length s))))

(define-entry main "main" ()
  (let ((t0 (host-real-usec)))
    (declare (type u64 t0))
    ;; the arguments
    (dotimes (i 2)
      (let ((n (put-arg i #x1000)))
        (declare (type s32 n))
        (when (>= n 0)
          (host-write-string "arg ")
          (host-write-dec i)
          (host-write-string " ")
          (host-write-bytes #x1000 n)
          (host-newline))))
    ;; guest memory
    (dotimes (i #x100000)
      (host-mem-write8 (+ #x100000 i) (ldb (byte 8 0) (+ (* i 7) (ash i -8)))))
    (say "mem " (host-mem-hash #x100000 #x100000))
    (say "top " (host-mem-read8 #x3FFFF000))
    ;; a host file: argument 2 names it
    (let ((n (put-arg 2 #x2000)))
      (declare (type s32 n))
      (when (> n 0)
        (let ((h (host-file-open #x2000 n)))
          (declare (type s32 h))
          (if (< h 0)
              (say "no file " 0)
              (let ((size (host-file-size h)))
                (declare (type s64 size))
                (say "file size " size)
                (say "file read " (host-file-read h 0 #x400000 #x100000))
                (say "file hash " (host-mem-hash #x400000 (min size #x100000)))
                (host-file-close h))))))
    ;; the guest file system
    (let ((d (put-string "/" #x3000)))
      (host-fs-mkdir #x3000 d))
    (let* ((p (put-string "/HELLO.TXT" #x3000))
           (w (host-fs-open #x3000 p #o1101)))
      (declare (type s32 w))
      (say "fs write " (host-fs-write w #x100000 5000))
      (host-fs-close w)
      (let ((r (host-fs-open #x3000 p 0)))
        (declare (type s32 r))
        (say "fs read " (host-fs-read r #x200000 8000))
        (host-fs-close r))
      (say "fs same " (if (= (host-mem-hash #x100000 5000) (host-mem-hash #x200000 5000)) 1 0)))
    (say "clock " (if (> (host-real-usec) t0) 1 0))
    (host-exit-status 3)))
