;;;; frame.lisp - the presenter: the abstract graphics state's renderings, clears and pipelines on Vulkan; frames.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Machine- and GPU-neutral: what it reads is the abstract graphics state
;;;; (src/core/gfx.lisp, docs/gfx.md), whatever GPU wrote it. While the
;;;; presenter is open (PRESENT-OPEN):
;;;;
;;;;   frame    the first event after a frame was shown begins one: the
;;;;            device layer hands out a command buffer (host-vkp-frame-begin)
;;;;   pass     the colour targets and the depth target of the state are
;;;;            images, one per guest address, size and format (a cache); a
;;;;            clear or a draw for other images ends the rendering and
;;;;            begins it again (the planner's :pass :restart)
;;;;   clear    vkCmdClearAttachments in the rendering, clamped to it
;;;;   pipeline a pipeline per key (a hash of every baked field the presenter
;;;;            does not leave to dynamic state) from a cache
;;;;   show     PRESENT-FRAME-END shows an image: a target, or a picture the
;;;;            machine made (picture.lisp)
;;;;
;;;; A GPU's own lowering adds its draws (the RSX's: src/isel/rsxvk*.lisp)
;;;; and defines PRESENT-GPU-OPEN and -CLOSE again for its caches; a
;;;; rasterizer's immediate primitives are drawn by raster.lisp.

(in-package :present)

(defmacro present-targets () 32)
(defmacro present-pipelines () 64)
(defmacro present-max-images () 2048)

