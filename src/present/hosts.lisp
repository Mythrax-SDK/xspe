;;;; hosts.lisp - the device layer the presenter needs beyond Vulkan commands (resolute vulkan).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The instance, the device, images, the upload buffer, frames and showing
;;;; one: tools/ctil/resolute/vulkan/present.c. Handles are u64, image
;;;; numbers u32 (1-based, 0 none). The reference bodies stand for a device
;;;; that records nothing: fixed handles, counted images, pixels 0; with
;;;; *PRESENT-TRACE* they print each call, next to the Vulkan trace
;;;; (*VK-TRACE*, src/isa/vk/host.lisp).

(in-package :present)

(defvar *present-trace* nil "print each reference call of the device layer")
(defvar *ref-images* 0)

(defun present-ref-trace (name &rest args)
  (when *present-trace*
    (format t "vkp ~A~{ ~D~}~%" name args)))

;; MODE 0: a window when a display is there, else offscreen; 1: a window; 2:
;; offscreen. -> 0, or a negative error: -5 for MODE 0 with a display there
;; and a build without SDL3, which has no window to give
(defhost host-vkp-open ((width u32) (height u32) (mode u32)) s32
  (setq *ref-images* 0)
  (present-ref-trace "open" width height mode)
  0)

(defhost host-vkp-close () nil
  (present-ref-trace "close")
  nil)

