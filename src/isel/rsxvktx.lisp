;;;; texture.lisp - the texture cache: RSX texture units as Vulkan images, views and samplers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each draw's texture units (the abstract TEXTURE and SAMPLER groups the
;;;; RSX derives, src/isa/rsx/texture.lisp) become a view and a sampler per
;;;; unit, pushed as set 0 of the pipeline layout: binding u is unit u (0..15
;;;; fragment, 16..19 vertex), a combined image sampler.
;;;;
;;;;   images    guest texture -> image, keyed by address, format, size,
;;;;             levels, kind, layout, pitch and border (1024 entries,
;;;;             round-robin replacement of an entry not used in the frame).
;;;;             An entry is checked against guest memory once per frame when
;;;;             used: a hash of its bytes (all of them up to 64 KiB, else 256
;;;;             bytes of every 4 KiB) that differs re-uploads it into the
;;;;             same image. A unit whose address is a render target's (a
;;;;             colour or depth surface of the target cache) samples that
;;;;             image instead (render to texture): it is never stale.
;;;;   upload    per level and face, guest texels -> the upload buffer -> the
;;;;             image (host-vkp-texture-copy), converted by the format's
;;;;             derived plan (src/isa/vk/format.lisp): rows copied as they
;;;;             are or with bytes swapped by the device layer, or repacked
;;;;             block by block by code generated per format; swizzled
;;;;             (Morton) textures are read texel by texel in Z order
;;;;   views     per image, format and component mapping (2048 entries): the
;;;;             plan's mapping composed with the unit's remap; an _SRGB view
;;;;             format when gamma covers the colour channels and the host
;;;;             has one, else the shader decodes (control bits 8..11)
;;;;   samplers  per hash of the SAMPLER fields (128 entries)
;;;;
;;;; The interface of the shader translation (src/present/README.md):
;;;;
;;;;   (present-texture-kind rsx u)     the canonical texture-kind of unit U
;;;;   (present-texture-control rsx u)  the shader's per-unit work (bits below)
;;;;   (present-prepare-textures p rsx mask) before the rendering: uploads, layouts (the units in MASK)
;;;;   (present-bind-textures p rsx mask)  after the pipeline: push bindings MASK
;;;;   (present-texture-view u), (present-texture-sampler u)  for this draw
;;;;
;;;; Control bits: 0..3 BX2 (x*2-1) of R G B A, 4..7 signed R G B A, 8..11
;;;; sRGB to linear of R G B A, 12 unnormalised coordinates, 13 alpha kill.

(in-package :rsxvk)

(defmacro present-textures () 1024)
(defmacro present-views () 2048)
(defmacro present-samplers () 128)
(defmacro present-units () 20)

