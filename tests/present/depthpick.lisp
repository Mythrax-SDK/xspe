;; A spec build plans the RSX's Z24S8 depth surface on the spec's "one of"
;; group (D24_UNORM_S8_UINT, D32_SFLOAT_S8_UINT): the presenter takes the
;; first one the device attaches when it opens, and says so. The reference
;; device lacking D24S8, then both.

(in-package :present)

(setq *present-trace* nil)
;; the reference Vulkan (the DEFVK model) makes the presenter's shader modules
(defvar *model* (isa.vk::make-vk-model))
(setq *present-arena* (isa.vk::vkm-arena *model*) isa.vk::*vk-reference-model* *model*)
(dolist (case (list (list "every format" nil)
                    (list "no D24_UNORM_S8_UINT" (list (vk-value VK_FORMAT_D24_UNORM_S8_UINT)))
                    (list "neither" (list (vk-value VK_FORMAT_D24_UNORM_S8_UINT) (vk-value VK_FORMAT_D32_SFLOAT_S8_UINT)))))
  (setq *ref-missing-formats* (second case))
  (format t "the reference device with ~A:~%" (first case))
  (format t "  opened: ~D~%" (present-open 64 32 2))
  (format t "  rsx-surf-z24s8 is VkFormat ~D, rsx-surf-z16 ~D~%" (present-surface-vk-format #x12102)
          (present-surface-vk-format #x12101))
  (present-close))
(setq *ref-missing-formats* nil)
