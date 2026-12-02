;;;; format.lisp - Vulkan's formats as core texel formats, and every guest format lowered to them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host side of the format match (src/core/texfmt.lisp). Each VkFormat
;;;; of the registry's <formats> (gen/formats.lisp) becomes a core texel
;;;; format whose code is its VkFormat value:
;;;;
;;;;   packed            one little-endian word, components most significant first
;;;;   not packed        one word per component, in memory order
;;;;   block-compressed  a codec named by the class ("BC1_RGBA", "BC2", "BC3", ...)
;;;;   depth/stencil     what a buffer copy of the depth aspect holds (the
;;;;                     spec's "Depth/stencil formats" of buffer-image copies):
;;;;                     D16 a 16-bit word, D24_UNORM_S8_UINT and X8_D24 a
;;;;                     32-bit word with D in bits 0..23, D32 (with S8 or
;;;;                     not) a float; the stencil aspect is not uploaded
;;;;
;;;; The features come from the build's device (<build>/gen/vkformats.lisp,
;;;; XSPE_VK_LIMITS=device). A spec build has no such table: it takes
;;;; *VK-SPEC-FORMAT-SUPPORT*, the formats and features the Vulkan 1.3
;;;; specification requires of every device (its "Required Format Support"
;;;; tables, the conservative subset: one depth format, no BC).
;;;;
;;;; Left out: multi-planar and chroma-subsampled formats, shared-exponent
;;;; E5B9G9R9, and the codecs other than BC. Each format carries the build's
;;;; GPU model's features (support/<model>.lisp, vk-format-feature-p).
;;;;
;;;; Then every guest format registered before this file (a guest ISA's,
;;;; such as src/isa/rsx/format.lisp) is matched, for each use it declares,
;;;; against the host formats that have the feature the use needs:
;;;;
;;;;   :texture  :sampled; a view swizzle is allowed; no :filter costs 128
;;;;   :shadow   :compare (a depth format sampled with a depth compare)
;;;;   :vertex   :vertex; identity component order (vertex input has no swizzle)
;;;;   :color    :color; identity order (a render target's channels are the shader's outputs)
;;;;   :depth    :depth; a guest format with stencil (a field s) and a host without costs 256
;;;;
;;;; and the cheapest plan (TEXFMT-SELECT) is kept. The run-time forms
;;;; below expand to a CASE over the guest codes, built from those plans:
;;;; nothing is decided at run time but which code a register holds.
;;;;
;;;;   (vk-format-of code :texture)       the VkFormat (0: no host format)
;;;;   (vk-format-transform code :vertex) 0 copy, 1 repack, n: swap every n bytes
;;;;   (vk-format-host-bytes code use)    bytes of a host block
;;;;   (vk-texture-channel code c)        the component swizzle (canonical) that
;;;;                                      reads the format's channel C (0..3 = r g b a)
;;;;   (vk-srgb-format vkformat)          its _SRGB sibling, sampled; 0 for none
;;;;   (vk-repack code use reader writer) one block converted: (reader bytes offset)
;;;;                                      reads a guest word, (writer bytes offset value)
;;;;                                      writes a host word; macros of the caller

