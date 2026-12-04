;;;; gif.lisp - tests of the GIF in the machine: PATH3's mask by GIF_MODE and by VIF1's MSKPATH3.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Through the registers the EE writes and VIF1's FIFO: a GIF channel
;;;; (DMA 2) started while PATH3 is masked waits, its packet not in the GS,
;;;; and runs when the mask goes (MSKPATH3's: once the write to VIF1's FIFO,
;;;; or VIF1's transfer, that carried it ends); GIF_STAT says the mask (M3R
;;;; bit 0, M3P bit 1) and, while the channel waits, its request (P3Q) and
;;;; the quadwords in the GIF's FIFO (FQC: what the channel has to send, up
;;;; to 16) [EEUM] "GIF_STAT", "MSKPATH3".

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun vif1-codes (a b c d)
  "four VIF codes into VIF1's FIFO, as the EE writes them"
  (io-write128 #x10005000 (logior a (ash b 32)) (logior c (ash d 32))))

(defun test1 () (aref (isa.gs:gsm-reg *gsm*) #x47))

(defun gif-packet (value)
  "at #x80000: a GIF tag (NLOOP 1, EOP, PACKED, one register A+D), then TEST_1 = VALUE"
  (ram-write64 #x80000 (logior 1 (ash 1 15) (ash 1 60))) (ram-write64 #x80008 #xE)
  (ram-write64 #x80010 value) (ram-write64 #x80018 #x47))

(defun gif-dma ()
  "the GIF channel from #x80000, two quadwords, normal mode -> its STR after the start"
  (io-write32 #x1000A010 #x80000) (io-write32 #x1000A020 2) (io-write32 #x1000A000 #x101)
  (ldb (byte 1 8) (io-read32 #x1000A000)))

(defun cis2 () (ldb (byte 1 2) (io-read32 #x1000E010)))

(defun gif-main ()
  (stage-reset)
  (isa.gs:gs-reset *gsm*)
  (io-write32 #x1000E000 1)                         ; D_CTRL: DMAE
  (check "GIF_STAT: nothing masked" (io-read32 #x10003020) 0)
  ;; VIF1's MSKPATH3 (#x06, bit 15 of its immediate)
  (vif1-codes #x06008000 0 0 0)
  (check "MSKPATH3 1: GIF_STAT's M3P" (io-read32 #x10003020) 2)
  (gif-packet #x5)
  (check "a GIF channel started while masked waits: STR" (gif-dma) 1)
  (check "its packet is not in the GS, its CIS clear" (list (test1) (cis2)) '(0 0))
  (check "GIF_STAT: M3P, P3Q, the FIFO holds its 2 quadwords" (io-read32 #x10003020) (logior 2 #x40 (ash 2 24)))
  (vif1-codes #x06000000 0 0 0)
  (check "MSKPATH3 0: GIF_STAT" (io-read32 #x10003020) 0)
  (check "the channel ran: STR clear, TEST_1, CIS" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2))
         '(0 5 1))
  (io-write32 #x1000E010 4)                         ; CIS 2 cleared
  ;; GIF_MODE's M3R
  (io-write32 #x10003010 1)
  (check "GIF_MODE M3R: GIF_STAT bit 0" (io-read32 #x10003020) 1)
  (gif-packet #x7)
  (check "masked by GIF_MODE: the channel waits" (list (gif-dma) (test1) (cis2)) '(1 5 0))
  (io-write32 #x10003010 0)
  (check "M3R gone: it ran" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2)) '(0 7 1))
  (io-write32 #x1000E010 4)
  ;; both masks: the channel waits for the last to go
  (io-write32 #x10003010 1)
  (vif1-codes #x06008000 0 0 0)
  (gif-packet #x9)
  (check "both masks: GIF_STAT, the channel waits" (list (io-read32 #x10003020) (gif-dma) (test1)) '(3 1 7))
  (io-write32 #x10003010 0)
  (check "M3R gone, M3P still on: still waits" (list (io-read32 #x10003020) (test1)) (list (logior 2 #x40 (ash 2 24)) 7))
  (vif1-codes #x06000000 0 0 0)
  (check "both gone: it ran" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2)) '(0 9 1))
  (io-write32 #x1000E010 4)
  ;; MSKPATH3 off in a VIF1 transfer: the GIF channel runs once it ends
  (vif1-codes #x06008000 0 0 0)
  (gif-packet #xB)
  (gif-dma)
  (ram-write64 #x81000 #x06000000) (ram-write64 #x81008 0)
  (io-write32 #x10009010 #x81000) (io-write32 #x10009020 1) (io-write32 #x10009000 #x101)
  (check "MSKPATH3 0 in VIF1's transfer: both channels ran" (list (ldb (byte 1 8) (io-read32 #x10009000))
                                                                  (ldb (byte 1 8) (io-read32 #x1000A000)) (test1) (cis2))
         '(0 0 11 1))
  ;; chains: the FIFO's count follows the tags, up to 16
  (io-write32 #x1000E010 4)
  (vif1-codes #x06008000 0 0 0)
  (ram-write64 #x82000 (logior 3 (ash 1 28))) (ram-write64 #x82008 0)       ; cnt, 3 quadwords
  (dotimes (i 6) (ram-write64 (+ #x82010 (* 8 i)) 0))
  (ram-write64 #x82040 (logior 0 (ash 2 28) (ash #x83000 32))) (ram-write64 #x82048 0) ; next #x83000
  (ram-write64 #x83000 (logior 2 (ash 7 28))) (ram-write64 #x83008 0)       ; end, 2 quadwords
  (dotimes (i 4) (ram-write64 (+ #x83010 (* 8 i)) 0))
  (io-write32 #x1000A030 #x82000) (io-write32 #x1000A020 0) (io-write32 #x1000A000 #x105)
  (check "a chain of cnt 3, next, end 2: FQC 5" (ldb (byte 5 24) (io-read32 #x10003020)) 5)
  (vif1-codes #x06000000 0 0 0)
  (check "the chain ran" (list (ldb (byte 1 8) (io-read32 #x1000A000)) (cis2)) '(0 1))
  (io-write32 #x1000E010 4)
  (vif1-codes #x06008000 0 0 0)
  (ram-write64 #x82000 (logior 40 (ash 0 28) (ash #x84000 32))) (ram-write64 #x82008 0) ; refe, 40 quadwords
  (io-write32 #x1000A030 #x82000) (io-write32 #x1000A020 0) (io-write32 #x1000A000 #x105)
  (check "refe of 40: FQC 16, the FIFO full" (ldb (byte 5 24) (io-read32 #x10003020)) 16)
  (vif1-codes #x06000000 0 0 0)
  (check "it ran" (ldb (byte 1 8) (io-read32 #x1000A000)) 0)
  ;; VIF0 has no MSKPATH3
  (io-write128 #x10004000 #x06008000 0)
  (check "VIF0's code #x06 masks nothing" (io-read32 #x10003020) 0)
  nil)

(gif-main)
