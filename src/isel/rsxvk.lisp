;;;; rsxvk.lisp - the pair RSX -> Vulkan: the RSX's draws and flips through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The presenter (src/present) draws the abstract graphics state on Vulkan
;;;; whatever GPU wrote it; what only the RSX needs is this pair's
;;;; (src/isel/rsxvk*.lisp, loaded when the build's GPUs include the RSX):
;;;;
;;;;   rsxvk.lisp    draws: the RSX's arrays and indices in guest memory
;;;;                 (quads as triangles, the restart index), the pipeline
;;;;                 state with the translated programs, the dynamic state;
;;;;                 flips: the display buffer's image shown
;;;;   rsxvkpg.lisp  the RSX's programs as shader modules (src/isel/rsxspvt.lisp)
;;;;   rsxvksf.lisp  surfaces and guest memory: write-back, CPU-drawn buffers
;;;;   rsxvktx.lisp  the texture cache: RSX textures as images, views, samplers
;;;;   rsxvkvx.lisp  the RSX's vertex arrays as vertex input
;;;;
;;;; The RSX calls (rsx-event rsx kind) after each clear, draw and flip
;;;; (src/isa/rsx/state.lisp); the PS3 machine defines it again over
;;;; PRESENT-CLEAR (the presenter's, of the state), PRESENT-DRAW and
;;;; PRESENT-FLIP below (src/sys/ps3/present.lisp). Package RSXVK.

(defpackage :rsxvk
  (:use :cl :core :isa.rsx :isa.vk :present)
  (:export
    #:present-draw #:present-flip
    ;; textures (rsxvktx.lisp): the shader translation's interface
    #:present-texture-kind #:present-texture-control #:present-prepare-textures #:present-bind-textures
    #:present-texture-view #:present-texture-sampler #:*texcache* #:tc-uploads #:tc-hits #:tc-rtt #:tc-full
    ;; surfaces (rsxvksf.lisp)
    #:*present-write-back*
    ;; the translated programs (rsxvkpg.lisp)
    #:present-program-texture-mask #:*present-shaders* #:psh-made #:psh-failed #:psh-untranslated))

(in-package :rsxvk)

;;; ---- the presenter's hooks -----------------------------------------------------------------------

(defun present-gpu-open (p)
  "the RSX's caches start empty: translated programs, textures"
  (declare (type present p) (ignorable p))
  (present-shaders-reset *present-shaders* 0)
  (texcache-reset *texcache*)
  nil)

(defun present-gpu-close (p)
  "the RSX's textures, views, samplers and shader modules destroyed"
  (declare (type present p))
  (present-close-textures p)
  (present-shaders-reset *present-shaders* (pr-device p))
  nil)

;;; ---- draws ---------------------------------------------------------------------------------------

(defun present-topology (topology)
  "the Vulkan topology (a canonical code) a draw of TOPOLOGY becomes; #xFF: not drawn"
  (declare (type u8 topology))
  (cond ((= topology (gfx-code topology quad-list)) (gfx-code topology triangle-list))
        ((= topology (gfx-code topology quad-strip)) (gfx-code topology triangle-strip))
        ((= topology (gfx-code topology polygon)) (gfx-code topology triangle-fan))
        ((= topology (gfx-code topology line-loop)) (gfx-code topology line-strip)) ; TODO: the closing line
        ((> topology (gfx-code topology triangle-fan)) #xFF)
        (t topology)))

(defun present-guest-index (rsx k)
  "index K of the RSX's index array (big-endian u16 or u32), with the restart index as #xFFFFFFFF"
  (declare (type rsx rsx) (type u32 k))
  (let* ((g (rsx-gfx rsx))
         (wide (= (gfx-ref g index type) (gfx-code index-type uint32)))
         (at (wrap 32 (+ (gfx-ref g index address) (* (if wide 4 2) k))))
         (i (if wide (mem-read 32 at) (mem-read 16 at))))
    (if (and (= (gfx-ref g primitive restart) 1)
             (= i (logand (gfx-ref g primitive restart-index) (if wide #xFFFFFFFF #xFFFF))))
        #xFFFFFFFF
        i)))

(defun present-upload-indices (p rsx count first quads)
  "the draw's COUNT indices from FIRST in guest memory into the upload buffer
   as u32, the restart index as all ones, quads as two triangles -> the
   largest index, or #xFFFFFFFF when there is no room"
  (declare (type present p) (type rsx rsx) (type u32 count first) (type u1 quads))
  (let* ((n (if (= quads 1) (* 6 (floor count 4)) count))
         (at (present-align p))
         (largest 0))
    (declare (type u32 largest))
    (when (> (+ at (* 4 n)) (pr-upload-size p))
      (return-from present-upload-indices #xFFFFFFFF))
    (dotimes (k count)
      (let ((i (present-guest-index rsx (+ first k))))
        (unless (= i #xFFFFFFFF)
          (setq largest (max largest i)))
        (if (= quads 1)
            ;; quad q (vertices a b c d) is triangles a b c and a c d
            (let ((o (+ at (* 24 (floor k 4)))))
              (when (< k (* 4 (floor count 4)))
                (case (mod k 4)
                  (0 (host-vkp-put32 o i) (host-vkp-put32 (+ o 12) i))
                  (1 (host-vkp-put32 (+ o 4) i))
                  (2 (host-vkp-put32 (+ o 8) i) (host-vkp-put32 (+ o 16) i))
                  (otherwise (host-vkp-put32 (+ o 20) i)))))
            (host-vkp-put32 (+ at (* 4 k)) i))))
    (setf (pr-upload p) (+ at (* 4 n)))
    largest))

(defun present-quad-indices (p count first)
  "indices that draw COUNT vertices from FIRST as quads, two triangles each -> 0, or 1 when there is no room"
  (declare (type present p) (type u32 count first))
  (let ((at (present-align p)) (quads (floor count 4)))
    (when (> (+ at (* 24 quads)) (pr-upload-size p))
      (return-from present-quad-indices 1))
    (dotimes (q quads)
      (let ((v (+ first (* 4 q))) (o (+ at (* 24 q))))
        (host-vkp-put32 o v) (host-vkp-put32 (+ o 4) (+ v 1)) (host-vkp-put32 (+ o 8) (+ v 2))
        (host-vkp-put32 (+ o 12) v) (host-vkp-put32 (+ o 16) (+ v 2)) (host-vkp-put32 (+ o 20) (+ v 3))))
    (setf (pr-upload p) (+ at (* 24 quads)))
    0))

(defun present-draw (p rsx)
  (declare (type present p) (type rsx rsx))
  (present-frame p)
  (let* ((g (rsx-gfx rsx)) (pg *present-gfx*) (a *present-arena*) (cb (pr-cb p))
         (topology (present-topology (gfx-ref g primitive topology)))
         (quads (if (= (gfx-ref g primitive topology) (gfx-code topology quad-list)) 1 0))
         (indexed (= (gfx-ref g draw kind) (gfx-code draw-kind indexed)))
         (count (gfx-ref g draw count)) (first (gfx-ref g draw first))
         (vertex-offset (max 0 (gfx-ref g draw vertex-offset)))
         (last 0) (indices 0) (index-count count))
    (declare (type u32 last indices index-count))
    ;; the translated programs (program.lisp), their constants bound; then the
    ;; textures they sample: uploads and layout changes end the rendering
    (unless (or (= topology #xFF) (= count 0))
      (when (= (present-programs p rsx) 0)
        (return-from present-draw (present-skip p 0)))
      (present-prepare-textures p rsx (present-program-texture-mask p)))
    (when (or (= topology #xFF) (= count 0) (= (present-pass p g) 0)
              (<= (gfx-ref g viewport 0 width) 0.0) (= (gfx-ref g viewport 0 height) 0.0)
              (= (gfx-ref g scissor 0 width) 0) (= (gfx-ref g scissor 0 height) 0))
      (return-from present-draw (present-skip p 1)))
    ;; indices: the guest's, converted; or quads' made up
    (cond (indexed
           (setq indices (present-align p))
           (let ((largest (present-upload-indices p rsx count first quads)))
             (when (= largest #xFFFFFFFF)
               (return-from present-draw (present-skip p 2)))
             (setq last (+ largest vertex-offset)
                   index-count (if (= quads 1) (* 6 (floor count 4)) count))))
          ((= quads 1)
           (setq indices (present-align p) index-count (* 6 (floor count 4)) last (+ first count -1))
           (unless (= (present-quad-indices p count first) 0)
             (return-from present-draw (present-skip p 2))))
          (t (setq last (+ first count -1))))
    ;; the pipeline state: the RSX's, with the translated programs and their inputs
    (present-copy-gfx pg g)
    (progn
      ;; texfmt: every vertex array (vertex.lisp), the targets' host formats (surface.lisp)
      (unless (= (present-vertex-input p rsx pg last) 0)
        (return-from present-draw (present-skip p 3)))
      (dotimes (i 8)
        (setf (gfx-ref pg color-target i format) (present-surface-vk-format (gfx-ref g color-target i format))))
      ;; the depth target's too: the pipeline's rendering formats are VkFormats, the state's the guest's
      (setf (gfx-ref pg depth-target format) (present-surface-vk-format (gfx-ref g depth-target format))
            (gfx-ref pg depth-target stencil-format) (present-surface-vk-format (gfx-ref g depth-target stencil-format))))
    (progn
      (setf (gfx-ref pg program vertex) (psh-vs *present-shaders*)
            (gfx-ref pg program fragment) (psh-fs *present-shaders*)
            (gfx-ref pg viewport count) 1 (gfx-ref pg scissor count) 1
            (gfx-ref pg primitive topology) topology
            (gfx-ref pg multisample samples) 1)
      (when (or (= topology (gfx-code topology triangle-list)) (= topology (gfx-code topology line-list))
                (= topology (gfx-code topology point-list)))
        (setf (gfx-ref pg primitive restart) 0))          ; lists restart only with a feature
      (dotimes (i 4)
        (when (= (aref (pr-pass-color p) i) 0)
          (setf (gfx-ref pg color-target i format) 0)))
      (when (= (pr-pass-depth p) 0)
        (setf (gfx-ref pg depth-target format) 0 (gfx-ref pg depth-target stencil-format) 0
              (gfx-ref pg depth test) 0 (gfx-ref pg depth write) 0 (gfx-ref pg stencil test) 0))
      (let ((pipeline (present-pipeline p pg)))
        (when (= pipeline 0)
          (return-from present-draw (present-skip p 4)))
        (unless (= pipeline (pr-pipeline p))
          (vk-emit-bind-pipeline a cb pipeline)
          (setf (pr-pipeline p) pipeline)))
      ;; the dynamic state, from the RSX's
      (vk-emit-viewport a cb 0 (gfx-ref g viewport 0 x) (gfx-ref g viewport 0 y) (gfx-ref g viewport 0 width)
                        (gfx-ref g viewport 0 height) (gfx-ref g viewport 0 min-depth)
                        (gfx-ref g viewport 0 max-depth))
      (let* ((x (min (max (gfx-ref g scissor 0 x) 0) (pr-pass-width p)))
             (y (min (max (gfx-ref g scissor 0 y) 0) (pr-pass-height p))))
        (vk-emit-scissor a cb 0 x y (min (gfx-ref g scissor 0 width) (- (pr-pass-width p) x))
                         (min (gfx-ref g scissor 0 height) (- (pr-pass-height p) y))))
      (vk-emit-depth a cb (gfx-ref pg depth test) (gfx-ref pg depth write) (gfx-ref g depth compare))
      (vk-emit-raster a cb (gfx-ref g raster cull-mode) (gfx-ref g raster front-face))
      (vk-emit-stencil-reference a cb 3 (gfx-ref g stencil-face 0 reference))
      (vk-emit-blend-constants a cb (gfx-ref g blend-constant r) (gfx-ref g blend-constant g)
                               (gfx-ref g blend-constant b) (gfx-ref g blend-constant a))
      ;; vertex buffers, and the textures the programs sample
      (present-bind-vertex-buffers p)
      (present-bind-textures p rsx (present-program-texture-mask p))
      (if (or indexed (= quads 1))
          (progn
            (vk-emit-index-buffer a cb (pr-upload-buffer p) indices (gfx-code index-type uint32))
            (vk-emit-draw-indexed a cb index-count 1 0 (if indexed vertex-offset 0) 0))
          (vk-emit-draw a cb count 1 first 0))
      (vka-reset a)
      (setf (pr-draws p) (+ (pr-draws p) 1))))
  nil)

;;; ---- flips ---------------------------------------------------------------------------------------

(defun present-display-image (p rsx)
  "the image the display buffer of the last flip is: the colour target at its address, or its
   memory uploaded (a frame the CPU drew; surface.lisp), 0 for none"
  (declare (type present p) (type rsx rsx))
  (let ((slot (present-display-target p rsx)))
    (if (= slot 0)
        (present-cpu-display-image p rsx)
        (aref (pr-target-image p) (- slot 1)))))

(defun present-flip (p rsx)
  (declare (type present p) (type rsx rsx))
  (present-frame p)
  (present-end-pass p)
  (let* ((image (present-display-image p rsx))
         (written (present-write-back-record p rsx)))         ; texfmt: the CPU sees the frame (rsxvksf.lisp)
    (present-frame-end p image)
    (present-write-back-finish p rsx written))
  nil)
