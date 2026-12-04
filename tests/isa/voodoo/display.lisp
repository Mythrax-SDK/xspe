;;;; display.lisp - the card as a display (src/isa/voodoo/display.lisp) on the reference Voodoo.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; With no card (the defhosts' reference bodies: no PCI device), the display's steps go to
;;;; the reference Voodoo. The registers they leave are checked against the values of the
;;;; set-up ([OPTN64] core/dos/voodoo.s, [V2SPEC] 5), then a picture of 4 x 2 pixels goes
;;;; through the LFB at scale 2 and a swap shows it: each pixel must be a 2 x 2 block of its
;;;; RGB 565 colour in the buffer the reference shows.

(in-package :isa.voodoo)

(defvar *dt-fail* 0)

(defun check (what got want)
  (if (eql got want)
      (format t "ok   ~A: ~X~%" what got)
      (progn (incf *dt-fail*) (format t "FAIL ~A: ~X, want ~X~%" what got want))))

(defun reg (name) (aref (vd-reg *vd-ref*) (ash (second (vd-find-register (vd-build-table) name)) -2)))

(check "no card: the reference" (vd-display-open) 0)
(check "pixels a row" (vd-row-pixels *vd-ref*) 640)
(check "fbiInit2 buffer offset" (vd-field fbiInit2 buffer-offset (reg "fbiInit2")) 150)
(check "fbiInit1 video reset" (vd-field fbiInit1 video-reset (reg "fbiInit1")) 0)
(check "fbiInit0 VGA pass-through, resets off" (logand (reg "fbiInit0") 7) 1)
(check "hSync" (reg "hSync") #x02C00060)
(check "vSync" (reg "vSync") #x020B0002)
(check "backPorch" (reg "backPorch") #x00210030)
(check "videoDimensions" (reg "videoDimensions") #x01E0027F)
(check "dacData, the last word" (reg "dacData") #x52E)
(check "clutData, entry 32" (reg "clutData") #x20FFFFFF)
(check "front after the clear" (vd-front *vd-ref*) 0)
(check "front buffer black" (vd-pixel *vd-ref* 0 639 479) 0)
(check "back buffer black" (vd-pixel *vd-ref* 1 0 0) 0)
(check "depth far" (vd-pixel *vd-ref* 2 639 479) #xFFFF)
(check "rgb565 of #xFF800000" (vd-rgb565 #xFF8000FF) #xFC00)

;; the picture: red, green, blue, white; then black, white, red, blue
(check "scale of 4 x 2" (vd-display-begin 4 2) 2)
(vd-display-put2 0 0 #xF800 #x07E0)
(vd-display-put2 2 0 #x001F #xFFFF)
(vd-display-put2 0 1 #x0000 #xFFFF)
(vd-display-put2 2 1 #xF800 #x001F)
(check "front before the swap: still black" (vd-pixel *vd-ref* (vd-front *vd-ref*) 0 0) 0)
(vd-display-swap)
(check "front after the swap" (vd-front *vd-ref*) 1)
(let ((want #(#xF800 #x07E0 #x001F #xFFFF #x0000 #xFFFF #xF800 #x001F)))
  (dotimes (y 4)
    (dotimes (x 8)
      (check (format nil "screen ~D,~D" x y) (vd-pixel *vd-ref* 1 x y)
             (aref want (+ (* 4 (floor y 2)) (floor x 2)))))))
(check "past the picture" (vd-pixel *vd-ref* 1 8 0) 0)
(check "swaps" (vd-swaps *vd-ref*) 1)
(vd-display-close)
(check "fbiInit0 VGA pass-through off" (logand (reg "fbiInit0") 1) 0)
(format t "~D failed~%" *dt-fail*)
(unless (zerop *dt-fail*) (error "display: ~D failed" *dt-fail*))