(in-package :isa.vk)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defparameter *vk-spec-format-support*
    (let ((rt '(:sampled :filter :color :blend :transfer-dst :transfer-src))
          (st '(:sampled :filter :transfer-dst :transfer-src))
          (ft '(:sampled :color :transfer-dst :transfer-src))
          (vx '(:vertex)))
      (append
       (mapcar (lambda (n) (cons n rt))
               '("VK_FORMAT_R8_UNORM" "VK_FORMAT_R8G8_UNORM" "VK_FORMAT_R8G8B8A8_UNORM" "VK_FORMAT_R8G8B8A8_SRGB"
                 "VK_FORMAT_B8G8R8A8_UNORM" "VK_FORMAT_B8G8R8A8_SRGB" "VK_FORMAT_R5G6B5_UNORM_PACK16"
                 "VK_FORMAT_A2B10G10R10_UNORM_PACK32" "VK_FORMAT_R16_SFLOAT" "VK_FORMAT_R16G16_SFLOAT"
                 "VK_FORMAT_R16G16B16A16_SFLOAT"))
       (mapcar (lambda (n) (cons n st))
               '("VK_FORMAT_R8_SNORM" "VK_FORMAT_R8G8_SNORM" "VK_FORMAT_R8G8B8A8_SNORM"
                 "VK_FORMAT_B4G4R4A4_UNORM_PACK16" "VK_FORMAT_A1R5G5B5_UNORM_PACK16"
                 "VK_FORMAT_B10G11R11_UFLOAT_PACK32"))
       (mapcar (lambda (n) (cons n ft))
               '("VK_FORMAT_R32_SFLOAT" "VK_FORMAT_R32G32_SFLOAT" "VK_FORMAT_R32G32B32A32_SFLOAT"))
       '(("VK_FORMAT_D16_UNORM" :sampled :compare :depth :transfer-dst :transfer-src))
       (mapcar (lambda (n) (cons n vx))
               '("VK_FORMAT_R8_UNORM" "VK_FORMAT_R8G8_UNORM" "VK_FORMAT_R8G8B8A8_UNORM"
                 "VK_FORMAT_R8_SNORM" "VK_FORMAT_R8G8_SNORM" "VK_FORMAT_R8G8B8A8_SNORM"
                 "VK_FORMAT_R16_SFLOAT" "VK_FORMAT_R16G16_SFLOAT" "VK_FORMAT_R16G16B16A16_SFLOAT"
                 "VK_FORMAT_R32_SFLOAT" "VK_FORMAT_R32G32_SFLOAT" "VK_FORMAT_R32G32B32_SFLOAT"
                 "VK_FORMAT_R32G32B32A32_SFLOAT"))))
    "(format feature ...) of every Vulkan 1.3 device: the spec build's format table")

  (unless *vk-format-support*
    (setq *vk-format-support* (make-hash-table :test 'equal))
    (dolist (f *vk-spec-format-support*)
      (setf (gethash (car f) *vk-format-support*) (append (gethash (car f) *vk-format-support*) (cdr f))))
    (setf (gethash :model *vk-format-support*) "spec"))

  (defun vk-format-kind (numeric)
    (intern (string-upcase numeric) :isa.vk))

  (defun vk-format-words (name plist)
    "the words of a registry format as the core describes them, or nil to leave it out"
    (let* ((comps (getf plist :components))
           (packed (getf plist :packed))
           (field (lambda (c) (list (intern (first c) :isa.vk) (second c) (vk-format-kind (third c))))))
      (cond ((or (getf plist :chroma) (some #'fourth comps) (search "E5B9G9R9" name)) nil)
            ((string= name "VK_FORMAT_D24_UNORM_S8_UINT")
             (list (list 32 (list (intern "X" :isa.vk) 8 'unorm) (list (intern "D" :isa.vk) 24 'unorm))))
            ((string= name "VK_FORMAT_D32_SFLOAT_S8_UINT")
             (list (list 32 (list (intern "D" :isa.vk) 32 'sfloat))))
            ((some (lambda (c) (string= (first c) "S")) comps) nil)  ; S8_UINT: stencil only
            (packed
             (let ((sum (reduce #'+ (mapcar #'second comps))))
               (cond ((= sum packed) (list (cons packed (mapcar field comps))))
                     ((string= (getf plist :class) "D24")         ; X8_D24: D in the low 24 bits
                      (list (list* packed (list (intern "X" :isa.vk) (- packed sum) 'unorm) (mapcar field comps))))
                     (t nil))))                                  ; R10X6..., one component per word
            ((every (lambda (c) (and (integerp (second c)) (= 0 (mod (second c) 8)))) comps)
             (mapcar (lambda (c) (list (second c) (funcall field c))) comps))
            (t nil))))

  (defun vk-register-formats ()
    "every usable registry format as a host texel format"
    (dolist (f *vk-formats*)
      (let* ((name (car f)) (plist (cdr f)) (code (vk-find-value name nil))
             (features (remove-if-not (lambda (k) (vk-format-feature-p name k))
                                      '(:sampled :filter :compare :color :blend :depth :transfer-dst
                                        :transfer-src :vertex))))
        (when code
          (if (getf plist :compressed)
              (when (string= (getf plist :compressed) "BC")
                (let ((ext (getf plist :extent)))
                  (texfmt-register :name name :code code :host t :codec (getf plist :class)
                                   :block (list (first ext) (second ext) (getf plist :block-size))
                                   :channels (mapcar (lambda (c d)
                                                       (if (find c (getf plist :components) :key #'first
                                                                                            :test #'string=)
                                                           (intern c :isa.vk) d))
                                                     '("R" "G" "B" "A") '(0 0 0 1))
                                   :props (list :features features))))
              (let ((words (vk-format-words name plist)))
                (when words
                  (texfmt-register :name name :code code :host t :words words
                                   :props (list :features features
                                                :stencil (and (find "S" (getf plist :components)
                                                                    :key #'first :test #'string=)
                                                              t))))))))))

  (vk-register-formats)

  (defun vk-host-formats (feature)
    (remove-if-not (lambda (f) (and (tf-host f) (member feature (getf (tf-props f) :features)))) (reverse *texfmts*)))

  (defparameter *vk-use-features*
    '((:texture . :sampled) (:shadow . :compare) (:vertex . :vertex) (:color . :color) (:depth . :depth)))

  (defvar *vk-plans* (make-hash-table :test 'equal) "(code . use) -> plan or :none")

  (defun vk-plan (guest use)
    "the cheapest host plan of GUEST (a texfmt) for USE, or nil"
    (let* ((key (cons (tf-code guest) use)) (p (gethash key *vk-plans*)))
      (if p
          (and (not (eq p :none)) p)
          (let* ((hosts (vk-host-formats (cdr (assoc use *vk-use-features*))))
                 (swizzle (member use '(:texture :shadow :depth)))
                 (best nil) (best-cost 0))
            (dolist (h hosts)
              (let ((plan (texfmt-plan guest h :swizzle swizzle)))
                (when plan
                  (let ((c (+ (texfmt-cost plan)
                              (if (and (eq use :texture) (not (member :filter (getf (tf-props h) :features)))) 128 0)
                              (if (and (eq use :depth) (texfmt-field guest 's) (not (getf (tf-props h) :stencil)))
                                  256 0))))
                    (when (or (null best) (< c best-cost))
                      (setq best plan best-cost c))))))
            (setf (gethash key *vk-plans*) (or best :none))
            best))))

  (defun vk-guest-formats (use)
    "the guest formats that declare USE"
    (remove-if-not (lambda (f) (and (not (tf-host f)) (member use (tf-usage f)))) (reverse *texfmts*)))

  (defun vk-plan-transform (plan)
    (let ((tr (getf plan :transform)))
      (cond ((eq tr :copy) 0) ((eq tr :repack) 1) (t (second tr)))))

  (defun vk-swizzle-code (s)
    (gfx-enum-code 'component-swizzle (intern (symbol-name s) :core))))

;;; ---- the run-time forms ---------------------------------------------------------------------------

;;; ---- the format primitives -------------------------------------------------------------------
;;; Every format is registered now (the guests' before this file, the
;;; hosts' above): the graphics machine's format primitives get their
;;; meaning, the canonical value of a texel (src/core/texfmt.lisp). Each is
;;; matched per format at build time by VK-PLAN for its uses (VK-OP-PLAN,
;;; cost.lisp): texel for :texture and :shadow, vertex-element for :vertex,
;;; write-back (a target's pixel as the guest reads it back) for :color and
;;; :depth. tests/isa/vk/fmtdiff.lisp runs every plan against the meaning.

(define-texfmt-texel)

(defgfxread texel ((format u32) (address u32))
  "the texel of guest format FORMAT at ADDRESS as a texture unit reads it: its canonical value"
  (texfmt-texel format address))

(defgfxread vertex-element ((format u32) (address u32))
  "the vertex attribute element of guest format FORMAT at ADDRESS: its canonical value"
  (texfmt-texel format address))

(defun texel-at (format address pitch width height i j)
  "the canonical value of texel (I, J) of a linear texture, both wrapped (repeat)"
  (declare (type u32 format address pitch width height) (type (signed-byte 32) i j))
  (texfmt-texel format (wrap 32 (+ address (* (mod j height) pitch) (* (mod i width) (texfmt-texel-bytes format))))))

(defun texel-coordinate (c size)
  "the texel space coordinate of the normalized coordinate C (single-float bits) on SIZE texels,
   less half a texel (where linear filtering's four texels start) -> its bits"
  (declare (type u32 c size))
  (fsub :f32 :rne (fmul :f32 :rne c (int-to-f :f32 :rne size)) (fconst :f32 0.5)))

(defgfxread sample-nearest ((format u32) (address u32) (pitch u32) (width u32) (height u32) (u u32) (v u32))
  "a linear texture of FORMAT at ADDRESS (PITCH bytes a row, WIDTH x HEIGHT texels) sampled at the
   normalized coordinates U V (single-float bits) with the nearest filter, repeated: the texel
   whose square holds the point"
  (texel-at format address pitch width height
            (fcvt-to-int :f32 :rdn (fmul :f32 :rne u (int-to-f :f32 :rne width)) -1073741824 1073741823)
            (fcvt-to-int :f32 :rdn (fmul :f32 :rne v (int-to-f :f32 :rne height)) -1073741824 1073741823)))

(defgfxread sample-linear ((format u32) (address u32) (pitch u32) (width u32) (height u32) (u u32) (v u32)
                           (bits u8))
  "the same texture sampled with the linear filter: the four texels around the point weighted by
   its position among their centres, each weight's fraction rounded to BITS bits as Vulkan allows
   (subTexelPrecisionBits: the spec's 4 for 1.3, 8 for 1.4) -> each channel
   (1-a)(1-b) t00 + a(1-b) t10 + (1-a)b t01 + ab t11, in single floats"
  (let* ((x (texel-coordinate u width)) (y (texel-coordinate v height))
         (i (fcvt-to-int :f32 :rdn x -1073741824 1073741823))
         (j (fcvt-to-int :f32 :rdn y -1073741824 1073741823))
         (steps (int-to-f :f32 :rne (ash 1 bits)))
         (a (fdiv :f32 :rne (fround-int :f32 :rne (fmul :f32 :rne (fsub :f32 :rne x (int-to-f :f32 :rne i)) steps)) steps))
         (b (fdiv :f32 :rne (fround-int :f32 :rne (fmul :f32 :rne (fsub :f32 :rne y (int-to-f :f32 :rne j)) steps)) steps))
         (na (fsub :f32 :rne (fconst :f32 1.0) a)) (nb (fsub :f32 :rne (fconst :f32 1.0) b))
         (t00 (texel-at format address pitch width height i j))
         (t10 (texel-at format address pitch width height (+ i 1) j))
         (t01 (texel-at format address pitch width height i (+ j 1)))
         (t11 (texel-at format address pitch width height (+ i 1) (+ j 1))))
    (fmap (p q r s)
          (fadd :f32 :rne
                (fadd :f32 :rne (fmul :f32 :rne (fmul :f32 :rne na nb) p) (fmul :f32 :rne (fmul :f32 :rne a nb) q))
                (fadd :f32 :rne (fmul :f32 :rne (fmul :f32 :rne na b) r) (fmul :f32 :rne (fmul :f32 :rne a b) s)))
          t00 t10 t01 t11)))

(defgfxread write-back ((format u32) (address u32))
  "a render target's pixel of guest surface format FORMAT, stored at ADDRESS, as the guest
   reads it back: its canonical value"
  (texfmt-texel format address))

(defmacro vk-plan-case (code use fn &optional (otherwise 0))
  "a CASE over the guest codes of USE: (funcall FN guest plan) for each that has a host plan"
  `(case ,code
     ,@(loop for g in (vk-guest-formats use)
             for p = (vk-plan g use)
             when p collect `(,(tf-code g) ,(funcall fn g p)))
     (otherwise ,otherwise)))

(defmacro vk-format-of (code use)
  "the VkFormat that guest format CODE becomes for USE, 0 when there is none"
  `(vk-plan-case ,code ,use ,(lambda (g p) (declare (ignore g)) (tf-code (getf p :host)))))

(defmacro vk-format-transform (code use)
  "how guest bytes become host bytes: 0 copy, 1 repack, n swap every n bytes"
  `(vk-plan-case ,code ,use ,(lambda (g p) (declare (ignore g)) (vk-plan-transform p))))

(defmacro vk-format-host-bytes (code use)
  "the bytes of a host block of guest format CODE's plan for USE"
  `(vk-plan-case ,code ,use ,(lambda (g p) (declare (ignore g)) (texfmt-block-bytes (getf p :host)))))

(defmacro vk-texture-channel (code c)
  "the canonical component swizzle of the host view that reads channel C (0..3 = r g b a) of
   texture format CODE"
  `(vk-plan-case ,code :texture
                 ,(lambda (g p)
                    (let ((s (mapcar #'vk-swizzle-code (texfmt-swizzle g p))))
                      `(case ,c (0 ,(first s)) (1 ,(second s)) (2 ,(third s)) (otherwise ,(fourth s)))))))

(defmacro vk-repack (code use reader writer)
  "one block of guest format CODE converted for USE into its host format (repack plans only)"
  `(vk-plan-case ,code ,use
                 ,(lambda (g p)
                    (if (eq (getf p :transform) :repack)
                        (texfmt-repack-form g p (lambda (n o) `(,reader ,n ,o))
                                            (lambda (n o v) `(,writer ,n ,o ,v)))
                        nil))
                 nil))

(defmacro vk-srgb-format (vkformat)
  "the sampled _SRGB sibling of VKFORMAT, 0 for none"
  `(case ,vkformat
     ,@(loop for f in *texfmts*
             for name = (and (tf-host f) (tf-name f))
             for s = (and name (search "_UNORM" name))
             for srgb = (and s (concatenate 'string (subseq name 0 s) "_SRGB" (subseq name (+ s 6))))
             for sf = (and srgb (texfmt-find srgb nil))
             when (and sf (member :sampled (getf (tf-props sf) :features)))
               collect `(,(tf-code f) ,(tf-code sf)))
     (otherwise 0)))

(defmacro vk-depth-format-p (vkformat)
  "is VKFORMAT a depth (or depth/stencil) format?"
  `(case ,vkformat
     (,(mapcar (lambda (n) (vk-find-value n))
               '("VK_FORMAT_D16_UNORM" "VK_FORMAT_X8_D24_UNORM_PACK32" "VK_FORMAT_D32_SFLOAT"
                 "VK_FORMAT_D16_UNORM_S8_UINT" "VK_FORMAT_D24_UNORM_S8_UINT" "VK_FORMAT_D32_SFLOAT_S8_UINT"))
      t)
     (otherwise nil)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vk-format-report (&optional (stream *standard-output*))
    "every guest format's plan per use: host, transform, cost, view swizzle"
    (dolist (use '(:texture :shadow :vertex :color :depth))
      (dolist (g (vk-guest-formats use))
        (let ((p (vk-plan g use)))
          (format stream "~(~A~) ~(~A~) #x~X -> ~A~%" use (tf-name g) (tf-code g)
                  (if p
                      (format nil "~A ~(~S~) cost ~A~@[ swizzle ~(~{~A~^ ~}~)~]"
                              (tf-name (getf p :host)) (getf p :transform) (texfmt-cost p)
                              (and (member use '(:texture :shadow)) (texfmt-swizzle g p)))
                      "none")))))))