(defstruct (texcache (:conc-name tc-))
  ;; images: guest texture -> image
  (address (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (1024)))
  (key (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)   ; the rest of the key, hashed
   :type (simple-array (unsigned-byte 64) (1024)))
  (hash (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (1024)))
  (image (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))
  (vkformat (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1024)))
  (checked (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) ; frame + 1 of the last check
   :type (simple-array (unsigned-byte 32) (1024)))
  (count 0 :type u32)
  (next 0 :type u32)
  ;; views: (image, format, mapping, type) -> view
  (view-image (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2048)))
  (view-key (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2048)))
  (view-handle (make-array 2048 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2048)))
  (view-count 0 :type u32)
  (view-next 0 :type u32)
  ;; samplers: hash of the sampler fields -> sampler
  (sampler-key (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (sampler-handle (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (sampler-count 0 :type u32)
  (sampler-next 0 :type u32)
  ;; the dummy images per texture kind (d2 d3 cube d2-shadow cube-shadow), made on first use
  (dummy (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (6)))
  ;; this draw's bindings
  (views (make-array 20 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (20)))
  (samplers (make-array 20 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (20)))
  (layouts (make-array 20 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (20)))
  (controls (make-array 20 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (20)))
  ;; counters
  (uploads 0 :type u32)
  (hits 0 :type u32)
  (rtt 0 :type u32)
  (full 0 :type u32)                    ; uploads that did not fit in the frame's upload buffer
  (no-format 0 :type u32)               ; textures with no Vulkan format, drawn without them
  (decoded 0 :type u32)                 ; BC textures decoded on the CPU (no BC format on the device)
  (no-format-codes (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)  ; their guest formats, said
   :type (simple-array (unsigned-byte 32) (8)))
  (no-format-said 0 :type u8))

(declaim (type texcache *texcache*))
(defvar *texcache* (make-texcache))

(defun texcache-reset (c)
  "forget everything (the device was opened or closed)"
  (declare (type texcache c))
  (setf (tc-count c) 0 (tc-next c) 0 (tc-view-count c) 0 (tc-view-next c) 0 (tc-sampler-count c) 0
        (tc-sampler-next c) 0 (tc-uploads c) 0 (tc-hits c) 0 (tc-rtt c) 0 (tc-no-format c) 0 (tc-no-format-said c) 0
        (tc-decoded c) 0)
  (dotimes (i 6) (setf (aref (tc-dummy c) i) 0))
  (dotimes (i 8) (setf (aref (tc-no-format-codes c) i) 0))
  nil)

(defun present-close-textures (p)
  "destroy the samplers and views (the device layer destroys the images)"
  (declare (type present p))
  (let ((c *texcache*))
    (dotimes (i (tc-view-count c))
      (unless (= (aref (tc-view-handle c) i) 0)
        (vk-destroy-image-view (pr-device p) (aref (tc-view-handle c) i))))
    (dotimes (i (tc-sampler-count c))
      (vk-destroy-sampler (pr-device p) (aref (tc-sampler-handle c) i)))
    (texcache-reset c))
  nil)

;;; ---- what the shader translation keys on -------------------------------------------------------

(defun present-texture-kind (rsx u)
  "the canonical texture-kind of texture unit U (0..15 fragment, 16..19 vertex); none when off"
  (declare (type rsx rsx) (type u8 u))
  (let ((g (rsx-gfx rsx)))
    (if (= (gfx-ref g texture u enable) 0) (gfx-code texture-kind none) (gfx-ref g texture u kind))))

;; BC textures on a device without BC (a spec-limits build, a phone): decoded on the CPU (src/core/bc.lisp)
;; into R8G8B8A8_UNORM, whose channels are the codec's r g b a
(defmacro present-bc-codec (code)
  "1, 2 or 3 when guest texture format CODE is BC1, BC2 or BC3 and the build has no host format for it, else 0"
  `(case ,code
     ,@(loop for g in (isa.vk::vk-guest-formats :texture)
             for codec = (tf-codec g)
             for k = (cond ((null codec) 0) ((search "BC1" codec) 1) ((string= codec "BC2") 2)
                           ((string= codec "BC3") 3) (t 0))
             when (and (/= k 0) (null (isa.vk::vk-plan g :texture))) collect `(,(tf-code g) ,k))
     (otherwise 0)))

(defmacro present-rgba8-format ()
  "VK_FORMAT_R8G8B8A8_UNORM's value"
  (isa.vk::vk-find-value "VK_FORMAT_R8G8B8A8_UNORM"))

(defun present-srgb-by-view (code srgb)
  "the gamma mask (R G B A) a view of format CODE's plan can decode itself: R G and B only, when
   the plan maps them to the host's R G B and the host has an sRGB format"
  (declare (type u32 code) (type u4 srgb))
  (if (/= (present-bc-codec code) 0)
      ;; a decoded BC texture: R8G8B8A8 with the codec's r g b a, whose sRGB view decodes them
      (if (and (= (logand srgb 7) 7) (/= (vk-srgb-format (present-rgba8-format)) 0)) 7 0)
  (if (and (= (logand srgb 7) 7) (/= (vk-srgb-format (vk-format-of code :texture)) 0)
           (<= (gfx-code component-swizzle r) (vk-texture-channel code 0) (gfx-code component-swizzle b))
           (<= (gfx-code component-swizzle r) (vk-texture-channel code 1) (gfx-code component-swizzle b))
           (<= (gfx-code component-swizzle r) (vk-texture-channel code 2) (gfx-code component-swizzle b)))
      7
      0)))

(defun present-texture-control (rsx u)
  "the work the shader does for unit U: bits 0..3 BX2, 4..7 signed, 8..11 sRGB (what no view
   format does), 12 unnormalised coordinates, 13 alpha kill"
  (declare (type rsx rsx) (type u8 u))
  (let* ((g (rsx-gfx rsx))
         (srgb (gfx-ref g texture u srgb))
         (by-view (present-srgb-by-view (gfx-ref g texture u format) srgb)))
    (logior (gfx-ref g texture u control) (ash (logand srgb (lognot by-view)) 8))))

;;; ---- images ----------------------------------------------------------------------------------------

(defun present-texture-key (g u)
  "the hash of unit U's texture shape (everything but the address)"
  (declare (type gfx g) (type u8 u))
  (let ((h #xCBF29CE484222325))
    (declare (type (unsigned-byte 64) h))
    (setq h (present-mix h (gfx-ref g texture u format)))
    (setq h (present-mix h (logior (gfx-ref g texture u width) (ash (gfx-ref g texture u height) 16)
                                   (ash (gfx-ref g texture u depth) 32) (ash (gfx-ref g texture u levels) 48))))
    (setq h (present-mix h (logior (gfx-ref g texture u kind) (ash (gfx-ref g texture u layout) 8)
                                   (ash (gfx-ref g texture u border) 16) (ash (gfx-ref g texture u pitch) 24))))
    h))

(defun present-texture-faces (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind)))
    (if (or (= k (gfx-code texture-kind cube)) (= k (gfx-code texture-kind cube-shadow))) 6 1)))

(defun present-texture-shadow-p (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind)))
    (or (= k (gfx-code texture-kind d2-shadow)) (= k (gfx-code texture-kind cube-shadow)))))

