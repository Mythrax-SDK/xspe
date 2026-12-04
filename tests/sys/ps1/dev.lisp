;;;; dev.lisp - the PS1's devices on hand-made cases: interrupts, timers, DMA, the CD-ROM, SIO, the SPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case drives a device through its ports (the bus functions the CPU
;;;; uses) and the machine's clock, and prints what [PSXSPX] says should be
;;;; there; tests/golden/ps1_dev.out holds the output.

(in-package :sys.ps1)

(defun say-hex (what v)
  "WHAT and V (a number or a list of them) in hexadecimal"
  (format t "~A:~{ ~X~}~%" what (if (listp v) v (list v))))

(defun advance (cycles)
  "the machine's clock CYCLES on, its events run"
  (setq *now* (+ *now* cycles))
  (run-events))

(defun dev-main ()
  (ps1-reset)
  (setf (aref (mips-cop0 *cpu*) 12) #x40000401)
  ;; ---- the interrupt controller: I_STAT and I_MASK drive Cause.IP2
  (irq-raise +irq-vblank+)
  (say-hex "I_STAT after IRQ0, Cause.IP2 masked" (list *i-stat* (bit-at (aref (mips-cop0 *cpu*) 13) 10)))
  (mips-bus-write32 #x1F801074 1)
  (say-hex "I_MASK 1: Cause.IP2" (bit-at (aref (mips-cop0 *cpu*) 13) 10))
  (mips-bus-write32 #x1F801070 #xFFFFFFFE)
  (say-hex "acknowledged: I_STAT, Cause.IP2" (list *i-stat* (bit-at (aref (mips-cop0 *cpu*) 13) 10)))
  ;; ---- timer 2, system clock, IRQ at target 100, repeat, reset at target
  (mips-bus-write32 #x1F801128 100)
  (mips-bus-write32 #x1F801124 #x58)            ; ZRET, IRQ on target, repeat
  (advance 60)
  (say-hex "timer 2 after 60 cycles" (mips-bus-read32 #x1F801120))
  (advance 50)
  (say-hex "after 110: count (110 - 101), IRQ6, mode bits 10-12" (list (mips-bus-read32 #x1F801120)
                                                                         (bit-at *i-stat* 6)
                                                                         (bit-field (mips-bus-read32 #x1F801124) 10 3)))
  (say-hex "mode read again: bit 11 cleared by the read" (bit-field (mips-bus-read32 #x1F801124) 10 3))
  (mips-bus-write32 #x1F801124 #x200)           ; system clock / 8, free running
  (advance 800)
  (say-hex "timer 2 / 8 after 800 cycles" (mips-bus-read32 #x1F801120))
  ;; ---- DMA6 (OTC): 8 entries ending at 1000h, the last the end marker
  (mips-bus-write32 #x1F8010F0 #x08000000)
  (mips-bus-write32 #x1F8010F4 #x00C00000)      ; channel 6's IRQ, master enable
  (mips-bus-write32 #x1F8010E0 #x80001000)
  (mips-bus-write32 #x1F8010E4 8)
  (mips-bus-write32 #x1F8010E8 #x11000002)
  (say-hex "OTC at 1000h, FFCh, FE4h" (list (ram-read32 #x1000) (ram-read32 #xFFC) (ram-read32 #xFE4)))
  (say-hex "CHCR.24 after the start: a burst is complete" (bit-at (mips-bus-read32 #x1F8010E8) 24))
  (advance 100)
  (say-hex "CHCR after; DICR flag 30 and 31; IRQ3" (list (bit-at (mips-bus-read32 #x1F8010E8) 24)
                                                         (bit-field (mips-bus-read32 #x1F8010F4) 30 2) (bit-at *i-stat* 3)))
  ;; ---- narrower stores to the DMA ports ([PSXSPX] "Unpredictable Things"): a byte or a halfword stored to DICR is
  ;; a full write of the word, the value in its lane (libcd turns a channel's interrupt off by storing DICR's byte
  ;; 2); a channel's LEN takes just the bytes stored
  (mips-bus-write32 #x1F8010F4 #x7F000000)      ; the flags cleared
  (mips-bus-write32 #x1F801070 #xFFFFFFF7)      ; IRQ3 acknowledged
  (bus-store8 #x1F8010F6 #x80)                     ; byte 2: the master enable alone, channel 6 off
  (say-hex "DICR after a byte store of 80h to its byte 2" (mips-bus-read32 #x1F8010F4))
  (mips-bus-write32 #x1F8010E0 #x80001000)
  (mips-bus-write32 #x1F8010E4 8)
  (mips-bus-write32 #x1F8010E8 #x11000002)
  (advance 100)
  (say-hex "OTC again with channel 6 off: CHCR, DICR flag 30 and 31, IRQ3"
           (list (bit-at (mips-bus-read32 #x1F8010E8) 24) (bit-field (mips-bus-read32 #x1F8010F4) 30 2) (bit-at *i-stat* 3)))
  (bus-store16 #x1F8010F6 #x00C0)                  ; the upper half: channel 6 and the master enable again
  (say-hex "DICR after a halfword store of C0h to its upper half" (mips-bus-read32 #x1F8010F4))
  (mips-bus-write32 #x1F8010E4 #x12345678)
  (bus-store8 #x1F8010E5 #xAB)
  (bus-store16 #x1F8010E6 #xCDEF)
  (say-hex "LEN 12345678h after a byte ABh at its byte 1 and a halfword CDEFh at its upper half" (mips-bus-read32 #x1F8010E4))
  ;; ---- the CD-ROM controller without a disc: GetStat answers, Setloc fails (INT5 80h)
  (bus-store8 #x1F801800 1)
  (bus-store8 #x1F801802 #x1F)             ; HINTMSK
  (bus-store8 #x1F801800 0)
  (bus-store8 #x1F801801 1)                ; GetStat
  (say-hex "HSTS while busy (bit 7)" (bit-at (mips-bus-read8 #x1F801800) 7))
  (advance 60000)
  (bus-store8 #x1F801800 1)
  (say-hex "HINTSTS INT3, IRQ2" (list (logand (mips-bus-read8 #x1F801803) 7) (bit-at *i-stat* 2)))
  (say-hex "response stat (no motor)" (mips-bus-read8 #x1F801801))
  (bus-store8 #x1F801803 7)                ; acknowledge
  (bus-store8 #x1F801800 0)
  (bus-store8 #x1F801802 0) (bus-store8 #x1F801802 2) (bus-store8 #x1F801802 0)
  (bus-store8 #x1F801801 2)                ; Setloc 00:02:00
  (advance 60000)
  (bus-store8 #x1F801800 1)
  (say-hex "Setloc without a disc: INT5, stat, error" (list (logand (mips-bus-read8 #x1F801803) 7)
                                                            (mips-bus-read8 #x1F801801) (mips-bus-read8 #x1F801801)))
  (bus-store8 #x1F801803 7)
  ;; ---- SIO0: the pad's sequence 01h 42h 00h 00h 00h -> FFh 41h 5Ah switches
  (bus-store16 #x1F80104A #x40)            ; reset
  (bus-store16 #x1F80104E #x88)
  (bus-store16 #x1F80104A #x1003)          ; TX enable, DTR (port 1), DSR IRQ
  (let ((answers 0))
    (dolist (b '(1 #x42 0 0 0))
      (bus-store8 #x1F801040 b)
      (advance 2000)
      (setq answers (logior (ash answers 8) (mips-bus-read8 #x1F801040))))
    (say-hex "pad answers (nothing pressed: switches FFFFh)" answers))
  (say-hex "SIO IRQ7 raised by the acknowledgements, SR.9" (list (bit-at *i-stat* 7) (bit-at (mips-bus-read16 #x1F801044) 9)))
;; ---- a memory card in slot 1 (blank): read frame 0 ("MC"), write frame 5, read it back
  (card-open 0)
  (flet ((xfer (bytes)
           (let ((out nil))
             (bus-store16 #x1F80104A 0)            ; deselected: a new sequence
             (bus-store16 #x1F80104A #x1003)
             (dolist (b bytes)
               (bus-store8 #x1F801040 b)
               (advance 2000)
               (push (mips-bus-read8 #x1F801040) out))
             (bus-store16 #x1F80104A 0)
             (nreverse out))))
    (let ((r (xfer (append '(#x81 #x52 0 0 0 0 0 0 0 0) (make-list 130 :initial-element 0)))))
      (say-hex "card read frame 0: FLAG ID1 ID2, ack, the data's first bytes, end byte"
               (list (nth 1 r) (nth 2 r) (nth 3 r) (nth 6 r) (nth 7 r) (nth 10 r) (nth 11 r) (nth 139 r))))
    (let* ((data (loop for i below 128 collect (logand (* i 7) #xFF)))
           (chk (reduce #'logxor data :initial-value (logxor 0 5)))
           (r (xfer (append (list #x81 #x57 0 0 0 5) data (list chk 0 0 0)))))
      (say-hex "card write frame 5: ack, end byte (47h good)" (list (nth 135 r) (nth 136 r) (nth 137 r))))
    (let ((r (xfer (append '(#x81 #x52 0 0 0 5 0 0 0 0) (make-list 130 :initial-element 0)))))
      (say-hex "read back frame 5: FLAG (no longer new), data 1 2, checksum" (list (nth 1 r) (nth 11 r) (nth 12 r) (nth 138 r)))))
  ;; ---- the SPU: an ADPCM block written by the FIFO, keyed on
  (bus-store16 #x1F801DAC 4)
  (bus-store16 #x1F801DAA #xC000)          ; on, unmuted, transfers stopped
  (bus-store16 #x1F801DA6 #x200)           ; byte 1000h
  ;; a block: shift 0 filter 0, loop end + repeat (flags 3), samples 7 -8 alternating
  (bus-store16 #x1F801DA8 #x0300)
  (dotimes (k 7) (bus-store16 #x1F801DA8 #x8787))
  (say-hex "SPU RAM at 1000h" (list (aref *spu-ram* #x1000) (aref *spu-ram* #x1001) (aref *spu-ram* #x1002)))
  (bus-store16 #x1F801C06 #x200)           ; voice 0 start 1000h
  (bus-store16 #x1F801C04 #x1000)          ; 44100 Hz
  (bus-store16 #x1F801C08 #x0000)          ; attack linear, fastest
  (bus-store16 #x1F801C0A #x0000)
  (bus-store16 #x1F801C00 #x3FFF)
  (bus-store16 #x1F801C02 #x3FFF)
  (bus-store16 #x1F801D88 1)               ; key on
  (advance (* 768 40))
  (say-hex "voice 0's ENVX after 40 samples, ENDX" (list (mips-bus-read16 #x1F801C0C) (mips-bus-read16 #x1F801D9C)))
  (say-hex "decoded samples 0 1 (7 << 12, -8 << 12)" (list (logand (aref *v-buf* 3) #xFFFF) (logand (aref *v-buf* 4) #xFFFF)))
  ;; ---- reverb: voice 0 into a work area at 40000h, written with ATTR.7
  (bus-store16 #x1F801DA2 #x8000)          ; ESA 40000h
  (dolist (rv '((#x1DD4 #x100) (#x1DD6 #x200) (#x1DE4 #x300) (#x1DE6 #x400) (#x1DD8 #x80) (#x1DDA #x180)
                (#x1DC4 #x4000) (#x1DC6 #x4000) (#x1DFC #x7FFF) (#x1DFE #x7FFF) (#x1D84 #x7FFF) (#x1D86 #x7FFF)))
    (bus-store16 (+ #x1F800000 (first rv)) (second rv)))
  (bus-store16 #x1F801D98 1)               ; EON voice 0
  (bus-store16 #x1F801DAA #xC080)          ; reverb master enable
  (bus-store16 #x1F801D88 1)
  (advance (* 768 3000))
  (let ((n 0))
    (loop for a from #x40000 below #x80000 do (unless (= (aref *spu-ram* a) 0) (setq n (+ n 1))))
    (say-hex "reverb: work area bytes written (non-zero), output non-zero" (list (if (> n 100) 1 0)
                                                                                 (if (/= *rv-outl* 0) 1 0))))
  nil)

(dev-main)