(defhost host-vkp-device () u64 #xDE71CE)
(defhost host-vkp-pipeline-layout () u64 #x1A70)

;; the frame's pool of texture sets (0 with push descriptors: the device's set layout is for pushes) and
;; the sets' layout, for the planner's other plan (src/isa/vk/sampler.lisp, VK-EMIT-DESCRIPTORS)
(defhost host-vkp-texture-pool () u64 #x9001)
(defhost host-vkp-texture-set-layout () u64 #x5E71)

;; the window's events -> 1 once it was asked to close
(defhost host-vkp-poll () s32 0)

;; a render target image of FORMAT (a VkFormat: colour or depth), in its
;; attachment layout -> its number, 0 on failure
(defhost host-vkp-image ((width u32) (height u32) (format u32)) u32
  (setq *ref-images* (+ *ref-images* 1))
  (present-ref-trace "image" width height format)
  *ref-images*)

(defhost host-vkp-image-view ((image u32)) u64
  (+ #xA000 image))

;; the host-visible buffer vertex and index data are copied into
;; the buffer of the upload space's chunk K; the space's bytes; a chunk's bytes (the space's
;; when it is one allocation: present.c's make_upload)
(defhost host-vkp-upload-buffer ((k u32)) u64 (+ #xB0F k))
(defhost host-vkp-upload-size () u32 #x1000000)
(defhost host-vkp-upload-chunk () u32 #x1000000)
;; before a draw that reads its pixel's colour in place (set 0 binding 20): the earlier draws' writes
;; made visible to its reads
(defhost host-vkp-read-barrier ((command-buffer u64)) nil
  (present-ref-trace "read-barrier")
  nil)

;; what the device can do with FORMAT (a VkFormat), optimal tiling: bit 0
;; depth/stencil attachment, 1 colour attachment, 2 sampled, 3 transfer
;; source, 4 transfer destination. The reference device has every format.
(defvar *ref-missing-formats* nil "Reference only: VkFormat values the reference device lacks (a test's)")
(defhost host-vkp-format-features ((format u32)) u32
  (present-ref-trace "format-features" format)
  (if (member format *ref-missing-formats*) 0 #x1F))

;; a line S on the error stream (here the output): what depends on the device
(defhost host-vkp-say ((s string)) nil
  (write-string s) (terpri)
  nil)

;; which of the depth/stencil formats the device can attach, a line on the error stream (here the output)
(defhost host-vkp-say-depth-formats () nil
  (format t "present: depth/stencil formats the device has: every one (the reference device)~%")
  nil)
(defhost host-vkp-put8 ((offset u32) (value u32)) nil nil)
(defhost host-vkp-put16 ((offset u32) (value u32)) nil nil)
(defhost host-vkp-put32 ((offset u32) (value u32)) nil nil)

;; the frame's command buffer, recording (waits for the last frame first)
(defhost host-vkp-frame-begin () u64
  (present-ref-trace "frame-begin")
  #xC0FFEE)

;; a full memory barrier between two renderings in the frame
(defhost host-vkp-pass-barrier () nil
  (present-ref-trace "pass-barrier")
  nil)

;; end the frame and show IMAGE (0: black): submit, present or read back
(defhost host-vkp-frame-end ((image u32)) s32
  (present-ref-trace "frame-end" image)
  0)

;; the shown frame, offscreen: pixel (x, y) as R G B A from the top byte
(defhost host-vkp-pixel ((x u32) (y u32)) u32 0)

;; the shown frame, offscreen, as a binary PPM
(defhost host-vkp-dump ((path string)) s32
  (present-ref-trace "dump")
  0)

;;; ---- textures and write-back (texture.lisp, surface.lisp) -----------------------------------------

;; a sampled image: FLAGS bit 0 cube (LAYERS = 6 per cube), bit 1 3D (DEPTH
;; slices), bit 2 views may use another format of its size (sRGB) -> its
;; number (shared with the render targets), 0 on failure
(defhost host-vkp-texture ((width u32) (height u32) (depth u32) (layers u32) (levels u32) (format u32)
                           (flags u32)) u32
  (setq *ref-images* (+ *ref-images* 1))
  (present-ref-trace "texture" width height depth layers levels format flags)
  *ref-images*)

;; forget a texture's image
(defhost host-vkp-image-free ((image u32)) nil
  (present-ref-trace "image-free" image)
  nil)

;; the VkImage of an image number
(defhost host-vkp-image-handle ((image u32)) u64
  (+ #xB000 image))

;; move an image to its next use, in the frame (outside a rendering): 0
;; attachment, 1 sampled, 2 transfer source, 3 transfer destination, 4 storage (GENERAL)
(defhost host-vkp-image-use ((image u32) (use u32)) nil
  (present-ref-trace "image-use" image use)
  nil)

;; copy the upload buffer at OFFSET (packed rows) into LEVEL and LAYER (or the
;; DEPTH slices of a 3D level) of IMAGE
(defhost host-vkp-texture-copy ((image u32) (level u32) (layer u32) (width u32) (height u32) (depth u32)
                                (offset u32)) nil
  (present-ref-trace "texture-copy" image level layer width height depth offset)
  nil)

;; BYTES of guest memory at EA into the upload buffer at OFFSET, every SWAP
;; bytes reversed (0 or 1: as they are)
(defhost host-vkp-put-guest ((offset u32) (ea u32) (bytes u32) (swap u32)) nil
  (present-ref-trace "put-guest" offset ea bytes swap)
  nil)

;; copy level 0 of IMAGE (WIDTH x HEIGHT texels of TEXEL-BYTES; a depth
;; image's depth aspect) to the write-back buffer at OFFSET -> 0, -1 if it
;; does not fit
(defhost host-vkp-read-image ((image u32) (width u32) (height u32) (offset u32) (texel-bytes u32)) s32
  (present-ref-trace "read-image" image width height offset texel-bytes)
  0)

;; wait for the GPU to finish what was submitted: the write-back buffer is then filled
(defhost host-vkp-wait () nil
  (present-ref-trace "wait")
  nil)

;; BYTES of the write-back buffer at OFFSET into guest memory at EA, every SWAP bytes reversed
(defhost host-vkp-get-guest ((ea u32) (offset u32) (bytes u32) (swap u32)) nil
  (present-ref-trace "get-guest" ea offset bytes swap)
  nil)

;; a little-endian word of BYTES (1, 2, 4) of the write-back buffer
(defhost host-vkp-get ((offset u32) (bytes u32)) u32 0)

;; the constant banks of the translated programs for the draws that follow:
;; set 1's dynamic offsets into the upload buffer (vertex, fragment)
(defhost host-vkp-bind-programs ((vp-offset u32) (fp-offset u32)) nil
  (present-ref-trace "bind-programs" vp-offset fp-offset)
  nil)

;; a GCN draw's data (set 1, binding 2: a storage buffer) from OFFSET of the upload buffer, for the
;; draws that follow (src/isel/gcnspvt.lisp)
(defhost host-vkp-bind-gcn ((offset u32)) nil
  (present-ref-trace "bind-gcn" offset)
  nil)

;; GCN compute programs (src/isel/pm4vkwg.lisp): a compute pipeline of shader MODULE in the compute
;; layout (set 0: 20 combined image samplers, then 4 storage images at bindings 20..23; set 1 the
;; programs' set) -> its handle, 0 on failure
(defhost host-vkp-compute-pipeline ((module u64)) u64
  (present-ref-trace "compute-pipeline")
  #xC0DE)

;; in the frame, outside a rendering: PIPELINE over GX x GY x GZ workgroups, set 0 written by the N
;; VkWriteDescriptorSet at WRITES (their set left to fill), the data at OFFSET of the upload buffer
;; (set 1 binding 2); a barrier after: what it wrote is seen by what follows
(defhost host-vkp-compute-dispatch ((pipeline u64) (offset u32) (n u32) (writes u64) (gx u32) (gy u32) (gz u32)) nil
  (present-ref-trace "compute-dispatch" offset n gx gy gz)
  nil)

;; BYTES of the upload buffer at OFFSET into guest memory at EA (after host-vkp-wait: what a
;; compute program stored there)
(defhost host-vkp-upload-to-guest ((ea u32) (offset u32) (bytes u32)) nil
  (present-ref-trace "upload-to-guest" ea offset bytes)
  nil)

;; a debugging mode of the translated programs (the setting SHADE_DEBUG, a
;; number): 1 every fragment magenta, to see what is rasterised. Reference: 0.
(defhost host-vkp-shade-debug () u32
  0)

;; submit what the frame recorded without showing it (host-vkp-wait waits for it)
(defhost host-vkp-flush () nil
  (present-ref-trace "flush")
  nil)

;;; ---- the rasterizers' memory (raster.lisp) ------------------------------------------------------
;;; An R16_UINT image a GPU's own memory is kept in, written by compute
;;; shaders whose parameters are blocks of the upload buffer; an output
;;; picture they show. The reference records nothing.

;; the memory, WIDTH x HEIGHT halfwords, zero -> 0, or negative
(defhost host-vkp-raster-open ((width u32) (height u32)) s32
  (present-ref-trace "raster-open" width height)
  0)

;; a compute pipeline of shader MODULE in the raster layout -> its handle, 0 on failure; it
;; destroys MODULE, and the pipeline lives until the presenter closes
(defhost host-vkp-raster-pipeline ((module u64)) u64
  (present-ref-trace "raster-pipeline")
  #x7A57)

;; PIPELINE over GX x GY workgroups (8 x 8) with the parameters at OFFSET; a barrier after
(defhost host-vkp-raster-dispatch ((pipeline u64) (offset u32) (gx u32) (gy u32)) nil
  (present-ref-trace "raster-dispatch" offset gx gy)
  nil)

;; the upload buffer at OFFSET (W x H halfwords, rows packed) into the memory at (X, Y)
(defhost host-vkp-raster-upload ((x u32) (y u32) (w u32) (h u32) (offset u32)) nil
  (present-ref-trace "raster-upload" x y w h offset)
  nil)

;; the memory's rectangle into the write-back buffer at OFFSET, rows packed -> 0, or -1
(defhost host-vkp-raster-read ((x u32) (y u32) (w u32) (h u32) (offset u32)) s32
  (present-ref-trace "raster-read" x y w h offset)
  0)

;; the output picture, W x H RGBA8 (binding 2) -> its image number, 0 on failure
(defhost host-vkp-raster-output ((w u32) (h u32)) u32
  (present-ref-trace "raster-output" w h)
  1)
