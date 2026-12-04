;;;; bc.lisp - BC1, BC2 and BC3 (S3TC) blocks decoded to 8-bit RGBA texels.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; For a GPU without BC formats (a spec-limits build, a phone): the texture
;;;; cache decodes these blocks on the CPU into R8G8B8A8_UNORM. The decoding
;;;; is the Khronos Data Format Specification 1.3's, section "S3TC Compressed
;;;; Texture Image Formats", exactly: each value is the spec's rational one
;;;; (an endpoint's 5- or 6-bit field over 31 or 63, an interpolation of
;;;; them), rounded to the nearest 8-bit UNORM, half up. The spec lets
;;;; hardware round interpolated values its own way, so a GPU's own decoding
;;;; may differ from this by one step in a channel.
;;;;
;;;; A block is little-endian: BC1 is two words, W0 the endpoints (colour 0
;;;; in its low half, 5:6:5 with red highest) and W1 the 2-bit indices,
;;;; texel (x, y) at bits 2 (4y + x); BC2 and BC3 put an alpha block A (64
;;;; bits) before it, BC2's a 4-bit alpha per texel at bits 4 (4y + x),
;;;; BC3's two 8-bit endpoints then 3-bit indices from bit 16. A texel is a
;;;; word: R in bits 0-7, G 8-15, B 16-23, A 24-31 (R8G8B8A8 in memory).

(in-package :core)

(defun bc-unorm8 (num den)
  "the 8-bit UNORM nearest NUM / DEN (in [0, 1]), half up"
  (declare (type (unsigned-byte 32) num den))
  (floor (+ (* 510 num) den) (* 2 den)))

(defun bc-channel (a b max i four)
  "one channel of a BC1 colour: endpoints A and B (fields up to MAX), index I, in the four-colour mode (FOUR 1)
   or the three-colour one"
  (declare (type (unsigned-byte 32) a b max i four))
  (case i
    (0 (bc-unorm8 a max))
    (1 (bc-unorm8 b max))
    (2 (if (= four 1) (bc-unorm8 (+ (* 2 a) b) (* 3 max)) (bc-unorm8 (+ a b) (* 2 max))))
    (otherwise (if (= four 1) (bc-unorm8 (+ a (* 2 b)) (* 3 max)) 0))))

(defun bc1-colour (w0 i force-four)
  "texel colour of index I of the BC1 endpoints W0, opaque; FORCE-FOUR 1 (BC2, BC3) takes the four-colour mode
   whatever the endpoints' order, else it is the one of colour 0 > colour 1 -> R | G << 8 | B << 16 | A << 24,
   index 3 of the three-colour mode transparent black"
  (declare (type (unsigned-byte 32) w0 i force-four))
  (let* ((c0 (ldb (byte 16 0) w0)) (c1 (ldb (byte 16 16) w0))
         (four (if (or (= force-four 1) (> c0 c1)) 1 0)))
    (if (and (= four 0) (= i 3))
        0
        (logior (bc-channel (ldb (byte 5 11) c0) (ldb (byte 5 11) c1) 31 i four)
                (ash (bc-channel (ldb (byte 6 5) c0) (ldb (byte 6 5) c1) 63 i four) 8)
                (ash (bc-channel (ldb (byte 5 0) c0) (ldb (byte 5 0) c1) 31 i four) 16)
                (ash 255 24)))))

(defun bc1-texel (w0 w1 x y)
  "texel (X, Y) of the BC1 block W0 W1"
  (declare (type (unsigned-byte 32) w0 w1 x y))
  (bc1-colour w0 (ldb (byte 2 (* 2 (+ x (* 4 y)))) w1) 0))

(defun bc2-texel (a w0 w1 x y)
  "texel (X, Y) of the BC2 block: explicit alpha A, colour W0 W1"
  (declare (type (unsigned-byte 64) a) (type (unsigned-byte 32) w0 w1 x y))
  (let ((t4 (+ x (* 4 y))))
    (logior (ldb (byte 24 0) (bc1-colour w0 (ldb (byte 2 (* 2 t4)) w1) 1))
            (ash (* 17 (ldb (byte 4 (* 4 t4)) a)) 24))))

(defun bc3-alpha (a0 a1 i)
  "alpha of index I of the BC3 endpoints A0, A1"
  (declare (type (unsigned-byte 32) a0 a1 i))
  (cond ((= i 0) a0)
        ((= i 1) a1)
        ((> a0 a1) (bc-unorm8 (+ (* (- 8 i) a0) (* (- i 1) a1)) (* 7 255)))
        ((< i 6) (bc-unorm8 (+ (* (- 6 i) a0) (* (- i 1) a1)) (* 5 255)))
        ((= i 6) 0)
        (t 255)))

(defun bc3-texel (a w0 w1 x y)
  "texel (X, Y) of the BC3 block: interpolated alpha A, colour W0 W1"
  (declare (type (unsigned-byte 64) a) (type (unsigned-byte 32) w0 w1 x y))
  (let ((t4 (+ x (* 4 y))))
    (logior (ldb (byte 24 0) (bc1-colour w0 (ldb (byte 2 (* 2 t4)) w1) 1))
            (ash (bc3-alpha (ldb (byte 8 0) a) (ldb (byte 8 8) a) (ldb (byte 3 (+ 16 (* 3 t4))) a)) 24))))
