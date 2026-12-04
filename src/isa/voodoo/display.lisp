;;;; display.lisp - the card as a display: its video set-up, a picture through the LFB, the swap.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine with no GPU of its own to match (the N64's VI picture, a frame drawn in guest
;;;; memory) shows its picture on the card: the card's video is set up for 640 x 480 at 60 Hz,
;;;; 16 bits a pixel, two colour buffers and a depth buffer, and it drives the monitor. Each
;;;; picture goes into the back buffer through the linear frame buffer (LFB) window, then a
;;;; swap shows it. The steps are the order of [OPTN64] core/dos/voodoo.s (voodoo_init,
;;;; vd_copyimg, vd_swap); the fields are [SST1] 5 and [V2SPEC] 5 (fields.lisp):
;;;;
;;;;   1. reset: fbiInit1's video timing reset, fbiInit0's graphics and FIFO resets, idle,
;;;;      the resets off, idle ([V2SPEC] 5.52, 5.53)
;;;;   2. timing: hSync, vSync, backPorch, videoDimensions ([V2SPEC] 5.44-5.47), the values
;;;;      of [OPTN64] for 640 x 480 at 60 Hz
;;;;   3. the dot clock: the DAC's PLL 0 through dacData (index 4 then the PLL's M and N
;;;;      words at index 5), as [OPTN64] writes them for the ICS5342-type DAC that [86BOX]
;;;;      models. The DAC is a part of the board, not of the Voodoo: another board's DAC
;;;;      needs other writes (a gap, named here: no board's DAC is described)
;;;;   4. the tiles across (640 / 32 = 20: fbiInit1 bits 7:4 and 24, fbiInit6 bit 30 on the
;;;;      Voodoo2) with the video reset off; the buffers 150 pages of 4 KiB apart (fbiInit2)
;;;;   5. a straight gamma ramp in the 33 entries of the CLUT (clutData)
;;;;   6. VGA pass-through: fbiInit0 bit 0, the card drives the monitor
;;;;   7. both colour buffers black and the depth buffer far, by fastfillCMD
;;;;
;;;; Every write and read goes through VD-OUT and VD-IN: to the card when VD-CARD-OPEN
;;;; (host.lisp) found one, else to the reference Voodoo *VD-REF* (state.lisp, raster.lisp),
;;;; which takes the same writes. So a build with no card (and a test on any host) runs the
;;;; same steps and shows the same picture in the reference's frame buffer. The reference is
;;;; never busy: its status reads an empty FIFO and an idle engine.
;;;;
;;;; The interface (for a machine's presenter, and for the drawing that the card does for a
;;;; guest GPU):
;;;;
;;;;   (vd-display-open)          -> 1 the card, 0 the reference; the set-up above
;;;;   (vd-display-begin w h)     -> the scale (1, or 2 when W x H fits twice): LFB writes to
;;;;                                 the back buffer in RGB 565
;;;;   (vd-display-put2 x y c0 c1) two 565 pixels at (X, Y) and (X + 1, Y) of the picture, X
;;;;                                 even, scaled to the screen
;;;;   (vd-display-swap)          the back buffer shown (swapbufferCMD, no wait for the
;;;;                                 vertical retrace)
;;;;   (vd-display-close)         VGA pass-through off: the VGA card has the monitor again
;;;;
;;;; A guest GPU's drawing on the card draws into the back buffer after VD-DISPLAY-OPEN and
;;;; calls VD-DISPLAY-SWAP; it does not set up the video again.

(in-package :isa.voodoo)

(defconstant +vd-screen-w+ 640)
(defconstant +vd-screen-h+ 480)
;; the buffers' distance in 4 KiB pages: 640 x 480 pixels of 2 bytes ([V2SPEC] 5.54: "150 for 640x480")
(defconstant +vd-screen-pages+ 150)
;; BAR0's windows ([SST1] 4): registers, the LFB, texture memory
(defconstant +vd-lfb-base+ #x400000)
(defconstant +vd-tex-base+ #x800000)

(declaim (type u8 *vd-card*))
(defparameter *vd-card* 0)
(declaim (type vd *vd-ref*))
(defvar *vd-ref* (make-vd))
(declaim (type u32 *vd-scale*))
(defparameter *vd-scale* 1)

(defmacro vd-reg-at (name) `(vd-reg-address ,name))

(defun vd-out (offset v)
  "a 32-bit write at OFFSET of BAR0: to the card, or else to the reference. A 16-bit LFB format
   takes two pixels a word, the low half at the lower address ([SST1] 5.20: X in address bits
   10:1, Y in bits 20:11)"
  (declare (type u32 offset v))
  (if (= *vd-card* 1)
      (host-vd-write32 offset v)
      (cond ((< offset +vd-lfb-base+) (vd-write *vd-ref* offset v))
            ((< offset +vd-tex-base+)
             (let ((x (ldb (byte 10 1) offset)) (y (ldb (byte 10 11) offset)))
               (vd-lfb-write16 *vd-ref* x y (ldb (byte 16 0) v))
               (vd-lfb-write16 *vd-ref* (+ x 1) y (ldb (byte 16 16) v))))
            (t (vd-tex-write *vd-ref* offset v))))
  nil)

(defun vd-in (offset)
  "a 32-bit read of a register at OFFSET: from the card, or else the reference's: its status
   is an empty PCI FIFO (#x3F) and memory FIFO (#xFFFF), no vertical retrace, idle, and the
   buffer it shows ([V2SPEC] 5.1); another register reads as last written"
  (declare (type u32 offset))
  (cond ((= *vd-card* 1) (host-vd-read32 offset))
        ((= offset (vd-reg-at "status"))
         (logior #x3F (ash 1 6) (ash (vd-front *vd-ref*) 10) (ash #xFFFF 12)))
        (t (aref (vd-reg *vd-ref*) (ldb (byte 8 2) offset)))))

(defun vd-fifo-wait (n)
  "until the PCI FIFO has N free entries (N below 64: [V2SPEC] 5.1, bits 5:0)"
  (declare (type u32 n))
  (loop while (< (ldb (byte 6 0) (vd-in (vd-reg-at "status"))) n))
  nil)

(defun vd-idle ()
  "until the card is idle: a nopCMD, then the busy bit ([V2SPEC] 5.1 bit 9) clear in two reads
   in a row, as [OPTN64] waits"
  (vd-out (vd-reg-at "nopCMD") 0)
  (let ((clear 0))
    (declare (type u32 clear))
    (loop while (< clear 2)
          do (setq clear (if (logbitp 9 (vd-in (vd-reg-at "status"))) 0 (+ clear 1)))))
  nil)

(defun vd-modify (offset clear set)
  "the register at OFFSET read, the bits CLEAR off and SET on, written back"
  (declare (type u32 offset clear set))
  (vd-out offset (logior (logand (vd-in offset) (logxor clear #xFFFFFFFF)) set)))

(defun vd-video-setup ()
  "steps 1 to 6 of the header: reset, 640 x 480 timing, the dot clock, tiles, buffers, gamma,
   VGA pass-through"
  ;; 1. reset ([V2SPEC] 5.52 bits 1, 2; 5.53 bit 8)
  (vd-modify (vd-reg-at "fbiInit1") 0 (vd-set-field fbiInit1 video-reset 0 1))
  (vd-modify (vd-reg-at "fbiInit0") 0 6)
  (vd-idle)
  (vd-modify (vd-reg-at "fbiInit0") 7 0)
  (vd-idle)
  ;; 2. timing ([OPTN64]: sync 96 then 704, 2 then 523 lines; back porch 48 and 33)
  (vd-out (vd-reg-at "hSync") (logior 96 (ash 704 16)))
  (vd-out (vd-reg-at "vSync") (logior 2 (ash 523 16)))
  (vd-out (vd-reg-at "backPorch") (logior 48 (ash 33 16)))
  (vd-out (vd-reg-at "videoDimensions") (logior (- +vd-screen-w+ 1) (ash +vd-screen-h+ 16)))
  ;; 3. PLL 0 of the DAC: 14.318 MHz * 55 / 16 / 2 ([OPTN64])
  (vd-out (vd-reg-at "dacData") (ash 4 8))
  (vd-out (vd-reg-at "dacData") (logior (ash 5 8) #x35))
  (vd-out (vd-reg-at "dacData") (logior (ash 5 8) #x2E))
  ;; 4. tiles of 32 pixels across, the video reset off; the buffers' distance
  (let* ((n (floor +vd-screen-w+ 32))
         (i1 (vd-set-field fbiInit1 tiles (vd-in (vd-reg-at "fbiInit1")) (ldb (byte 4 1) n))))
    (declare (type u32 n i1))
    (with-model (voodoo)
      (feature-case
        (:setup (setq i1 (vd-set-field fbiInit1 tiles-5 i1 (ldb (byte 1 5) n)))
                (vd-out (vd-reg-at "fbiInit6")
                        (vd-set-field fbiInit6 tiles-0 (vd-in (vd-reg-at "fbiInit6")) (ldb (byte 1 0) n))))
        (t nil)))
    (vd-out (vd-reg-at "fbiInit1") (vd-set-field fbiInit1 video-reset i1 0)))
  (vd-out (vd-reg-at "fbiInit2")
          (vd-set-field fbiInit2 buffer-offset (vd-in (vd-reg-at "fbiInit2")) +vd-screen-pages+))
  ;; 5. gamma: entry i is i * 8, at most 255, for red, green and blue
  (dotimes (i 33)
    (let ((v (min 255 (* i 8))))
      (vd-out (vd-reg-at "clutData") (logior (ash i 24) (* v #x010101)))))
  ;; 6. the card drives the monitor
  (vd-modify (vd-reg-at "fbiInit0") 0 1)
  (vd-idle)
  nil)

(defun vd-display-clear ()
  "step 7: both colour buffers black, the depth buffer at its far value"
  (vd-fifo-wait 8)
  (vd-out (vd-reg-at "clipLeftRight") +vd-screen-w+)
  (vd-out (vd-reg-at "clipLowYHighY") +vd-screen-h+)
  (vd-out (vd-reg-at "color1") 0)
  (vd-out (vd-reg-at "zaColor") #xFFFF)
  (let ((m (vd-set-field fbzMode aux-write (vd-set-field fbzMode rgb-write 0 1) 1)))
    (declare (type u32 m))
    (vd-out (vd-reg-at "fbzMode") m)
    (vd-out (vd-reg-at "fastfillCMD") 0)
    (vd-out (vd-reg-at "fbzMode") (vd-set-field fbzMode draw-buffer m 1))
    (vd-out (vd-reg-at "fastfillCMD") 0))
  (vd-out (vd-reg-at "lfbMode") 0)
  (vd-idle)
  nil)

(defun vd-display-open ()
  "the card if there is one (else the reference), set up as the display: 1 the card, 0 the
   reference"
  (setq *vd-card* (if (= (vd-card-open) 1) 1 0))
  (when (= *vd-card* 0) (vd-reset *vd-ref*))
  (vd-video-setup)
  (vd-display-clear)
  *vd-card*)

(defun vd-display-begin (w h)
  "a picture of W x H to come: LFB writes in RGB 565 ([SST1] 5.20 format 0) to the back
   buffer; the scale, 2 when the picture fits the screen twice, else 1"
  (declare (type u32 w h))
  (setq *vd-scale* (if (and (<= (* 2 w) +vd-screen-w+) (<= (* 2 h) +vd-screen-h+)) 2 1))
  (vd-fifo-wait 1)
  (vd-out (vd-reg-at "lfbMode") (vd-set-field lfbMode write-buffer 0 1))
  *vd-scale*)

(defun vd-display-put2 (x y c0 c1)
  "pixels (X, Y) and (X + 1, Y) of the picture (X even), RGB 565, into the back buffer at the
   scale; pixels past the screen are dropped"
  (declare (type u32 x y c0 c1))
  (if (= *vd-scale* 2)
      (let ((sx (* 2 x)) (sy (* 2 y)) (w0 (* c0 #x10001)) (w1 (* c1 #x10001)))
        (declare (type u32 sx sy w0 w1))
        (when (and (< (+ sx 3) +vd-screen-w+) (< (+ sy 1) +vd-screen-h+))
          (dotimes (r 2)
            (let ((a (+ +vd-lfb-base+ (ash (+ sy r) 11) (ash sx 1))))
              (vd-out a w0)
              (vd-out (+ a 4) w1)))))
      (when (and (< (+ x 1) +vd-screen-w+) (< y +vd-screen-h+))
        (vd-out (+ +vd-lfb-base+ (ash y 11) (ash x 1)) (logior c0 (ash c1 16)))))
  nil)

(defun vd-display-swap ()
  "the back buffer shown now (swapbufferCMD 0: no wait for the vertical retrace)"
  (vd-fifo-wait 1)
  (vd-out (vd-reg-at "swapbufferCMD") 0)
  nil)

(defun vd-display-close ()
  "VGA pass-through off: the monitor goes back to the VGA card"
  (vd-modify (vd-reg-at "fbiInit0") 1 0)
  nil)

(defun vd-rgb565 (rgba)
  "#xRRGGBBAA as RGB 565 (the high bits of each channel)"
  (declare (type u32 rgba))
  (logior (ash (ldb (byte 5 27) rgba) 11) (ash (ldb (byte 6 18) rgba) 5) (ldb (byte 5 11) rgba)))
