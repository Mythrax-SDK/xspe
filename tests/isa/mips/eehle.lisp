;;;; eehle.lisp - the build of the R5900's HLE tests: the hle switch on.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after core and before the MIPS files (tests/isa/mips/tests.cmake):
;;;; what cmake/switch.cmake writes for a PS2 in hle mode, without the
;;;; machine's bus (the tests use the flat memory), so that every
;;;; (build-case (:hle ...) ...) of the description takes its HLE side. The
;;;; tests without it load no build model: every switch off, the LLE side.

(in-package :core)

(defmodel build :family build :role :build :machine :ps2 :mode :hle :features (:hle :interp))
