;; texgpu.lisp with the DXT formats only, 8 random blocks each (both of BC1's
;; modes, BC3's two alpha modes), loaded before it: the presenter's CPU decode
;; under the pinned spec limits (present_texbc's golden) and the device's own
;; BC decode in a device build give the same pixels (present_texbc_device)
(in-package :rsxvk)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *texgpu-bc* t))