(defun present-texture-bytes (g u)
  "the guest bytes unit U's texture spans"
  (declare (type gfx g) (type u8 u))
  (* (present-texture-faces g u)
     (rsx-texture-face-bytes (gfx-ref g texture u format) (gfx-ref g texture u layout) (gfx-ref g texture u width)
                             (gfx-ref g texture u height) (gfx-ref g texture u depth) (gfx-ref g texture u pitch)
                             (gfx-ref g texture u border) (gfx-ref g texture u levels))))

(defun present-texture-hash (address bytes)
  "the content hash of BYTES of guest memory: all of it up to 64 KiB, else 256 bytes per 4 KiB"
  (declare (type u32 address bytes))
  (if (<= bytes #x10000)
      (host-mem-hash address bytes)
      (let ((h #xCBF29CE484222325))
        (declare (type (unsigned-byte 64) h))
        (loop for o of-type u32 from 0 below bytes by #x1000
              do (setq h (present-mix h (host-mem-hash (wrap 32 (+ address o)) (min 256 (- bytes o))))))
        (present-mix h bytes))))

;; one block of format CODE, use USE, converted from guest SRC to upload offset DST
(defmacro present-guest-word (bytes offset)
  `(mem-read ,(* 8 bytes) (+ src ,offset)))
(defmacro present-host-word (bytes offset value)
  `(,(ecase bytes (1 'host-vkp-put8) (2 'host-vkp-put16) (4 'host-vkp-put32)) (+ dst ,offset) ,value))

(defmacro define-present-convert (name use)
  `(defun ,name (code src dst n gbytes hbytes)
     ,(format nil "N blocks of format CODE (~(~A~)) from guest SRC (GBYTES apart) to upload DST (HBYTES
   apart): copied, swapped or repacked by the format's plan" use)
     (declare (type u32 code src dst n gbytes hbytes))
     (let ((transform (vk-format-transform code ,use)))
       (declare (type u32 transform))
       (if (= transform 1)
           (dotimes (k n)
             (let ((src (wrap 32 (+ src (* k gbytes)))) (dst (+ dst (* k hbytes))))
               (declare (type u32 src dst) (ignorable src dst))
               (vk-repack code ,use present-guest-word present-host-word)))
           (if (= gbytes (rsx-format-bytes code))
               (host-vkp-put-guest dst src (* n gbytes) transform)
               (dotimes (k n)
                 (host-vkp-put-guest (+ dst (* k hbytes)) (wrap 32 (+ src (* k gbytes))) hbytes transform)))))
     nil))
(define-present-convert present-convert-texture :texture)
(define-present-convert present-convert-shadow :shadow)
(define-present-convert present-convert-color :color)

(defun present-convert (code use src dst n gbytes hbytes)
  "N blocks of CODE for USE (0 texture, 1 shadow, 2 colour)"
  (declare (type u32 code src dst n gbytes hbytes) (type u8 use))
  (case use
    (0 (present-convert-texture code src dst n gbytes hbytes))
    (1 (present-convert-shadow code src dst n gbytes hbytes))
    (otherwise (present-convert-color code src dst n gbytes hbytes))))

(defun present-host-block-bytes (code use)
  (declare (type u32 code) (type u8 use))
  (case use
    (0 (vk-format-host-bytes code :texture))
    (1 (vk-format-host-bytes code :shadow))
    (otherwise (vk-format-host-bytes code :color))))

(defun present-guest-le32 (ea)
  "the little-endian word at guest EA (a BC block's)"
  (declare (type u32 ea))
  (logior (mem-read 8 ea) (ash (mem-read 8 (wrap 32 (+ ea 1))) 8) (ash (mem-read 8 (wrap 32 (+ ea 2))) 16)
          (ash (mem-read 8 (wrap 32 (+ ea 3))) 24)))

(defun present-bc-texel (bc src x y)
  "texel (X, Y) of the BC1/2/3 (BC) block at guest SRC, as R8G8B8A8"
  (declare (type u32 bc src x y))
  (case bc
    (1 (bc1-texel (present-guest-le32 src) (present-guest-le32 (wrap 32 (+ src 4))) x y))
    (2 (bc2-texel (logior (present-guest-le32 src) (ash (present-guest-le32 (wrap 32 (+ src 4))) 32))
                  (present-guest-le32 (wrap 32 (+ src 8))) (present-guest-le32 (wrap 32 (+ src 12))) x y))
    (otherwise (bc3-texel (logior (present-guest-le32 src) (ash (present-guest-le32 (wrap 32 (+ src 4))) 32))
                          (present-guest-le32 (wrap 32 (+ src 8))) (present-guest-le32 (wrap 32 (+ src 12))) x y))))

(defun present-upload-level-bc (p g u bc image face level base)
  "level LEVEL of face FACE of unit U's BC texture (codec BC, guest BASE: the face's start) decoded into IMAGE, a
   R8G8B8A8 texel each -> 0, or 1 when the upload buffer is full"
  (declare (type present p) (type gfx g) (type u8 u level) (type u32 bc image face base))
  (let* ((code (gfx-ref g texture u format)) (layout (gfx-ref g texture u layout))
         (w (gfx-ref g texture u width)) (h (gfx-ref g texture u height)) (d (gfx-ref g texture u depth))
         (pitch (gfx-ref g texture u pitch)) (border (gfx-ref g texture u border))
         (wb (rsx-level-blocks code w level)) (hb (rsx-level-blocks code h level))
         (ew (rsx-level-extent w level)) (eh (rsx-level-extent h level)) (dl (rsx-level-extent d level))
         (start (wrap 32 (+ base (rsx-texture-level-offset code layout w h d pitch border level))))
         (at (present-align p))
         (size (* ew eh dl 4)))
    (declare (type u32 at size))
    (when (> (+ at size) (pr-upload-size p))
      (return-from present-upload-level-bc 1))
    (dotimes (z dl)
      (dotimes (by hb)
        (dotimes (bx wb)
          (let ((src (wrap 32 (+ start (rsx-texel-offset code layout w h d pitch border level bx by z)))))
            (dotimes (ty 4)
              (dotimes (tx 4)
                (let ((x (+ (* 4 bx) tx)) (y (+ (* 4 by) ty)))
                  (when (and (< x ew) (< y eh))
                    (host-vkp-put32 (+ at (* 4 (+ x (* ew (+ y (* eh z))))))
                                    (present-bc-texel bc src tx ty))))))))))
    (setf (pr-upload p) (+ at size))
    (host-vkp-texture-copy image level face ew eh dl at)
    0))

(defun present-upload-level (p g u use image face level base)
  "level LEVEL of face FACE of unit U's texture (guest BASE: the face's start) into IMAGE -> 0,
   or 1 when the upload buffer is full"
  (declare (type present p) (type gfx g) (type u8 u use level) (type u32 image face base))
  (let* ((code (gfx-ref g texture u format)) (layout (gfx-ref g texture u layout))
         (w (gfx-ref g texture u width)) (h (gfx-ref g texture u height)) (d (gfx-ref g texture u depth))
         (pitch (gfx-ref g texture u pitch)) (border (gfx-ref g texture u border))
         (wb (rsx-level-blocks code w level)) (hb (rsx-level-blocks code h level))
         (dl (rsx-level-extent d level))
         (gbytes (rsx-format-bytes code)) (hbytes (present-host-block-bytes code use))
         (start (wrap 32 (+ base (rsx-texture-level-offset code layout w h d pitch border level))))
         (at (present-align p))
         (size (* wb hb dl hbytes)))
    (declare (type u32 at size))
    (when (> (+ at size) (pr-upload-size p))
      (return-from present-upload-level 1))
    (dotimes (z dl)
      (dotimes (y hb)
        (let ((row (+ at (* hbytes wb (+ y (* hb z))))))
          (if (= layout (gfx-code texture-layout linear))
              (present-convert code use (wrap 32 (+ start (rsx-texel-offset code layout w h d pitch border level 0 y z)))
                               row wb gbytes hbytes)
              (dotimes (x wb)
                (present-convert code use
                                 (wrap 32 (+ start (rsx-texel-offset code layout w h d pitch border level x y z)))
                                 (+ row (* x hbytes)) 1 gbytes hbytes))))))
    (setf (pr-upload p) (+ at size))
    (host-vkp-texture-copy image level face (rsx-level-extent w level) (rsx-level-extent h level) dl at)
    0))

(defun present-upload-texture (p g u use image)
  "every level and face of unit U's texture into IMAGE, then sampled -> 0, 1 when it did not fit"
  (declare (type present p) (type gfx g) (type u8 u use) (type u32 image))
  (let* ((code (gfx-ref g texture u format))
         (face-bytes (rsx-texture-face-bytes code (gfx-ref g texture u layout) (gfx-ref g texture u width)
                                             (gfx-ref g texture u height) (gfx-ref g texture u depth)
                                             (gfx-ref g texture u pitch) (gfx-ref g texture u border)
                                             (gfx-ref g texture u levels)))
         (base (wrap 32 (gfx-ref g texture u address))))
    (dotimes (f (present-texture-faces g u))
      (dotimes (l (gfx-ref g texture u levels))
        (unless (= (if (and (= use 0) (/= (present-bc-codec code) 0))
                       (present-upload-level-bc p g u (present-bc-codec code) image f l (wrap 32 (+ base (* f face-bytes))))
                       (present-upload-level p g u use image f l (wrap 32 (+ base (* f face-bytes)))))
                   0)
          (host-vkp-image-use image 1)
          (return-from present-upload-texture 1))))
    (host-vkp-image-use image 1)
    (setf (tc-uploads *texcache*) (+ (tc-uploads *texcache*) 1))
    0))

(defun present-upload-entry (p g u use slot)
  "upload unit U's texture into cache entry SLOT; one that does not fit in this frame's upload
   buffer is uploaded again by the next frame that uses it"
  (declare (type present p) (type gfx g) (type u8 u use) (type u32 slot))
  (let ((c *texcache*))
    (present-end-pass p)
    (unless (= (present-upload-texture p g u use (aref (tc-image c) slot)) 0)
      (setf (aref (tc-hash c) slot) 0
            (tc-full c) (+ (tc-full c) 1)))
    nil))

(defmacro define-present-texture-names ()
  "PRESENT-TEXTURE-NAME of the guests' texture formats, a case table"
  (let ((fs (remove-if-not (lambda (f) (and (not (tf-host f)) (member :texture (tf-usage f)))) *texfmts*)))
    `(defun present-texture-name (code)
       "the name of texture format CODE"
       (declare (type u32 code))
       (case code ,@(mapcar (lambda (f) `(,(tf-code f) ,(string-downcase (symbol-name (tf-name f))))) fs)
         (otherwise "?")))))

(define-present-texture-names)

(defmacro present-format-limits ()
  "what this build's Vulkan formats are, for a message"
  (if (eq isa.vk::*vk-limits-source* :spec)
      " has no Vulkan format under this build's limits (XSPE_VK_LIMITS=spec: what every device has, no BC)"
      " has no Vulkan format under this build's limits (XSPE_VK_LIMITS=device: this GPU's formats)"))

(defun present-texture-no-format (c code use)
  "count a texture of guest format CODE that has no Vulkan format for USE (0 sampled, 1 with a depth compare,
   else as a colour target), drawn without it; the first time for each format (8 of them), say so"
  (declare (type texcache c) (type u32 code) (type u8 use))
  (setf (tc-no-format c) (+ (tc-no-format c) 1))
  (dotimes (i (tc-no-format-said c))
    (when (= (aref (tc-no-format-codes c) i) code)
      (return-from present-texture-no-format nil)))
  (when (< (tc-no-format-said c) 8)
    (setf (aref (tc-no-format-codes c) (tc-no-format-said c)) code
          (tc-no-format-said c) (+ (tc-no-format-said c) 1))
    (host-write-string "present: texture format ")
    (host-write-string (present-texture-name code))
    (host-write-string " (#x") (host-write-hex code 5)
    (host-write-string (case use (0 ") sampled") (1 ") sampled with a depth compare") (otherwise ") as a colour target")))
    (host-write-string (present-format-limits))
    (host-write-string "; drawn without it, and counted in the status line")
    (host-newline))
  nil)

(defun present-texture-decoded (c code)
  "count a BC texture of guest format CODE decoded on the CPU; the first time for each format, say so"
  (declare (type texcache c) (type u32 code))
  (setf (tc-decoded c) (+ (tc-decoded c) 1))
  (dotimes (i (tc-no-format-said c))
    (when (= (aref (tc-no-format-codes c) i) code)
      (return-from present-texture-decoded nil)))
  (when (< (tc-no-format-said c) 8)
    (setf (aref (tc-no-format-codes c) (tc-no-format-said c)) code
          (tc-no-format-said c) (+ (tc-no-format-said c) 1))
    (host-write-string "present: texture format ")
    (host-write-string (present-texture-name code))
    (host-write-string " (#x") (host-write-hex code 5)
    (host-write-string ") sampled")
    (host-write-string (present-format-limits))
    (host-write-string "; its blocks are decoded on the CPU into R8G8B8A8_UNORM")
    (host-newline))
  nil)

(defun present-texture-image (p g u use)
  "the image of unit U's texture from guest memory, uploaded when new or changed -> its cache
   entry + 1, 0 when it cannot be made"
  (declare (type present p) (type gfx g) (type u8 u use))
  (let* ((c *texcache*) (address (gfx-ref g texture u address)) (key (present-texture-key g u))
         (frame (+ (pr-frames p) 1)) (bytes (present-texture-bytes g u)) (slot #xFFFFFFFF))
    (declare (type u32 slot))
    (dotimes (i (tc-count c))
      (when (and (= (aref (tc-address c) i) address) (= (aref (tc-key c) i) key))
        (setq slot i)
        (return)))
    (cond ((/= slot #xFFFFFFFF)
           (unless (= (aref (tc-checked c) slot) frame)
             (setf (aref (tc-checked c) slot) frame)
             (let ((h (present-texture-hash (wrap 32 address) bytes)))
               (unless (= h (aref (tc-hash c) slot))
                 (setf (aref (tc-hash c) slot) h)
                 (present-end-pass p)
                 (present-upload-entry p g u use slot))))
           (setf (tc-hits c) (+ (tc-hits c) 1))
           (+ slot 1))
          (t
           (let* ((code (gfx-ref g texture u format))
                  ;; a BC format the build has no format for is decoded into R8G8B8A8
                  (vk (if (and (= use 0) (/= (present-bc-codec code) 0))
                          (present-rgba8-format)
                          (case use (0 (vk-format-of code :texture)) (1 (vk-format-of code :shadow))
                            (otherwise (vk-format-of code :color)))))
                  (faces (present-texture-faces g u))
                  (flags (logior (if (= faces 6) 1 0)
                                 (if (= (gfx-ref g texture u kind) (gfx-code texture-kind d3)) 2 0)
                                 (if (= (vk-srgb-format vk) 0) 0 4))))
             (when (and (= use 0) (/= (present-bc-codec code) 0))
               (present-texture-decoded c code))
             (when (= vk 0)
               (present-texture-no-format c code use)
               (return-from present-texture-image 0))
             ;; a slot: a free one, or the next not used in this frame
             (if (< (tc-count c) (present-textures))
                 (setq slot (tc-count c))
                 (dotimes (k (present-textures))
                   (let ((i (mod (+ (tc-next c) k) (present-textures))))
                     (unless (= (aref (tc-checked c) i) frame)
                       (setq slot i)
                       (return)))))
             (when (= slot #xFFFFFFFF)
               (return-from present-texture-image 0))
             (when (= slot (tc-count c))
               (setf (tc-count c) (+ (tc-count c) 1)))
             (setf (tc-next c) (mod (+ slot 1) (present-textures)))
             (unless (= (aref (tc-image c) slot) 0)
               (present-forget-views p (aref (tc-image c) slot))
               (host-vkp-image-free (aref (tc-image c) slot)))
             (let ((image (host-vkp-texture (gfx-ref g texture u width) (gfx-ref g texture u height)
                                            (gfx-ref g texture u depth) faces (gfx-ref g texture u levels) vk flags)))
               (setf (aref (tc-address c) slot) address (aref (tc-key c) slot) key
                     (aref (tc-image c) slot) image (aref (tc-vkformat c) slot) vk
                     (aref (tc-checked c) slot) frame
                     (aref (tc-hash c) slot) (present-texture-hash (wrap 32 address) bytes))
               (when (= image 0)
                 (setf (aref (tc-address c) slot) 0 (aref (tc-key c) slot) 0)
                 (return-from present-texture-image 0))
               (present-upload-entry p g u use slot)
               (+ slot 1)))))))

;;; ---- views and samplers ----------------------------------------------------------------------------

(defun present-forget-views (p image)
  "destroy the views of IMAGE (it is being freed)"
  (declare (type present p) (type u32 image))
  (let ((c *texcache*))
    (dotimes (i (tc-view-count c))
      (when (= (aref (tc-view-image c) i) image)
        (vk-destroy-image-view (pr-device p) (aref (tc-view-handle c) i))
        (setf (aref (tc-view-image c) i) 0 (aref (tc-view-key c) i) 0 (aref (tc-view-handle c) i) 0)))
    nil))

(defun present-view (p image format view-type swizzle aspect levels layers)
  "a view of IMAGE, from the cache or made -> its handle, 0 on failure"
  (declare (type present p) (type u32 image format view-type swizzle aspect levels layers))
  (let ((c *texcache*)
        (key (present-mix (present-mix (logior format (ash view-type 32) (ash aspect 40)) swizzle)
                          (logior levels (ash layers 32)))))
    (declare (type (unsigned-byte 64) key))
    (dotimes (i (tc-view-count c))
      (when (and (= (aref (tc-view-image c) i) image) (= (aref (tc-view-key c) i) key))
        (return-from present-view (aref (tc-view-handle c) i))))
    (let ((v (vk-emit-image-view *present-arena* (pr-device p) (host-vkp-image-handle image) format view-type
                                 swizzle aspect levels layers)))
      (vka-reset *present-arena*)
      (unless (= v 0)
        (let ((slot (if (< (tc-view-count c) (present-views))
                        (prog1 (tc-view-count c) (setf (tc-view-count c) (+ (tc-view-count c) 1)))
                        (prog1 (tc-view-next c)
                          (setf (tc-view-next c) (mod (+ (tc-view-next c) 1) (present-views)))))))
          (unless (= (aref (tc-view-handle c) slot) 0)
            (vk-destroy-image-view (pr-device p) (aref (tc-view-handle c) slot)))
          (setf (aref (tc-view-image c) slot) image (aref (tc-view-key c) slot) key
                (aref (tc-view-handle c) slot) v)))
      v)))

(defmacro define-present-sampler-key ()
  (let ((fields (remove-if-not (lambda (f) (string= (symbol-name (gff-group f)) "SAMPLER")) *gfx-fields*)))
    `(defun present-sampler-key (g u)
       "the hash of sampler U's fields"
       (declare (type gfx g) (type u8 u))
       (let ((h #xCBF29CE484222325))
         (declare (type (unsigned-byte 64) h))
         ,@(mapcar (lambda (f)
                     (let ((form `(aref (,(gfx-sym 'gfx (gff-slot f)) g) u)))
                       `(setq h (present-mix h ,(if (eq (gfx-lisp-type (gff-type f)) 'single-float)
                                                    `(f32-bits ,form) form)))))
                   fields)
         h))))
(define-present-sampler-key)

(defun present-sampler (p g u)
  "the VkSampler of sampler U, from the cache or made"
  (declare (type present p) (type gfx g) (type u8 u))
  (let ((c *texcache*) (key (present-sampler-key g u)))
    (dotimes (i (tc-sampler-count c))
      (when (= (aref (tc-sampler-key c) i) key)
        (return-from present-sampler (aref (tc-sampler-handle c) i))))
    (let ((s (vk-emit-sampler *present-arena* (pr-device p) g u)))
      (vka-reset *present-arena*)
      (unless (= s 0)
        (let ((slot (if (< (tc-sampler-count c) (present-samplers))
                        (prog1 (tc-sampler-count c) (setf (tc-sampler-count c) (+ (tc-sampler-count c) 1)))
                        (prog1 (tc-sampler-next c)
                          (setf (tc-sampler-next c) (mod (+ (tc-sampler-next c) 1) (present-samplers)))))))
          ;; TODO: a replaced sampler may still be in use by the frame being recorded
          (setf (aref (tc-sampler-key c) slot) key (aref (tc-sampler-handle c) slot) s)))
      s)))

;;; ---- a draw's units --------------------------------------------------------------------------------

(defun present-swizzle-word (code g u rtt)
  "the view's component mapping for unit U (four canonical codes, R in the low byte): the unit's
   remap over the format's channels, through the plan's mapping (or as they are for a render
   target, whose channels are the format's own)"
  (declare (type u32 code) (type gfx g) (type u8 u) (type u1 rtt))
  (let ((w 0))
    (declare (type u32 w))
    (dotimes (o 4)
      (let* ((s (case o (0 (gfx-ref g texture u swizzle-r)) (1 (gfx-ref g texture u swizzle-g))
                  (2 (gfx-ref g texture u swizzle-b)) (otherwise (gfx-ref g texture u swizzle-a))))
             (v (if (< s (gfx-code component-swizzle r))
                    s
                    (let ((ch (- s (gfx-code component-swizzle r))))
                      ;; a decoded BC texture's R8G8B8A8 holds the codec's r g b a
                      (if (or (= rtt 1) (/= (present-bc-codec code) 0)) s (vk-texture-channel code ch))))))
        (setq w (logior w (ash v (* 8 o))))))
    w))

(defun present-view-type (g u)
  (declare (type gfx g) (type u8 u))
  (let ((k (gfx-ref g texture u kind)))
    (cond ((= k (gfx-code texture-kind d3)) (vk-value VK_IMAGE_VIEW_TYPE_3D))
          ((or (= k (gfx-code texture-kind cube)) (= k (gfx-code texture-kind cube-shadow)))
           (vk-value VK_IMAGE_VIEW_TYPE_CUBE))
          (t (vk-value VK_IMAGE_VIEW_TYPE_2D)))))

(defun present-dummy (p kind)
  "the 1 x 1 image (0, 0, 0, 0) or depth 0 bound for an unset unit of KIND -> its view"
  (declare (type present p) (type u8 kind))
  (let* ((c *texcache*)
         (k (if (= kind (gfx-code texture-kind none)) (gfx-code texture-kind d2) kind))
         (depth (or (= k (gfx-code texture-kind d2-shadow)) (= k (gfx-code texture-kind cube-shadow))))
         (cube (or (= k (gfx-code texture-kind cube)) (= k (gfx-code texture-kind cube-shadow))))
         (format (if depth (vk-value VK_FORMAT_D16_UNORM) (vk-value VK_FORMAT_R8G8B8A8_UNORM)))
         (layers (if cube 6 1)))
    (when (= (aref (tc-dummy c) k) 0)
      (let ((image (host-vkp-texture 1 1 1 layers 1 format
                                     (logior (if cube 1 0) (if (= k (gfx-code texture-kind d3)) 2 0))))
            (at (present-align p)))
        (when (= image 0)
          (return-from present-dummy 0))
        (host-vkp-put32 at 0)
        (setf (pr-upload p) (+ at 4))
        (present-end-pass p)
        (dotimes (f layers) (host-vkp-texture-copy image 0 f 1 1 1 at))
        (host-vkp-image-use image 1)
        (setf (aref (tc-dummy c) k) image)))
    (present-view p (aref (tc-dummy c) k) format
                  (cond ((= k (gfx-code texture-kind d3)) (vk-value VK_IMAGE_VIEW_TYPE_3D))
                        (cube (vk-value VK_IMAGE_VIEW_TYPE_CUBE))
                        (t (vk-value VK_IMAGE_VIEW_TYPE_2D)))
                  #x06050403 (if depth (vk-value VK_IMAGE_ASPECT_DEPTH_BIT) (vk-value VK_IMAGE_ASPECT_COLOR_BIT))
                  1 layers)))

(defun present-target-at (p address)
  "the render target image at guest ADDRESS -> its slot + 1 in the target cache, 0 for none"
  (declare (type present p) (type u64 address))
  (dotimes (i (pr-target-count p) 0)
    (when (= (aref (pr-target-address p) i) address)
      (return (+ i 1)))))

(defun present-prepare-unit (p g u)
  "unit U's view, sampler and layout for this draw (uploads and layout changes end the rendering)"
  (declare (type present p) (type gfx g) (type u8 u))
  (let* ((c *texcache*) (kind (gfx-ref g texture u kind)) (shadow (present-texture-shadow-p g u))
         (target (if (= (gfx-ref g texture u enable) 1) (present-target-at p (gfx-ref g texture u address)) 0)))
    (setf (aref (tc-controls c) u) 0)
    (cond ((or (= (gfx-ref g texture u enable) 0) (= kind (gfx-code texture-kind none)))
           (setf (aref (tc-views c) u) (present-dummy p kind)
                 (aref (tc-layouts c) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))
          ((/= target 0)
           ;; render to texture: the target's image, whatever guest memory holds
           (let* ((image (aref (pr-target-image p) (- target 1)))
                  (vk (present-surface-vk-format (aref (pr-target-format p) (- target 1))))
                  (depth (vk-depth-format-p vk)))
             (when (= (aref (pr-sampled p) image) 0)
               (present-end-pass p)
               (host-vkp-image-use image 1)
               (setf (aref (pr-sampled p) image) 1))
             (setf (tc-rtt c) (+ (tc-rtt c) 1)
                   (aref (tc-views c) u)
                   (present-view p image vk (vk-value VK_IMAGE_VIEW_TYPE_2D)
                                 (if depth #x03030303 (present-swizzle-word 0 g u 1))
                                 (if depth (vk-value VK_IMAGE_ASPECT_DEPTH_BIT) (vk-value VK_IMAGE_ASPECT_COLOR_BIT))
                                 1 1)
                   (aref (tc-layouts c) u) (if depth (vk-value VK_IMAGE_LAYOUT_DEPTH_STENCIL_READ_ONLY_OPTIMAL)
                                               (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))))
          (t
           (let* ((use (if shadow 1 0)) (entry (present-texture-image p g u use)))
             (if (= entry 0)
                 (setf (aref (tc-views c) u) (present-dummy p kind)
                       (aref (tc-layouts c) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL))
                 (let* ((code (gfx-ref g texture u format)) (vk (aref (tc-vkformat c) (- entry 1)))
                        (by-view (if shadow 0 (present-srgb-by-view code (gfx-ref g texture u srgb)))))
                   (setf (aref (tc-views c) u)
                         (present-view p (aref (tc-image c) (- entry 1)) (if (= by-view 0) vk (vk-srgb-format vk))
                                       (present-view-type g u)
                                       (if shadow #x03030303 (present-swizzle-word code g u 0))
                                       (if (vk-depth-format-p vk) (vk-value VK_IMAGE_ASPECT_DEPTH_BIT)
                                           (vk-value VK_IMAGE_ASPECT_COLOR_BIT))
                                       (gfx-ref g texture u levels) (present-texture-faces g u))
                         ;; a texture, depth or not, is sampled in SHADER_READ_ONLY (host-vkp-image-use)
                         (aref (tc-layouts c) u) (vk-value VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL)))))))
    (setf (aref (tc-samplers c) u) (present-sampler p g u))
    nil))

(defun present-prepare-textures (p rsx mask)
  "the view and sampler of each unit in MASK (bit u: unit u; the programs' samples) for the
   coming draw: call before the rendering is begun"
  (declare (type present p) (type rsx rsx) (type u32 mask))
  (let ((g (rsx-gfx rsx)))
    (dotimes (u (present-units))
      (when (logbitp u mask)
        (present-prepare-unit p g u))))
  nil)

(defun present-bind-textures (p rsx mask)
  "bind the units in MASK (bit u: unit u) of the prepared units for the draw
   (after the pipeline), by the plan the device takes (VK-EMIT-DESCRIPTORS:
   pushed, or a set of the frame's texture pool written and bound)"
  (declare (type present p) (type rsx rsx) (type u32 mask) (ignorable rsx))
  (let ((c *texcache*) (m (logand mask #xFFFFF)))
    (declare (type u32 m))
    (dotimes (u (present-units))
      (when (or (= (aref (tc-views c) u) 0) (= (aref (tc-samplers c) u) 0))
        (setq m (logand m (lognot (ash 1 u))))))
    (let ((writes (vk-texture-writes *present-arena* m (tc-views c) (tc-samplers c) (tc-layouts c) 0)))
      (declare (type (unsigned-byte 64) writes))
      (unless (= writes 0)
        (vk-emit-descriptors *present-arena* (pr-cb p) (pr-layout p) (pr-device p) (host-vkp-texture-pool)
                             (host-vkp-texture-set-layout) (logcount m) writes)))
    (vka-reset *present-arena*)
    nil))

(defun present-texture-view (u)
  "the view bound to unit U for this draw"
  (declare (type u8 u))
  (aref (tc-views *texcache*) u))

(defun present-texture-sampler (u)
  "the sampler bound to unit U for this draw"
  (declare (type u8 u))
  (aref (tc-samplers *texcache*) u))
