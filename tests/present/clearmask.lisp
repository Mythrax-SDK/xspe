;; a masked colour clear through the presenter: a 64 x 32 A8R8G8B8 surface
;; (no depth) cleared to #xFF204080, then the left half cleared to
;; #x11223344 with only green and alpha written (NV4097_CLEAR_SURFACE #xA0).
;; Vulkan clears every channel, so the presenter draws that clear with a
;; colour write mask: the left half keeps red and blue. Lowered with the
;; vulkan resolute (tests/present/gpu.cmake) it prints pixels of the shown
;; frame; in ctil --eval (clearmasktrace.lisp) the reference device and model.

(in-package :rsxvk)

(defconstant +io+ #x10000000)           ; IO offset 0
(defconstant +control+ #x0FFFF000)
(defconstant +labels+ #x0FF00000)

(defmacro define-words (name form)
  (let ((words (eval form)))
    `(progn
       (declaim (type (simple-array (unsigned-byte 32) (,(length words))) ,name))
       (defparameter ,name (make-array ,(length words) :element-type '(unsigned-byte 32)
                                                       :initial-contents ',words)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *clear-source*
    `((NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)
      (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash 64 16) ,(ash 32 16) #x108 256 0 0)
      (NV4097_SET_SURFACE_COLOR_TARGET 1)
      (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash 64 16) ,(ash 32 16))
      (NV4097_SET_VIEWPORT_OFFSET 32.0 16.0 0.5 0.0 32.0 16.0 0.5 0.0)
      (NV4097_SET_SCISSOR_HORIZONTAL ,(ash 64 16) ,(ash 32 16))
      (NV4097_SET_COLOR_CLEAR_VALUE #xFF204080)
      (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash 64 16) ,(ash 32 16))
      (NV4097_CLEAR_SURFACE #xF0)
      (NV4097_SET_COLOR_CLEAR_VALUE #x11223344)
      (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash 32 16) ,(ash 32 16))
      (NV4097_CLEAR_SURFACE #xA0)
      (GCM_FLIP_COMMAND 0)
      done
      (:jump done))))

(define-words *clear-frame* (rsx-assemble #x1000 *clear-source*))
(defmacro clear-frame-end () (cdr (assoc 'done (rsx-assemble-labels #x1000 *clear-source*))))

(declaim (type rsx *rsx*))
(defvar *rsx* (make-rsx))

(defun show (label x)
  (declare (type (unsigned-byte 32) x))
  (host-write-string label)
  (host-write-string " ")
  (host-write-hex x 8)
  (host-newline))

(defun count-line (label x)
  (declare (type (unsigned-byte 32) x))
  (host-write-string label)
  (host-write-string " ")
  (host-write-udec x)
  (host-newline))

(define-entry main "main" ()
  (let ((r *rsx*))
    (setf (rsx-io-base r) +io+ (rsx-io-size r) #x1000000 (rsx-control r) +control+ (rsx-label-base r) +labels+
          (aref (rsx-display-width r) 0) 64 (aref (rsx-display-height r) 0) 32 (rsx-display-count r) 1)
    (dotimes (i (length *clear-frame*)) (mem-write 32 (+ +io+ #x1000 (* 4 i)) (aref *clear-frame* i)))
    (mem-write 32 (+ +control+ 4) #x1000)
    (mem-write 32 +control+ (clear-frame-end))
    (if (/= (present-open 64 32 2) 0)
        (progn (host-write-string "SKIP: no Vulkan device") (host-newline))
        (let ((p *present*))
          (count-line "commands" (rsx-run r 1000))
          (count-line "clears" (pr-clears p))
          (count-line "skipped" (pr-skipped p))
          (show "masked half (8,8)" (host-vkp-pixel 8 8))
          (show "masked half (31,31)" (host-vkp-pixel 31 31))
          (show "other half (40,8)" (host-vkp-pixel 40 8))
          (host-vkp-dump "present.ppm")
          (present-close)))))
