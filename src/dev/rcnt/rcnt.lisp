;;;; rcnt.lisp - root counters: the PS1's three and the IOP's six, a bank each machine instantiates.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "Timers", [PS2TEK] "IOP Timers": counters of 16 or 32 bits with
;;;; a COUNT, a MODE and a TARGET each. A counter reaching TARGET sets
;;;; MODE.11 and, with MODE.3 (zero return), restarts at 0 after it
;;;; ("increments up to (including) the selected target value", TARGET + 1
;;;; counts a period); reaching its top (FFFFh, FFFFFFFFh) sets MODE.12 and
;;;; wraps. Either raises the counter's interrupt when enabled (MODE.4,
;;;; MODE.5): once (MODE.6 clear) until MODE is written again, or each time;
;;;; as a pulse, or with MODE.7 toggling MODE.10, the interrupt coming when it
;;;; falls (so every second time). Writing MODE sets the count to 0 and
;;;; MODE.10 and rearms a one shot; reading it clears MODE.11-12; writing
;;;; COUNT or TARGET sets it.
;;;;
;;;; The gates (MODE.0, modes MODE.1-2): a counter with no gate signal stops in
;;;; modes 0 and 3 ("Stop counter at current value"); one gated by the vblank
;;;; restarts at 0 at each one in mode 1; their other modes, and those of one
;;;; gated by the hblank, run free (approximate).
;;;;
;;;; A machine makes a bank (MAKE-RCNT) and gives each counter its width (its
;;;; top), the MODE bits a write keeps (a prescale's too) and its gate
;;;; (RCNT-SETUP). The clocks and the events stay the machine's: it brings a
;;;; counter up to its clock with the counts its source made (RCNT-SYNC, NUM
;;;; counts every DEN of the machine's cycles; RCNT-ADVANCE for counts it
;;;; ticks itself, as the PS1's hblanks), asks the counts to the next
;;;; interrupt (RCNT-TO-EVENT, the top's at the wrap), and raises the
;;;; interrupts of the counters RCNT-TAKE-FIRED names. The counters are not
;;;; stepped: each keeps the cycle it was brought up to.

(in-package :dev.rcnt)

(defconstant +rcnt-never+ #xFFFFFFFFFFFFFFFF)
(defconstant +rcnt-gate-none+ 0)
(defconstant +rcnt-gate-hblank+ 1)
(defconstant +rcnt-gate-vblank+ 2)

(defstruct (rcnt (:conc-name rcnt-))
  (top (make-array 6 :element-type '(unsigned-byte 32) :initial-element #xFFFF) :type (simple-array (unsigned-byte 32) (6)))
  (wmask (make-array 6 :element-type '(unsigned-byte 32) :initial-element #x3FF) :type (simple-array (unsigned-byte 32) (6)))
  (gate (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (6)))
  (count (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (6)))
  (mode (make-array 6 :element-type '(unsigned-byte 32) :initial-element #x400) :type (simple-array (unsigned-byte 32) (6)))
  (target (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (6)))
  (done (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (6)))
  (last (make-array 6 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (6)))
  (frac (make-array 6 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (6)))
  (fired 0 :type (unsigned-byte 32)))      ; the counters whose interrupt came, a bit each

(defun rcnt-setup (b i top wmask gate)
  "counter I of bank B: its top (#xFFFF or #xFFFFFFFF), the MODE bits a write keeps, its gate"
  (declare (type rcnt b) (type (unsigned-byte 32) i top wmask gate))
  (setf (aref (rcnt-top b) i) top (aref (rcnt-wmask b) i) wmask (aref (rcnt-gate b) i) gate)
  nil)

(defun rcnt-paused-p (b i)
  "counter I has no gate signal and its gate is on in mode 0 or 3: stopped"
  (declare (type rcnt b) (type (unsigned-byte 32) i))
  (let ((m (aref (rcnt-mode b) i)))
    (and (= (aref (rcnt-gate b) i) +rcnt-gate-none+) (logbitp 0 m)
         (let ((s (bit-field m 1 2))) (or (= s 0) (= s 3))))))

(defun rcnt-irq (b i)
  "counter I's interrupt condition happened"
  (declare (type rcnt b) (type (unsigned-byte 32) i))
  (let ((m (aref (rcnt-mode b) i)))
    (unless (and (not (logbitp 6 m)) (= (aref (rcnt-done b) i) 1))
      (setf (aref (rcnt-done b) i) 1)
      (if (logbitp 7 m)
          ;; toggle: MODE.10 inverts; the interrupt comes when it falls
          (progn
            (setf (aref (rcnt-mode b) i) (logxor m #x400))
            (unless (logbitp 10 (aref (rcnt-mode b) i))
              (setf (rcnt-fired b) (logior (rcnt-fired b) (ash 1 i)))))
          (setf (rcnt-fired b) (logior (rcnt-fired b) (ash 1 i))))))
  nil)

(defun rcnt-reach-target (b i)
  "the next count at counter I's target past its count, on the count's line unwrapped"
  (declare (type rcnt b) (type (unsigned-byte 32) i))
  (let ((c (aref (rcnt-count b) i)) (tg (aref (rcnt-target b) i)))
    (cond ((< c tg) tg)
          ((and (logbitp 3 (aref (rcnt-mode b) i)) (= c tg)) (+ tg tg 1))  ; from 0 after the reset
          (t (+ tg (aref (rcnt-top b) i) 1)))))                           ; after the wrap

(defun rcnt-reach-top (b i)
  "the next count at counter I's top past its count, or never: a zero-return count up to its target never gets
   there (one whose target is the top restarts there, which the PS1's counters did not take for reaching it)"
  (declare (type rcnt b) (type (unsigned-byte 32) i))
  (let ((c (aref (rcnt-count b) i)) (tg (aref (rcnt-target b) i)) (top (aref (rcnt-top b) i)))
    (cond ((and (logbitp 3 (aref (rcnt-mode b) i)) (<= c tg)) +rcnt-never+)
          ((< c top) top)
          (t (+ top top 1)))))

(defun rcnt-advance (b i n)
  "N counts of counter I"
  (declare (type rcnt b) (type (unsigned-byte 32) i) (type (unsigned-byte 64) n))
  (unless (or (= n 0) (rcnt-paused-p b i))
    (let* ((m (aref (rcnt-mode b) i)) (c (aref (rcnt-count b) i)) (tg (aref (rcnt-target b) i))
           (top (aref (rcnt-top b) i)) (zret (logbitp 3 m)) (end (+ c n))
           (rc (rcnt-reach-target b i)) (ro (rcnt-reach-top b i)))
      (declare (type (unsigned-byte 64) end rc ro))
      (when (>= end rc)
        (setf (aref (rcnt-mode b) i) (logior (aref (rcnt-mode b) i) #x800))
        (when (logbitp 4 m) (rcnt-irq b i)))
      (when (>= end ro)
        (setf (aref (rcnt-mode b) i) (logior (aref (rcnt-mode b) i) #x1000))
        (when (logbitp 5 m) (rcnt-irq b i)))
      (setf (aref (rcnt-count b) i)
            (cond ((and zret (<= c tg)) (mod end (+ tg 1)))
                  ((and zret (>= end rc)) (mod (- end top 1) (+ tg 1)))  ; wrapped, then from 0 to the target
                  (t (logand end top))))))
  nil)

(defun rcnt-sync (b i now num den)
  "counter I brought up to the machine's cycle NOW: its source made NUM counts every DEN cycles (NUM 0: none, a
   source the machine ticks itself)"
  (declare (type rcnt b) (type (unsigned-byte 32) i num den) (type (unsigned-byte 64) now))
  (let ((dt (- now (aref (rcnt-last b) i))))
    (declare (type (unsigned-byte 64) dt))
    (setf (aref (rcnt-last b) i) now)
    (unless (= num 0)
      (let ((f (+ (aref (rcnt-frac b) i) (* dt num))))
        (declare (type (unsigned-byte 64) f))
        (setf (aref (rcnt-frac b) i) (mod f den))
        (rcnt-advance b i (floor f den)))))
  nil)

(defun rcnt-to-event (b i)
  "the counts until counter I's next interrupt, its count just brought up to the clock: the target's, or the top's
   at the wrap; never with none enabled, a one shot spent or the counter stopped"
  (declare (type rcnt b) (type (unsigned-byte 32) i))
  (let* ((m (aref (rcnt-mode b) i)) (c (aref (rcnt-count b) i)) (ro (rcnt-reach-top b i))
         (to-cmp (if (logbitp 4 m) (- (rcnt-reach-target b i) c) +rcnt-never+))
         (to-top (if (and (logbitp 5 m) (/= ro +rcnt-never+)) (- (+ (aref (rcnt-top b) i) 1) c) +rcnt-never+)))
    (declare (type (unsigned-byte 64) ro to-cmp to-top))
    (if (or (rcnt-paused-p b i) (and (not (logbitp 6 m)) (= (aref (rcnt-done b) i) 1)))
        +rcnt-never+
        (min to-cmp to-top))))

(defun rcnt-take-fired (b)
  "the counters whose interrupt came since the last call, a bit each"
  (declare (type rcnt b))
  (let ((f (rcnt-fired b)))
    (setf (rcnt-fired b) 0)
    f))

(defun rcnt-reg-read (b i r)
  "counter I's register R (0 COUNT, 4 MODE, 8 TARGET), the counter brought up to its clock first"
  (declare (type rcnt b) (type (unsigned-byte 32) i r))
  (case r
    (0 (aref (rcnt-count b) i))
    (4 (let ((m (aref (rcnt-mode b) i)))
         (setf (aref (rcnt-mode b) i) (logand m (lognot #x1800)))
         m))
    (8 (aref (rcnt-target b) i))
    (t 0)))

(defun rcnt-reg-write (b i r v)
  "counter I's register R written with V, the counter brought up to its clock first"
  (declare (type rcnt b) (type (unsigned-byte 32) i r v))
  (case r
    (0 (setf (aref (rcnt-count b) i) (logand v (aref (rcnt-top b) i))))
    (4 (setf (aref (rcnt-mode b) i) (logior (logand v (aref (rcnt-wmask b) i)) #x400)
             (aref (rcnt-count b) i) 0 (aref (rcnt-done b) i) 0 (aref (rcnt-frac b) i) 0))
    (8 (setf (aref (rcnt-target b) i) (logand v (aref (rcnt-top b) i)))))
  nil)

(defun rcnt-vblank-resets-p (b i)
  "counter I, gated by the vblank, its gate on in mode 1: it restarts at 0 at the vblank's start"
  (declare (type rcnt b) (type (unsigned-byte 32) i))
  (let ((m (aref (rcnt-mode b) i)))
    (and (= (aref (rcnt-gate b) i) +rcnt-gate-vblank+) (logbitp 0 m) (= (bit-field m 1 2) 1))))
