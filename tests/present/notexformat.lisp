;; a texture whose guest format has no Vulkan format in this build (the
;; tests' pinned limits are the spec's: no BC): a BC format (DXT1, DXT45)
;; is decoded on the CPU into R8G8B8A8, counted and said once per format;
;; one with no format at all is drawn without it, counted and said once

(in-package :rsxvk)

(defun check-tex (what got want)
  (format t "~:[FAIL~;ok~] ~A~%" (equal got want) what))

(defun set-texture (g format)
  "unit 0: a 4 x 4 2D texture of guest FORMAT in local memory"
  (setf (gfx-ref g texture 0 enable) 1 (gfx-ref g texture 0 address) #xC0100000 (gfx-ref g texture 0 format) format
        (gfx-ref g texture 0 width) 4 (gfx-ref g texture 0 height) 4))

(texcache-reset *texcache*)
(let ((g (make-gfx)) (dxt1 #x10086) (dxt45 #x10088) (none #x1008A))
  (check-tex "DXT1 has no Vulkan format under the spec's limits, so it is decoded"
             (list (vk-format-of dxt1 :texture) (present-bc-codec dxt1) (present-bc-codec dxt45)) (list 0 1 3))
  (check-tex "an RSX code that is no format has neither" (list (vk-format-of none :texture) (present-bc-codec none))
             (list 0 0))
  (set-texture g dxt1)
  (present-texture-decoded *texcache* dxt1)
  (present-texture-decoded *texcache* dxt1)
  (set-texture g none)
  (check-tex "a texture of no format gives no image" (present-texture-image present:*present* g 0 0) 0)
  (check-tex "two BC textures decoded and one without a format, two formats said"
             (list (tc-decoded *texcache*) (tc-no-format *texcache*) (tc-no-format-said *texcache*)) (list 2 1 2)))
