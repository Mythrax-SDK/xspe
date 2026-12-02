;; The sampling primitives' meaning (src/isa/vk/format.lisp): a 2 x 2
;; R8G8B8A8_UNORM texture (red, green / blue, white), sampled with the
;; nearest filter, and with the linear one at its centre and between two
;; texels, the weights' fractions rounded to 8 bits and to the spec's 4

(in-package :isa.vk)

(defconstant +tex+ #x40000)
(let ((texels '((255 0 0 255) (0 255 0 255) (0 0 255 255) (255 255 255 255))))
  (loop for tx in texels for k from 0
        do (loop for c in tx for b from 0 do (mem-write 8 (+ +tex+ (* 4 k) b) c))))
(defparameter *g* (make-gfx))
(defparameter *r8g8b8a8* (vk-value VK_FORMAT_R8G8B8A8_UNORM))

(defun show (label v)
  "the four channels as single-float bits (3F800000 1, 3F000000 0.5, 3E800000 0.25)"
  (format t "~A:~{ ~8,'0X~}~%" label (loop for i below 4 collect (vec4-ref v i))))

(dolist (p '(("0.25 0.25" 0.25 0.25) ("0.75 0.25" 0.75 0.25) ("0.25 0.75" 0.25 0.75) ("0.75 0.75" 0.75 0.75)
             ("1.25 0.25 (repeat)" 1.25 0.25) ("-0.25 0.25 (repeat)" -0.25 0.25)))
  (show (format nil "nearest at ~A" (first p))
        (core::gfx-sample-nearest *g* *r8g8b8a8* +tex+ 8 2 2 (f32-bits (second p)) (f32-bits (third p)))))
(dolist (bits '(8 4))
  (dolist (p '(("0.5 0.5 (the centre)" 0.5 0.5) ("0.4 0.25 (a = 0.3)" 0.4 0.25) ("0.75 0.25 (a texel's centre)" 0.75 0.25)))
    (show (format nil "linear, ~D bits, at ~A" bits (first p))
          (core::gfx-sample-linear *g* *r8g8b8a8* +tex+ 8 2 2 (f32-bits (second p)) (f32-bits (third p)) bits))))
