;; BC1, BC2 and BC3 blocks decoded (src/core/bc.lisp) against values worked
;; out from the Khronos Data Format Specification's equations by hand: the
;; four-colour and three-colour modes (its transparent index), a 6-bit green
;; interpolation, BC2's explicit alpha, and BC3's eight- and six-alpha modes
(in-package :core)

(defun bc-check (what got want)
  (format t "~:[FAIL~;ok~] ~A~:[: got ~X, want ~X~;~]~%" (equal got want) what (equal got want) got want))

(defun rgba (r g b a) (logior r (ash g 8) (ash b 16) (ash a 24)))

;; red (31, 0, 0) and blue (0, 0, 31), colour 0 > colour 1: four colours; texel i takes index i mod 4
(let ((w0 (logior #xF800 (ash #x001F 16)))
      (w1 (loop for i below 16 sum (ash (mod i 4) (* 2 i)))))
  (bc-check "BC1 four colours: index 0, 1, 2, 3"
            (loop for i below 4 collect (bc1-texel w0 w1 i 0))
            (list (rgba 255 0 0 255) (rgba 0 0 255 255) (rgba 170 0 85 255) (rgba 85 0 170 255)))
  (bc-check "BC1: texel (1, 3) is index 1" (bc1-texel w0 w1 1 3) (rgba 0 0 255 255)))

;; blue then red, colour 0 < colour 1: three colours, index 2 the midpoint (127.5 rounds up), index 3 transparent
(let ((w0 (logior #x001F (ash #xF800 16))) (w1 #xE4))
  (bc-check "BC1 three colours: index 2 the midpoint, index 3 transparent black"
            (list (bc1-texel w0 w1 2 0) (bc1-texel w0 w1 3 0)) (list (rgba 128 0 128 255) 0)))

;; green 63 and 1 (6 bits): 2 * 63 + 1 = 127 thirds of 63, 255 * 127 / 189 = 171.3
(let ((w0 (logior #x07E0 (ash #x0020 16))) (w1 #xE4))
  (bc-check "BC1 green: indices 2 and 3" (list (bc1-texel w0 w1 2 0) (bc1-texel w0 w1 3 0))
            (list (rgba 0 171 0 255) (rgba 0 88 0 255))))

;; BC2: texel i has alpha i (4 bits, times 17); its colour block in the four-colour mode even with colour 0 <
;; colour 1 (index 3 is then a colour, not transparent)
(let ((a (loop for i below 16 sum (ash i (* 4 i)))) (w0 (logior #x001F (ash #xF800 16))) (w1 #xFFFFFFFF))
  (bc-check "BC2 alpha 0, 7, 15" (list (ash (bc2-texel a w0 w1 0 0) -24) (ash (bc2-texel a w0 w1 3 1) -24)
                                       (ash (bc2-texel a w0 w1 3 3) -24))
            (list 0 119 255))
  (bc-check "BC2 colour index 3 in four colours" (ldb (byte 24 0) (bc2-texel a w0 w1 0 0)) (rgba 170 0 85 0)))

;; BC3: alpha 200 and 100 (eight values) and 50 and 150 (six, then 0 and 255); texel i takes index i mod 8
(let ((idx (loop for i below 16 sum (ash (mod i 8) (* 3 i)))) (w0 #xFFFF) (w1 0))
  (bc-check "BC3 eight alphas: indices 0 to 7"
            (loop for i below 8 collect (ash (bc3-texel (logior 200 (ash 100 8) (ash idx 16)) w0 w1 (mod i 4) (floor i 4)) -24))
            ;; nearer: none of them is a half: 185.7 186, 171.4 171, 157.1 157, 142.9 143, 128.6 129, 114.3 114
            (list 200 100 186 171 157 143 129 114))
  (bc-check "BC3 six alphas, then 0 and 255"
            (loop for i below 8 collect (ash (bc3-texel (logior 50 (ash 150 8) (ash idx 16)) w0 w1 (mod i 4) (floor i 4)) -24))
            (list 50 150 70 90 110 130 0 255)))