(defstruct (present (:conc-name pr-))
  (open 0 :type u1)
  (quit 0 :type u1)                     ; the window was asked to close
  (device 0 :type u64)
  (layout 0 :type u64)
  (vs 0 :type u64)
  (fs 0 :type u64)
  (upload-buffer 0 :type u64)
  (upload-size 0 :type u32)
  (upload 0 :type u32)                  ; the next free byte of the upload buffer in this frame
  (cb 0 :type u64)                      ; the frame's command buffer, 0 between frames
  ;; the rendering open in the frame
  (pass-open 0 :type u1)
  (pass-count 0 :type u8)
  (pass-color (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  (pass-depth 0 :type u32)
  (pass-width 0 :type u32)
  (pass-height 0 :type u32)
  (want-color (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  ;; render targets: guest surface -> image
  (target-address (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (target-width (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (target-height (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (target-format (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (target-image (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (target-count 0 :type u32)
  (target-next 0 :type u32)             ; the slot to replace when the cache is full
  ;; pipelines: key -> handle
  (pipe-key (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (64)))
  (pipe-handle (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (64)))
  (pipe-count 0 :type u32)
  (pipe-next 0 :type u32)
  (pipeline 0 :type u64)                ; bound in this frame
  ;; the picture a machine made itself (picture.lisp)
  (pic-image 0 :type u32) (pic-width 0 :type u32) (pic-height 0 :type u32)
  ;; images used as attachments that were since sampled (render to texture), by image number
  (sampled (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (2048)))
  ;; counters
  (frames 0 :type u32)
  (draws 0 :type u32)
  (clears 0 :type u32)
  (skipped 0 :type u32)
  ;; render targets not made for want of a Vulkan format: their surface formats (said once each)
  (no-format-codes (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (no-format-said 0 :type u8)
  (no-format 0 :type u32)
  (skip-why (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8))))

(declaim (type present *present*) (type vk-arena *present-arena*) (type gfx *present-gfx*))
(defvar *present* (make-present))
(defvar *present-arena* (make-vk-arena))
(defvar *present-gfx* (make-gfx))       ; scratch: the state a rendering or a pipeline is made from

;;; ---- the states the presenter leaves dynamic, and the pipeline key -------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *present-dynamic-states*
    '("VK_DYNAMIC_STATE_VIEWPORT" "VK_DYNAMIC_STATE_SCISSOR" "VK_DYNAMIC_STATE_CULL_MODE"
      "VK_DYNAMIC_STATE_FRONT_FACE" "VK_DYNAMIC_STATE_DEPTH_TEST_ENABLE" "VK_DYNAMIC_STATE_DEPTH_WRITE_ENABLE"
      "VK_DYNAMIC_STATE_DEPTH_COMPARE_OP" "VK_DYNAMIC_STATE_STENCIL_REFERENCE" "VK_DYNAMIC_STATE_BLEND_CONSTANTS"))

  (defun present-dynamic-mask ()
    (reduce #'logior (mapcar (lambda (d) (ash 1 (isa.vk::vk-dynamic-bit d))) *present-dynamic-states*)))

  (defun present-key-fields ()
    "the baked fields no dynamic state of the presenter's covers: what a pipeline is made of"
    (remove-if (lambda (f) (/= 0 (logand (present-dynamic-mask) (isa.vk::vk-field-dynamic-mask f))))
               (isa.vk::gfx-baked-fields))))

(defmacro present-dynamic () (present-dynamic-mask))

(defun present-mix (h v)
  "FNV-1a over 64-bit values"
  (declare (type (unsigned-byte 64) h v))
  (wrap 64 (* (logxor h v) #x100000001B3)))

(defmacro define-present-pipeline-key ()
  (flet ((value (f form) (if (eq (gfx-lisp-type (gff-type f)) 'single-float) `(f32-bits ,form) form)))
    `(defun present-pipeline-key (gfx)
       "the hash of the fields of GFX a pipeline bakes, the dynamic ones left out"
       (declare (type gfx gfx))
       (let ((h #xCBF29CE484222325))
         (declare (type (unsigned-byte 64) h))
         ,@(mapcar (lambda (f)
                     (let ((acc (gfx-sym 'gfx (gff-slot f))))
                       (if (and (gff-index f) (not (gff-count f)))
                           `(dotimes (i ,(gff-index f))
                              (setq h (present-mix h ,(value f `(aref (,acc gfx) i)))))
                           `(setq h (present-mix h ,(value f `(,acc gfx)))))))
                   (present-key-fields))
         h))))
(define-present-pipeline-key)

(defmacro define-present-copy-gfx ()
  `(defun present-copy-gfx (to from)
     "every field of FROM into TO"
     (declare (type gfx to from))
     ,@(mapcar (lambda (f)
                 (let ((acc (gfx-sym 'gfx (gff-slot f))))
                   (if (and (gff-index f) (not (gff-count f)))
                       `(dotimes (i ,(gff-index f)) (setf (aref (,acc to) i) (aref (,acc from) i)))
                       `(setf (,acc to) (,acc from)))))
               *gfx-fields*)
     nil))
(define-present-copy-gfx)

;;; ---- opening and closing -------------------------------------------------------------------------

(defun present-reset (p)
  (declare (type present p))
  (setf (pr-open p) 0 (pr-quit p) 0 (pr-cb p) 0 (pr-upload p) 0 (pr-pass-open p) 0 (pr-pass-count p) 0
        (pr-pass-depth p) 0 (pr-pass-width p) 0 (pr-pass-height p) 0 (pr-target-count p) 0
        (pr-target-next p) 0 (pr-pipe-count p) 0 (pr-pipe-next p) 0 (pr-pipeline p) 0 (pr-frames p) 0
        (pr-draws p) 0 (pr-clears p) 0 (pr-skipped p) 0 (pr-pic-image p) 0 (pr-pic-width p) 0
        (pr-pic-height p) 0 (pr-no-format p) 0 (pr-no-format-said p) 0)
  (dotimes (i 8) (setf (aref (pr-skip-why p) i) 0 (aref (pr-no-format-codes p) i) 0))
  (dotimes (i 4) (setf (aref (pr-pass-color p) i) 0))
  (dotimes (i (present-max-images)) (setf (aref (pr-sampled p) i) 0))
  nil)

(defun present-open (width height mode)
  "Open the device and a WIDTH x HEIGHT window (MODE 1), an offscreen image
   (2), or whichever the platform has (0) -> 0, or a negative error. From
   then on RSX events are presented."
  (declare (type u32 width height mode))
  (let ((p *present*) (a *present-arena*))
    (when (= (pr-open p) 1)
      (return-from present-open 0))
    (present-reset p)
    (let ((r (host-vkp-open width height mode)))
      (unless (= r 0)
        (return-from present-open r)))
    (vka-init a)
    (setf (pr-device p) (host-vkp-device)
          (pr-layout p) (host-vkp-pipeline-layout)
          (pr-upload-buffer p) (host-vkp-upload-buffer)
          (pr-upload-size p) (host-vkp-upload-size))
    (setf (pr-vs p) (present-shader-module a (pr-device p) 0))
    (vka-reset a)
    (setf (pr-fs p) (present-shader-module a (pr-device p) 1))
    (vka-reset a)
    (when (or (= (pr-vs p) 0) (= (pr-fs p) 0))
      (host-vkp-close)
      (return-from present-open -3))
    (setf (pr-open p) 1)
    (present-pick-depth)
    (present-gpu-open p)
    0))

(defun present-close ()
  "End the frame being recorded and close the device"
  (let ((p *present*))
    (when (> (pr-no-format p) (pr-no-format-said p))
      (host-write-string "present: ")
      (host-write-udec (pr-no-format p))
      (host-write-string " times a render target was not made for want of a Vulkan format")
      (host-newline))
    (when (= (pr-open p) 1)
      (present-end-pass p)
      (unless (= (pr-cb p) 0)
        (host-vkp-frame-end 0))
      (dotimes (i (pr-pipe-count p))
        (host-vk-destroy-pipeline (pr-device p) (aref (pr-pipe-handle p) i) 0))
      (present-gpu-close p)
      (host-vk-destroy-shader-module (pr-device p) (pr-vs p) 0)
      (host-vk-destroy-shader-module (pr-device p) (pr-fs p) 0)
      (host-vkp-close)
      (setf (pr-open p) 0 (pr-cb p) 0))
    nil))

(defun present-poll ()
  "1 once the window was asked to close: its events are read here too, so that a guest that
   does not flip (present-frame-end reads them at each flip) still sees its window close"
  (let ((p *present*))
    (when (and (= (pr-open p) 1) (= (pr-quit p) 0) (= (host-vkp-poll) 1))
      (setf (pr-quit p) 1))
    (pr-quit p)))

;;; ---- what a GPU's lowering adds ------------------------------------------------------------------
;;; A GPU whose own objects the presenter keeps (the RSX's textures and
;;; translated programs, src/isel/rsxvk*.lisp) defines these again.

(declaim (notinline present-gpu-open present-gpu-close))

(defun present-gpu-open (p)
  "the presenter was opened: the GPU's caches start empty"
  (declare (type present p) (ignorable p))
  nil)

(defun present-gpu-close (p)
  "the presenter is closing: the GPU's objects are destroyed"
  (declare (type present p) (ignorable p))
  nil)

;;; ---- frames, images, renderings ------------------------------------------------------------------

(defun present-frame (p)
  "begin a frame unless one is being recorded"
  (declare (type present p))
  (when (= (pr-cb p) 0)
    (setf (pr-cb p) (host-vkp-frame-begin)
          (pr-upload p) 0 (pr-pipeline p) 0 (pr-pass-open p) 0))
  nil)

(defun present-frame-end (p image)
  "end the frame and show IMAGE (0: black); the window's close is noted"
  (declare (type present p) (type u32 image))
  (present-frame p)
  (present-end-pass p)
  (host-vkp-frame-end image)
  (setf (pr-cb p) 0 (pr-pipeline p) 0 (pr-frames p) (+ (pr-frames p) 1))
  (when (= (host-vkp-poll) 1)
    (setf (pr-quit p) 1))
  nil)

(defun present-flush (p)
  "submit what the frame recorded without showing it; the next command begins a frame (and
   waits for this one first: the upload buffer is free again)"
  (declare (type present p))
  (present-end-pass p)
  (unless (= (pr-cb p) 0)
    (host-vkp-flush))
  (setf (pr-cb p) 0 (pr-pipeline p) 0)
  nil)

(defun present-end-pass (p)
  (declare (type present p))
  (when (= (pr-pass-open p) 1)
    (vk-emit-end-rendering *present-arena* (pr-cb p))
    (host-vkp-pass-barrier)
    (setf (pr-pass-open p) 0))
  nil)

(defun present-surface-vk-format (code)
  "the VkFormat of the image a surface format CODE (colour or depth) becomes, 0 for none"
  (declare (type u32 code))
  (let ((c (vk-format-of code :color)))
    (if (/= c 0) c (vk-format-of code :depth))))

(defun present-image-attach (image)
  "IMAGE is about to be an attachment again"
  (declare (type u32 image))
  (let ((p *present*))
    (when (and (/= image 0) (< image (present-max-images)) (= (aref (pr-sampled p) image) 1))
      (host-vkp-image-use image 0)
      (setf (aref (pr-sampled p) image) 0)))
  nil)

(defmacro define-present-surface-names ()
  "PRESENT-SURFACE-NAME and PRESENT-SURFACE-DEPTH-P of the guests' surface formats, as case tables"
  (let ((fs (remove-if-not (lambda (f) (and (not (tf-host f)) (intersection '(:color :depth) (tf-usage f))))
                           *texfmts*)))
    `(progn
       (defun present-surface-name (code)
         "the name of surface format CODE"
         (declare (type u32 code))
         (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(string-downcase (symbol-name (tf-name f))))) fs)
           (otherwise "?")))
       (defun present-surface-depth-p (code)
         "1 when surface format CODE is a depth (and stencil) format"
         (declare (type u32 code))
         (case code (,(mapcar #'tf-code (remove-if-not (lambda (f) (member :depth (tf-usage f))) fs)) 1)
           (otherwise 0))))))
(define-present-surface-names)

(defun present-no-format (p width height format)
  "say, once for each surface format, that a WIDTH x HEIGHT target of surface format FORMAT
   has no Vulkan format; for a depth format, which depth/stencil formats the device has"
  (declare (type present p) (type u32 width height format))
  (setf (pr-no-format p) (+ (pr-no-format p) 1))
  (dotimes (i (pr-no-format-said p))
    (when (= (aref (pr-no-format-codes p) i) format)
      (return-from present-no-format nil)))
  (when (< (pr-no-format-said p) 8)
    (setf (aref (pr-no-format-codes p) (pr-no-format-said p)) format
          (pr-no-format-said p) (+ (pr-no-format-said p) 1))
    (host-write-string "present: render target ")
    (host-write-udec width) (host-write-string "x") (host-write-udec height)
    (host-write-string " of surface format ")
    (host-write-string (present-surface-name format))
    (host-write-string " (#x") (host-write-hex format 5)
    (host-write-string ") has no Vulkan format under this build's limits; not made")
    (host-newline)
    (when (= (present-surface-depth-p format) 1)
      ;; on the error stream: it is the device's, and the GPU tests compare the output
      (host-vkp-say-depth-formats)))
  nil)

(defmacro define-present-depth-pick ()
  "PRESENT-PICK-DEPTH: for each \"one of\" group of depth formats (*VK-SPEC-ONE-OF*) a guest
   depth format was planned on (a spec build), the first format the device attaches"
  (let ((groups (loop for grp in *vk-spec-one-of* for gi from 0
                      when (some (lambda (g) (let ((a (vk-depth-alternatives g))) (and a (= (car a) gi))))
                                 (isa.vk::vk-guest-formats :depth))
                        collect (cons gi grp))))
    `(defun present-pick-depth ()
       "each \"one of\" group's format the device has, in *VK-DEPTH-PICK*, said on the error stream
        (the device's: the GPU tests compare the output)"
       ,@(loop for (gi . names) in groups
               collect `(progn
                          (setf (aref *vk-depth-pick* ,gi)
                                (cond ,@(loop for n in names for ai from 0
                                              collect `((logbitp 0 (host-vkp-format-features ,(isa.vk::vk-find-value n nil))) ,ai))
                                      (t #xFF)))
                          (case (aref *vk-depth-pick* ,gi)
                            ,@(loop for n in names for ai from 0
                                    collect `(,ai (host-vkp-say
                                                   ,(format nil "present: depth attachments: ~A, the first the device has of the spec's \"one of\" (~{~A~^, ~})" n names))))
                            (otherwise (host-vkp-say
                                        ,(format nil "present: the device attaches none of ~{~A~^, ~} (the spec's \"one of\"): a depth surface planned on them is not made" names))))))
       nil)))
(define-present-depth-pick)

(defun present-target (p address width height format)
  "the image of the surface at ADDRESS, of surface format FORMAT (a guest format code) -> its
   number, 0 when it cannot be made"
  (declare (type present p) (type u64 address) (type u32 width height format))
  (dotimes (i (pr-target-count p))
    (when (and (= (aref (pr-target-address p) i) address) (= (aref (pr-target-format p) i) format)
               (= (aref (pr-target-width p) i) width) (= (aref (pr-target-height p) i) height))
      (return-from present-target (aref (pr-target-image p) i))))
  (when (= (present-surface-vk-format format) 0)
    (present-no-format p width height format)
    (return-from present-target 0))
  (let ((image (host-vkp-image width height (present-surface-vk-format format))))
    (unless (= image 0)
      (let ((slot (if (< (pr-target-count p) (present-targets))
                      (prog1 (pr-target-count p) (setf (pr-target-count p) (+ (pr-target-count p) 1)))
                      (prog1 (pr-target-next p)
                        (setf (pr-target-next p) (mod (+ (pr-target-next p) 1) (present-targets)))))))
        (setf (aref (pr-target-address p) slot) address (aref (pr-target-format p) slot) format
              (aref (pr-target-width p) slot) width (aref (pr-target-height p) slot) height
              (aref (pr-target-image p) slot) image)))
    image))

(defun present-pass (p g)
  "the rendering to the colour and depth targets of the state G, open -> 1, or 0 when there is
   nothing to render to"
  (declare (type present p) (type gfx g))
  (let* ((pg *present-gfx*) (want (pr-want-color p))
         (n (min 4 (gfx-ref g color-target count)))
         (w (gfx-ref g pass width)) (h (gfx-ref g pass height))
         (depth 0) (any 0) (same 1))
    (declare (type u32 depth) (type u1 any same))
    (when (or (= w 0) (= h 0))
      (return-from present-pass 0))
    (dotimes (i 4)
      (setf (aref want i) 0)
      (when (< i n)
        (let ((address (gfx-ref g attachment i address)) (format (gfx-ref g color-target i format)))
          (unless (or (= address 0) (= format 0))
            (setf (aref want i) (present-target p address w h format))
            (unless (= (aref want i) 0) (setq any 1))))))
    (unless (or (= (gfx-ref g depth-attachment address) 0) (= (gfx-ref g depth-target format) 0))
      (setq depth (present-target p (gfx-ref g depth-attachment address) w h (gfx-ref g depth-target format)))
      (unless (= depth 0) (setq any 1)))
    (when (= any 0)
      (return-from present-pass 0))
    (unless (and (= (pr-pass-open p) 1) (= (pr-pass-count p) n) (= (pr-pass-depth p) depth)
                 (= (pr-pass-width p) w) (= (pr-pass-height p) h))
      (setq same 0))
    (dotimes (i 4)
      (unless (= (aref want i) (aref (pr-pass-color p) i)) (setq same 0)))
    (when (= same 0)
      (present-end-pass p)
      (present-image-attach depth)
      (dotimes (i 4) (present-image-attach (aref want i)))
      (setf (gfx-ref pg color-target count) n
            (gfx-ref pg depth-attachment view) (host-vkp-image-view depth)
            (gfx-ref pg depth-target format) (if (= depth 0) 0 (present-surface-vk-format (gfx-ref g depth-target format)))
            (gfx-ref pg depth-target stencil-format) (if (= depth 0) 0 (present-surface-vk-format
                                                                         (gfx-ref g depth-target stencil-format)))
            (gfx-ref pg pass x) 0 (gfx-ref pg pass y) 0 (gfx-ref pg pass width) w (gfx-ref pg pass height) h
            (gfx-ref pg pass layers) 1)
      (dotimes (i 4)
        (setf (gfx-ref pg attachment i view) (host-vkp-image-view (aref want i))
              (aref (pr-pass-color p) i) (aref want i)))
      (let ((gfx pg))
        (vk-emit-begin-rendering *present-arena* (pr-cb p) gfx 0))
      (vka-reset *present-arena*)
      (setf (pr-pass-open p) 1 (pr-pass-count p) n (pr-pass-depth p) depth
            (pr-pass-width p) w (pr-pass-height p) h))
    1))

;;; ---- clears --------------------------------------------------------------------------------------

(defun present-clear (p g)
  "the clear event of the state G, in the rendering to its targets"
  (declare (type present p) (type gfx g))
  (present-frame p)
  (let* ((pg *present-gfx*)
         (aspects (gfx-ref g clear aspects)) (att (gfx-ref g clear attachment)))
    (when (= (present-pass p g) 0)
      (setf (pr-skipped p) (+ (pr-skipped p) 1))
      (return-from present-clear nil))
    ;; what the rendering has: the colour attachment, depth, stencil
    (if (logbitp 0 aspects)
        (when (or (>= att 4) (= (aref (pr-pass-color p) att) 0)) (setq aspects 0))
        (progn
          (when (= (pr-pass-depth p) 0) (setq aspects 0))
          (when (= (gfx-ref pg depth-target stencil-format) 0) (setq aspects (logand aspects 2)))))
    (let* ((x (min (max (gfx-ref g clear x) 0) (pr-pass-width p)))
           (y (min (max (gfx-ref g clear y) 0) (pr-pass-height p)))
           (w (min (gfx-ref g clear width) (- (pr-pass-width p) x)))
           (h (min (gfx-ref g clear height) (- (pr-pass-height p) y))))
      (if (or (= aspects 0) (= w 0) (= h 0))
          (setf (pr-skipped p) (+ (pr-skipped p) 1))
          (progn
            (gfx-clear pg aspects att (gfx-ref g clear r) (gfx-ref g clear g) (gfx-ref g clear b) (gfx-ref g clear a)
                       (gfx-ref g clear depth) (gfx-ref g clear stencil) x y w h)
            (let ((gfx pg))
              (vk-emit-clear *present-arena* (pr-cb p) gfx))
            (vka-reset *present-arena*)
            (setf (pr-clears p) (+ (pr-clears p) 1))))))
  nil)

;;; ---- pipelines and the upload buffer ----------------------------------------------------------

(defun present-align (p)
  (declare (type present p))
  (setf (pr-upload p) (logand (+ (pr-upload p) 15) (lognot 15)))
  (pr-upload p))

(defun present-pipeline (p gfx)
  "the pipeline of state GFX, from the cache or made -> its handle, 0 on failure"
  (declare (type present p) (type gfx gfx))
  (let ((key (present-pipeline-key gfx)))
    (dotimes (i (pr-pipe-count p))
      (when (= (aref (pr-pipe-key p) i) key)
        (return-from present-pipeline (aref (pr-pipe-handle p) i))))
    (let ((handle (vk-emit-graphics-pipeline *present-arena* (pr-device p) (pr-layout p) gfx (present-dynamic))))
      (vka-reset *present-arena*)
      (unless (= handle 0)
        (let ((slot (if (< (pr-pipe-count p) (present-pipelines))
                        (prog1 (pr-pipe-count p) (setf (pr-pipe-count p) (+ (pr-pipe-count p) 1)))
                        (prog1 (pr-pipe-next p)
                          (setf (pr-pipe-next p) (mod (+ (pr-pipe-next p) 1) (present-pipelines)))))))
          (setf (aref (pr-pipe-key p) slot) key (aref (pr-pipe-handle p) slot) handle)))
      handle)))

(defun present-skip (p why)
  "a draw not made; WHY counts in PR-SKIP-WHY: 0 programs, 1 no rendering or an empty
   viewport or scissor, 2 indices, 3 vertex input, 4 pipeline"
  (declare (type present p) (type u8 why))
  (setf (pr-skipped p) (+ (pr-skipped p) 1)
        (aref (pr-skip-why p) why) (+ (aref (pr-skip-why p) why) 1))
  nil)

