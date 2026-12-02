;;;; gfx.lisp - the abstract graphics state: one model of rasterization for every GPU, guest or host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GPU command stream, a guest's (the RSX's NV4097 methods, the PS1
;;;; GPU's GP0 commands, the GS's register writes) or a host's (Vulkan's
;;;; vkCmd*), is described by its effect on one abstract graphics state:
;;;; the fixed-function configuration a draw sees, plus the bindings and the
;;;; events (draws, clears). Every side spells an effect the same way, so
;;;; ctil can match a guest's state change against the Vulkan commands that
;;;; make it and pick the cheapest (cost.lisp): a dynamic-state command, a
;;;; pipeline switch, or a variant of the presenter's own shaders (a field
;;;; Vulkan has no fixed function for). One presenter (src/present) draws
;;;; whatever GPU wrote the state. It is in the core because guests and
;;;; hosts share it; docs/gfx.md is the model in prose, each concept with
;;;; the GPUs that have it.
;;;;
;;;;   (setf (gs depth test) 1)                 ; a field of a group
;;;;   (setf (gs viewport 0 min-depth) 0.0)     ; a field of element i of an indexed group
;;;;   (setf (gs viewport count) 1)             ; the element count of a counted group
;;;;   (gfx-ref state depth compare)            ; the same, on an explicit state
;;;;   (gfx-code compare-op less-or-equal)      ; a canonical enumerant: 3
;;;;
;;;; GS reads the variable GFX, which the bodies of DEFVK (and of the RSX
;;;; methods) bind to the state they change.
;;;;
;;;; The graphics machine is declared as an ISA is (docs/gfx.md, "The
;;;; machine"): DEFGPU names it and its state type, every field of the state
;;;; is a register of DEFREGS (FIND-REGS 'GFX: file GROUP-FIELD, a count for
;;;; an indexed group, the width of its type; an f32 register holds a
;;;; single-float), and its operations are DEFGFXOPs: draw, clear and flip,
;;;; each a function GFX-<OP> of the state whose body is its meaning. A guest
;;;; front calls them; a host command's DEFVK that calls one is matched to
;;;; it (src/isa/vk/cost.lisp, VK-OP-PLAN).
;;;;
;;;; Enumerations are canonical, not any API's: DEFGFXENUM numbers its names
;;;; from 0. Where Vulkan has the concept the names are Vulkan's (suffix of
;;;; the enumerant, hyphenated) in Vulkan's order, so Vulkan values map by
;;;; identity; concepts Vulkan lacks (the RSX's quads and polygons, the PS1's
;;;; and the GS's rectangles) come after.
;;;; Formats (texture, vertex attribute, render target) are canonical format
;;;; codes (texfmt.lisp): a host format's is its VkFormat value, a guest
;;;; format's #x10000 and above; a host lowers a guest's to its own
;;;; (src/isa/vk/format.lisp). Floats are single-floats, booleans u1, objects
;;;; (buffers, views, pipelines, programs) u64 identities.
;;;;
;;;; Group options:
;;;;   :index n   n elements, (gs group i field)
;;;;   :count t   also (gs group count): how many elements are in use
;;;;   :binding t bound by commands (buffers, views, sets), never by a pipeline
;;;;   :event t   the last event of its kind and a serial number, not state
;;;;   :part p    the pipeline part that holds it: :vertex-input,
;;;;              :pre-rasterization, :fragment-shader, :fragment-output or
;;;;              :shaders (Vulkan's graphics pipeline library split)

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defstruct (gfx-field (:conc-name gff-))
    group name     ; symbols: (gs group name)
    slot           ; the GFX struct slot: GROUP-NAME
    type           ; u1 u4 u8 u16 u32 u64 s32 f32 or (enum kind)
    index          ; the group's element count, or nil
    count          ; t for a group's count field
    binding event part default)

  ;; DEFGFXSTATE's expansion holds field descriptors as constants: a file
  ;; compiler (ECL's compile-file) needs to know how to save them. ctil never
  ;; compiles to files and has no CLOS.
  #-ctil
  (defmethod make-load-form ((f gfx-field) &optional env)
    (make-load-form-saving-slots f :environment env))

  (defvar *gfx-enums* nil "((kind name ...) ...): canonical enumerations, codes by position")
  (defvar *gfx-fields* nil "every gfx-field, in definition order")

  ;; kinds, groups and fields are matched by name: the RSX and Vulkan areas
  ;; spell them in their own packages
  (defun gfx-enum-names (kind)
    (or (cdr (assoc (symbol-name kind) *gfx-enums* :key #'symbol-name :test #'string=))
        (error "unknown graphics enumeration ~S" kind)))

  (defun gfx-enum-code (kind name)
    (or (position name (gfx-enum-names kind) :test #'string= :key #'symbol-name)
        (error "~S is not a ~S" name kind)))

  (defun gfx-sym (&rest parts)
    (intern (format nil "~{~A~^-~}" (mapcar (lambda (p) (if (symbolp p) (symbol-name p) p)) parts))
            :core))

  (defun gfx-find-field (group name)
    (or (find-if (lambda (f) (and (string= (symbol-name (gff-group f)) (symbol-name group))
                                  (string= (symbol-name (gff-name f)) (symbol-name name))))
                 *gfx-fields*)
        (error "the graphics state has no field ~A ~A" group name)))

  (defun gfx-lisp-type (type)
    (cond ((consp type) 'u8)
          ((eq type 'f32) 'single-float)
          (t type)))

  (defun gfx-type-width (type)
    "the bits of a field of TYPE"
    (let ((n (and (symbolp type) (symbol-name type))))
      (cond ((consp type) 8)                            ; an enumeration's code
            ((and n (> (length n) 1) (find (char n 0) "USF") (every #'digit-char-p (subseq n 1)))
             (parse-integer n :start 1))
            (t (error "no width for the graphics field type ~S" type)))))

  (defun gfx-reg-spec (f)
    "F as a DEFREGS register file: GROUP-FIELD, the group's elements as its count"
    `(,(gff-slot f) :count ,(and (gff-index f) (not (gff-count f)) (gff-index f))
                    :width ,(gfx-type-width (gff-type f)) :slot ,(gfx-sym 'gfx (gff-slot f))
                    :doc ,(format nil "~(~A ~A~)" (gff-group f) (gff-name f))))

  (defun gfx-slot-spec (f)
    (let* ((elt (gfx-lisp-type (gff-type f)))
           (init (or (gff-default f) (if (eq elt 'single-float) 0.0 0))))
      (if (and (gff-index f) (not (gff-count f)))
          `(,(gff-slot f) (make-array ,(gff-index f) :element-type ',elt :initial-element ,init)
            :type (simple-array ,elt (,(gff-index f))))
          `(,(gff-slot f) ,init :type ,elt)))))

(defmacro defgfxenum (kind &rest names)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *gfx-enums* (append (remove ',kind *gfx-enums* :key #'car) (list '(,kind ,@names))))
     ',kind))

(defmacro gfx-code (kind name)
  "the canonical code of enumerant NAME of KIND"
  (gfx-enum-code kind name))

;; (defgfxstate (group (options...) (field type [default]) ...) ...)
(defmacro defgfxstate (&rest groups)
  (let ((fields nil))
    (dolist (g groups)
      (destructuring-bind (group options &rest specs) g
        (let ((index (getf options :index)))
          (dolist (s specs)
            (push (make-gfx-field :group group :name (first s) :slot (gfx-sym group (first s))
                                  :type (second s) :index index :default (third s)
                                  :binding (getf options :binding) :event (getf options :event)
                                  :part (getf options :part))
                  fields))
          (when (getf options :count)
            (push (make-gfx-field :group group :name 'count :slot (gfx-sym group 'count) :type 'u8
                                  :index index :count t :binding (getf options :binding)
                                  :part (getf options :part))
                  fields)))))
    (setq fields (nreverse fields))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *gfx-fields* ',fields))
       (defstruct (gfx (:conc-name gfx-))
         ,@(mapcar #'gfx-slot-spec fields))
       (defregs gfx ,@(mapcar #'gfx-reg-spec fields)))))

;; (gfx-ref state group field), (gfx-ref state group i field), (gfx-ref state group count)
(defmacro gfx-ref (state group &rest index-and-field)
  (let* ((field (car (last index-and-field)))
         (index (butlast index-and-field))
         (f (gfx-find-field group field)))
    (cond ((or (gff-count f) (null (gff-index f)))
           (when index (error "~A ~A is not indexed" group field))
           `(,(gfx-sym 'gfx (gff-slot f)) ,state))
          (t
           (unless index (error "~A ~A wants an element index" group field))
           `(aref (,(gfx-sym 'gfx (gff-slot f)) ,state) ,(car index))))))

(defmacro gs (group &rest index-and-field)
  "a field of the graphics state GFX: (gs depth test), (gs viewport i x), (gs viewport count)"
  `(gfx-ref gfx ,group ,@index-and-field))

;;; ---- the vocabulary --------------------------------------------------------------------------------

(defgfxenum topology
  point-list line-list line-strip triangle-list triangle-strip triangle-fan
  line-list-with-adjacency line-strip-with-adjacency triangle-list-with-adjacency
  triangle-strip-with-adjacency patch-list
  quad-list quad-strip polygon line-loop                ; the RSX's, not Vulkan's
  rectangle-list)                                       ; 2 opposite corners, axis-aligned: the GS's sprite, the PS1's rectangles
(defgfxenum cull-mode none front back front-and-back)  ; bit 0 front, bit 1 back
(defgfxenum front-face counter-clockwise clockwise)
(defgfxenum polygon-mode fill line point)
(defgfxenum provoking-vertex first-vertex last-vertex)
(defgfxenum compare-op never less equal less-or-equal greater not-equal greater-or-equal always)
(defgfxenum stencil-op keep zero replace increment-and-clamp decrement-and-clamp invert
  increment-and-wrap decrement-and-wrap)
(defgfxenum blend-factor zero one src-color one-minus-src-color dst-color one-minus-dst-color
  src-alpha one-minus-src-alpha dst-alpha one-minus-dst-alpha constant-color
  one-minus-constant-color constant-alpha one-minus-constant-alpha src-alpha-saturate
  src1-color one-minus-src1-color src1-alpha one-minus-src1-alpha)
(defgfxenum blend-op add subtract reverse-subtract min max
  add-signed reverse-add-signed reverse-subtract-signed) ; the RSX's: (x - 0.5) terms, see src/isa/rsx
(defgfxenum shade-model smooth flat)                    ; RSX; Vulkan: flat interpolation in the shader
(defgfxenum logic-op clear and and-reverse copy and-inverted no-op xor or nor equivalent invert
  or-reverse copy-inverted or-inverted nand set)
(defgfxenum index-type uint16 uint32 uint8)
(defgfxenum input-rate vertex instance)
(defgfxenum draw-kind direct indexed indirect indexed-indirect)
;; textures and samplers
(defgfxenum texture-kind none d2 d3 cube d2-shadow cube-shadow) ; 1D is d2 with height 1
;; texfmt.lisp: rows, Z order, the GS's local memory (by the format's size; -s PSMCT16S's block
;; order, -z the Z formats' blocks, -zs PSMZ16S's)
(defgfxenum texture-layout linear morton gs-swizzle gs-swizzle-s gs-swizzle-z gs-swizzle-zs)
(defgfxenum component-swizzle identity zero one r g b a)
(defgfxenum address-mode repeat mirrored-repeat clamp-to-edge clamp-to-border mirror-clamp-to-edge
  clamp mirror-once-clamp-to-border mirror-once-clamp    ; the RSX's (GL's CLAMP, mirror once)
  region-clamp region-repeat)                           ; the GS's CLAMP, the PS1's texture window: see sampler
(defgfxenum filter nearest linear convolution)          ; convolution: the RSX's quincunx/gaussian
(defgfxenum mipmap-mode nearest linear none)            ; none: level 0 only (RSX, GL's non-mip filters)
;; how primitives cover pixels and attributes interpolate: Vulkan's (pixel centres, the top-left
;; rule, perspective-correct); the PS1's (spans stepped by a 16.16 DDA from the top vertex, pixels
;; whose top-left corner is inside, attributes in 20.12 from the first vertex:
;; src/isa/psxgpu/raster.lisp); the GS's (pixel corners in 12.4, the top-left rule: src/isa/gs/draw.lisp)
(defgfxenum raster-rules vulkan psx-spans gs-corners)
;; what a texel does to the fragment's colour Cf (the GS's TFX, the PS1's raw and modulated textures):
;; modulate Ct * Cf / 128 (saturated), decal Ct, highlight Ct * Cf / 128 + Af, highlight2 the same
;; with the texel's alpha; channels as integers (128 is 1.0)
(defgfxenum texture-function modulate decal highlight highlight2)
;; the combine equation's operands: colours A B D, the factor C (below)
(defgfxenum combine-color source destination zero)
(defgfxenum combine-alpha source destination fixed)
;; which pixels the combine applies to: all, or those whose source alpha's top bit is set (the
;; GS's PABE; the PS1's textured pixels, whose texel's bit 15 is that bit)
(defgfxenum combine-select all source-alpha-msb)
;; what a pixel that fails the alpha test still writes (the GS's AFAIL): nothing, the colour
;; only, the depth only, the colour but not its alpha
(defgfxenum alpha-fail keep color-only depth-only rgb-only)

(defgfxstate
  ;; what is drawn
  (primitive (:part :vertex-input)
    (topology (enum topology)) (restart u1) (restart-index u32 #xFFFFFFFF) (patch-points u8))
  (program (:part :shaders)                             ; shader identities
    (vertex u64) (fragment u64))
  (vertex-binding (:index 16 :count t :part :vertex-input)
    (stride u32) (input-rate (enum input-rate)) (divisor u32 1))
  (vertex-attribute (:index 16 :part :vertex-input)     ; element i = shader location i
    (enable u1) (binding u8) (format u32) (offset u32))
  ;; where it lands
  (viewport (:index 16 :count t :part :pre-rasterization)
    (x f32) (y f32) (width f32) (height f32) (min-depth f32) (max-depth f32 1.0))
  (scissor (:index 16 :count t :part :pre-rasterization)
    (x s32) (y s32) (width u32) (height u32))
  (raster (:part :pre-rasterization)
    (discard u1) (depth-clamp u1) (depth-clip u1 1)
    (cull-mode (enum cull-mode)) (front-face (enum front-face))
    (polygon-mode-front (enum polygon-mode)) (polygon-mode-back (enum polygon-mode))
    (line-width f32 1.0) (provoking-vertex (enum provoking-vertex))
    (line-stipple u1) (line-stipple-factor u32 1) (line-stipple-pattern u16 #xFFFF)
    (shade-model (enum shade-model)) (point-size f32 1.0)  ; Vulkan: both in the shaders
    (rules (enum raster-rules))                         ; coverage and interpolation
    (dither u1)                                         ; the dither matrix added before a narrow target
    (line-skip u8))                                     ; 0 every line, 2 even lines skipped, 3 odd (GS SCANMSK)
  ;; the coordinates of immediate vertices (below): OFFSET is what the GPU
  ;; adds to a vertex as it receives it (the PS1's drawing offset; the GS's
  ;; XYOFFSET, negated), already added to IMMEDIATE's x and y; positions
  ;; have XY-FRACTION fractional bits (PS1 0, GS 4), texel coordinates
  ;; UV-FRACTION; PERSPECTIVE: textures are addressed by S T Q instead
  (coordinates (:part :pre-rasterization)
    (offset-x s32) (offset-y s32) (xy-fraction u8) (uv-fraction u8) (perspective u1))
  (depth-bias (:part :pre-rasterization)
    (enable u1) (constant f32) (clamp f32) (slope f32))
  ;; per-fragment tests
  (depth (:part :fragment-shader)
    (test u1) (write u1) (compare (enum compare-op)) (bounds-test u1) (bounds-min f32) (bounds-max f32 1.0))
  (stencil (:part :fragment-shader)
    (test u1))
  (alpha-test (:part :fragment-shader)                  ; RSX; Vulkan: a discard in the fragment shader
    (enable u1) (compare (enum compare-op) 7) (reference f32) (fail (enum alpha-fail)))
  (stencil-face (:index 2 :part :fragment-shader)      ; element 0 front, 1 back
    (fail-op (enum stencil-op)) (pass-op (enum stencil-op)) (depth-fail-op (enum stencil-op))
    (compare (enum compare-op)) (compare-mask u32 #xFF) (write-mask u32 #xFF) (reference u32))
  (multisample (:part :fragment-output)
    (samples u8 1) (sample-mask u32 #xFFFFFFFF) (alpha-to-coverage u1) (alpha-to-one u1))
  ;; colour output
  (blend (:index 8 :count t :part :fragment-output)    ; element i = colour attachment i
    (enable u1)
    (src-color (enum blend-factor) 1) (dst-color (enum blend-factor)) (color-op (enum blend-op))
    (src-alpha (enum blend-factor) 1) (dst-alpha (enum blend-factor)) (alpha-op (enum blend-op))
    (write-mask u4 #xF) (write-enable u1 1)              ; mask bits: 0 R, 1 G, 2 B, 3 A
    (write-bits u32 #xFFFFFFFF))                         ; the stored pixel's bits a draw may change (GS FBMSK)
  (blend-constant (:part :fragment-output)
    (r f32) (g f32) (b f32) (a f32))
  (logic-op (:part :fragment-output)
    (enable u1) (op (enum logic-op) 3))
  ;; the PS1's and the GS's blending, on colour target 0's channels as
  ;; stored (5 bits in the PS1's VRAM, 8 in the GS's 32-bit buffers):
  ;; ((A - B) * C >> 7) + D, C an alpha where 128 is 1.0 (FIXED for the
  ;; constant), then clamped to the channel's range (CLAMP 1) or wrapped to
  ;; it (0, the GS's COLCLAMP off). The PS1's four semi-transparency modes
  ;; are its cases: B/2+F/2 (source destination fixed 64 destination), B+F
  ;; (source zero fixed 128 destination), B-F (zero source fixed 128
  ;; destination), B+F/4 (source zero fixed 32 destination). SELECT: every
  ;; pixel, or only those whose source alpha's top bit is set.
  (combine (:part :fragment-output)
    (enable u1) (a (enum combine-color)) (b (enum combine-color) 1) (c (enum combine-alpha))
    (d (enum combine-color) 1) (fixed u8 128) (select (enum combine-select)) (clamp u1 1))
  ;; the mask bit: the top bit of a stored pixel's alpha (the PS1's bit 15,
  ;; the GS's alpha MSB). FORCE sets it in every pixel written (the PS1's
  ;; GP0(E6h) bit 0, the GS's FBA); with TEST a pixel is written only where
  ;; the destination's bit is PASS (the PS1's check: 0; the GS's DATE, DATM)
  (mask-bit (:part :fragment-output)
    (force u1) (test u1) (pass u1))
  ;; added to the 8-bit channels before they are narrowed to the target's,
  ;; when RASTER DITHER is on: element x + 4y for pixel (x mod 4, y mod 4)
  (dither-matrix (:index 16 :part :fragment-output)
    (value s8))
  ;; fog: the colour mixed with by a vertex's FOG (255 none: the GS's)
  (fog (:part :fragment-shader)
    (enable u1) (r u8) (g u8) (b u8))
  ;; render targets: formats belong to the pipeline, views and area to the pass.
  ;; ADDRESS fields are guest memory (an RSX surface or buffer lives at an
  ;; effective address; 0 for none); views and buffers are host identities.
  ;; A run-time cache relates the two.
  (color-target (:index 8 :count t :part :fragment-output)
    (format u32))
  (depth-target (:part :fragment-output)
    (format u32) (stencil-format u32))
  ;; LAYOUT is how a target lies in guest memory (texfmt.lisp): PITCH is
  ;; the bytes between rows (linear), or the width in pixels (gs-swizzle)
  (attachment (:index 8 :binding t)
    (view u64) (address u64) (pitch u32) (layout (enum texture-layout)))
  (depth-attachment (:binding t)
    (view u64) (stencil-view u64) (address u64) (pitch u32) (layout (enum texture-layout)))
  (pass (:binding t)
    (active u1) (x s32) (y s32) (width u32) (height u32) (layers u32 1))
  ;; bindings
  (pipeline (:binding t)
    (handle u64))
  (vertex-buffer (:index 16 :binding t)                ; FREQUENCY and MODULO: the RSX's, vertex v
    (buffer u64) (offset u64) (size u64) (address u64)  ; reads element v / f (or v mod f with modulo)
    (frequency u32) (modulo u1))
  (index (:binding t)
    (buffer u64) (offset u64) (size u64) (type (enum index-type)) (address u64))
  (descriptor-set (:index 8 :binding t)
    (handle u64))
  ;; textures: element i is texture unit i (a guest's numbering; the RSX:
  ;; 0..15 fragment, 16..19 vertex). FORMAT is a format code, ADDRESS guest
  ;; memory; the swizzle selects, for each output R G B A, a channel of the
  ;; format (r g b a: the format's own channels) or a constant. CONTROL is
  ;; what the shader must do that no view can (src/present/README.md).
  ;; An indexed format (texfmt.lisp: index4, index8...) looks its texels up
  ;; in a CLUT of CLUT-FORMAT at CLUT-ADDRESS (CLUT-LAYOUT, CLUT-PITCH),
  ;; from entry CLUT-OFFSET (the GS's CLUT buffer: where it was loaded
  ;; from). FUNCTION and USE-ALPHA say what the texel does to the colour
  ;; (USE-ALPHA 0: the alpha stays the fragment's, the GS's TCC);
  ;; ZERO-DISCARD: a texel stored as 0 is not drawn (the PS1's); a texel
  ;; without alpha gets ALPHA1, or ALPHA0 for a clear 1-bit alpha, and with
  ;; BLACK-CLEAR 0 when its colour is black (the GS's TEXA)
  (texture (:index 20 :binding t)
    (enable u1) (kind (enum texture-kind)) (format u32) (address u64) (layout (enum texture-layout))
    (pitch u32) (width u16) (height u16) (depth u16 1) (levels u8 1) (border u1)
    (swizzle-r (enum component-swizzle) 4) (swizzle-g (enum component-swizzle) 5)
    (swizzle-b (enum component-swizzle) 6) (swizzle-a (enum component-swizzle) 7)
    (srgb u4) (unnormalized u1) (control u16)
    (clut-format u32) (clut-address u64) (clut-layout (enum texture-layout)) (clut-pitch u32)
    (clut-offset u16) (function (enum texture-function) 1) (use-alpha u1 1) (zero-discard u1)
    (alpha0 u8) (alpha1 u8 #x80) (black-clear u1))
  (sampler (:index 20 :binding t)                       ; element i samples texture i
    (address-u (enum address-mode)) (address-v (enum address-mode)) (address-w (enum address-mode))
    (min-filter (enum filter)) (mag-filter (enum filter)) (mipmap-mode (enum mipmap-mode))
    (lod-bias f32) (min-lod f32) (max-lod f32 1000.0) (anisotropy f32 1.0)
    (compare-enable u1) (compare (enum compare-op))
    (border-r f32) (border-g f32) (border-b f32) (border-a f32)
    ;; region-clamp: coordinates clamp to [U0, U1] (texels); region-repeat:
    ;; u becomes (u AND U0) OR U1 (the GS's CLAMP; the PS1's texture window:
    ;; U0 = NOT mask, U1 = offset AND mask)
    (region-u0 u16) (region-u1 u16) (region-v0 u16) (region-v1 u16))
  ;; immediate vertices: those of a primitive a GPU receives one by one (the
  ;; PS1's, the GS's), not in vertex buffers. Positions as COORDINATES says,
  ;; offset added; COLOR #xAABBGGRR; U V texel coordinates (UV-FRACTION),
  ;; S T Q when COORDINATES PERSPECTIVE; FOG 255 no fog. COUNT of them make
  ;; the next draw (PRIMITIVE TOPOLOGY).
  (immediate (:index 4 :count t :binding t)
    (x s32) (y s32) (z u32) (color u32) (u s32) (v s32) (s f32) (tt f32) (q f32 1.0) (fog u8 255))
  ;; events
  (draw (:event t)
    (serial u32) (kind (enum draw-kind)) (count u32) (instances u32) (first u32) (vertex-offset s32)
    (first-instance u32) (buffer u64) (offset u64) (draw-count u32) (stride u32))
  (clear (:event t)
    (serial u32) (aspects u4)                           ; bit 0 colour, 1 depth, 2 stencil
    (write-mask u4 #xF)                                 ; colour channels written (RSX), bits R G B A
    (attachment u8) (r f32) (g f32) (b f32) (a f32) (depth f32) (stencil u32)
    (x s32) (y s32) (width u32) (height u32))
  (flip (:event t)                                      ; an image shown: display buffer BUFFER
    (serial u32) (buffer u8) (address u64) (width u32) (height u32) (pitch u32) (format u32)))

;;; ---- for matchers ----------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (gfx-op (:conc-name gop-))
    name           ; the operation: draw, clear, flip...
    fn             ; its function GFX-<NAME>, of the state and PARAMS
    params         ; ((name type) ...), after the state (implicit)
    body           ; its meaning, unexpanded (GS forms on the state GFX)
    writes         ; the (group field) pairs it assigns
    doc)

  (defvar *gfx-ops* nil "the graphics machine's operations (DEFGFXOP), in definition order")

  (defun gfx-op (name &optional (errorp t))
    "the operation NAME (any package) of the graphics machine"
    (or (find (symbol-name name) *gfx-ops* :key (lambda (o) (symbol-name (gop-name o))) :test #'string=)
        (and errorp (error "the graphics machine has no operation ~S (DEFGFXOP)" name))))

  (defun gfx-op-of-fn (fn)
    "the operation whose function is FN, or nil"
    (and (symbolp fn) (find fn *gfx-ops* :key #'gop-fn)))

  (defun gfx-collect-writes (body)
    "the (group field) pairs that BODY assigns with (setf (gs ...) ...), (incf (gs ...)) or
     (decf (gs ...)), or through a call of an operation (GFX-DRAW ...), in order of first appearance"
    (let ((out nil))
      (labels ((note (place)
                 (when (and (consp place) (eq (car place) 'gs))
                   (pushnew (list (second place) (car (last place))) out :test #'equal)))
               (walk (x)
                 (when (consp x)
                   (case (car x)
                     (setf (do ((places (cdr x) (cddr places))) ((null places)) (note (car places))))
                     ((incf decf) (note (second x))))
                   (let ((op (gfx-op-of-fn (car x))))
                     (when op
                       (dolist (w (gop-writes op)) (pushnew w out :test #'equal))))
                   (mapc #'walk x))))
        (walk body))
      (nreverse out))))

;; the accessors DEFGFXSTATE made (gfx-<group>-<field>) are part of the vocabulary
(eval-when (:compile-toplevel :load-toplevel :execute)
  (export (mapcar (lambda (f) (gfx-sym 'gfx (gff-slot f))) *gfx-fields*) :core))

;;; ---- the machine and its operations ---------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (gpu-info (:conc-name gpu-))
    name state doc)

  (defvar *gpus* nil "the graphics machines (DEFGPU)")

  (defun find-gpu (name)
    (or (find (symbol-name name) *gpus* :key (lambda (g) (symbol-name (gpu-name g))) :test #'string=)
        (error "unknown graphics machine ~S (DEFGPU)" name))))

(defmacro defgpu (name &key state doc)
  "declare the graphics machine NAME: its state type STATE (registers: DEFREGS)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *gpus* (append (remove ',name *gpus* :key #'gpu-name)
                          (list (make-gpu-info :name ',name :state ',state :doc ,doc))))
     ',name))

;; (defgfxop name ((param type) ...) "doc" body...): an operation of the
;; graphics machine, the function (GFX-<NAME> gfx param...) -> nil; BODY
;; changes the state GFX with GS forms (or calls another operation)
(defmacro defgfxop (name params &body body)
  (let ((doc (and (stringp (car body)) (cdr body) (car body)))
        (fn (gfx-sym 'gfx name)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *gfx-ops* (append (remove ',name *gfx-ops* :key #'gop-name)
                                 (list (make-gfx-op :name ',name :fn ',fn :params ',params :body ',body
                                                    :writes (gfx-collect-writes ',body) :doc ,doc)))))
       (defun ,fn (gfx ,@(mapcar #'first params))
         ,@(and doc (list doc))
         (declare (type gfx gfx) ,@(mapcar (lambda (p) `(type ,(gfx-lisp-type (second p)) ,(first p))) params))
         ,@(if doc (cdr body) body)
         nil))))

;; (defgfxread name ((param type) ...) "doc" body...): a primitive of the graphics
;; machine that reads (guest memory, through the state's formats) rather than
;; changes the state: the function (GFX-<NAME> gfx param...) -> BODY's value, its
;; meaning. Its host side is matched per format (vk-op-plan's format operations).
(defmacro defgfxread (name params &body body)
  (let ((doc (and (stringp (car body)) (cdr body) (car body)))
        (fn (gfx-sym 'gfx name)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (setq *gfx-ops* (append (remove ',name *gfx-ops* :key #'gop-name)
                                 (list (make-gfx-op :name ',name :fn ',fn :params ',params :body ',body
                                                    :writes nil :doc ,doc)))))
       (defun ,fn (gfx ,@(mapcar #'first params))
         ,@(and doc (list doc))
         (declare (type gfx gfx) (ignorable gfx)
                  ,@(mapcar (lambda (p) `(type ,(gfx-lisp-type (second p)) ,(first p))) params))
         ,@(if doc (cdr body) body)))))

(defgpu gfx :state gfx :doc "the abstract graphics machine every GPU, guest or host, is described by")

(defgfxop draw ((kind (enum draw-kind)) (count u32) (instances u32) (first u32) (vertex-offset s32)
                (first-instance u32))
  "A draw of COUNT vertices (or indices) and INSTANCES instances with the current state"
  (setf (gs draw kind) kind (gs draw count) count (gs draw instances) instances (gs draw first) first
        (gs draw vertex-offset) vertex-offset (gs draw first-instance) first-instance)
  (setf (gs draw serial) (wrap 32 (+ (gs draw serial) 1))))

(defgfxop draw-indirect ((kind (enum draw-kind)) (buffer u64) (offset u64) (draw-count u32) (stride u32))
  "DRAW-COUNT draws whose parameters are read from BUFFER at OFFSET, STRIDE apart"
  (setf (gs draw kind) kind (gs draw buffer) buffer (gs draw offset) offset
        (gs draw draw-count) draw-count (gs draw stride) stride)
  (setf (gs draw serial) (wrap 32 (+ (gs draw serial) 1))))

(defgfxop clear ((aspects u4) (attachment u8) (r f32) (g f32) (b f32) (a f32) (depth f32) (stencil u32)
                 (x s32) (y s32) (width u32) (height u32))
  "A clear of ASPECTS of the rectangle: colour attachment ATTACHMENT to (r g b a), depth, stencil"
  (setf (gs clear aspects) aspects (gs clear attachment) attachment
        (gs clear r) r (gs clear g) g (gs clear b) b (gs clear a) a
        (gs clear depth) depth (gs clear stencil) stencil
        (gs clear x) x (gs clear y) y (gs clear width) width (gs clear height) height)
  (setf (gs clear write-mask) #xF)
  (setf (gs clear serial) (wrap 32 (+ (gs clear serial) 1))))

(defgfxop clear-masked ((aspects u4) (attachment u8) (mask u4) (r f32) (g f32) (b f32) (a f32) (depth f32)
                        (stencil u32) (x s32) (y s32) (width u32) (height u32))
  "GFX-CLEAR that writes only the colour channels in MASK (bits R G B A)"
  (gfx-clear gfx aspects attachment r g b a depth stencil x y width height)
  (setf (gs clear write-mask) mask))

(defgfxop flip ((buffer u8) (address u64) (width u32) (height u32) (pitch u32) (format u32))
  "show the image at guest ADDRESS, WIDTH x HEIGHT, PITCH bytes a row, of surface format
   FORMAT (a canonical format code): the guest's display buffer BUFFER"
  (setf (gs flip buffer) buffer (gs flip address) address (gs flip width) width (gs flip height) height
        (gs flip pitch) pitch (gs flip format) format)
  (setf (gs flip serial) (wrap 32 (+ (gs flip serial) 1))))

;;; ---- topologies a host does not have -----------------------------------------------------------
;;;
;;; (defgfxrewrite from to &key group indices close): a draw of topology FROM
;;; is a draw of topology TO over a list of the guest's vertices: GROUP of
;;; them at a time each give INDICES (positions in the group; a last group
;;; that is not whole is dropped), or, with CLOSE, every vertex then the
;;; first again; with neither, the same vertices. A presenter draws FROM
;;; through these when its host has no such topology (the RSX's quads,
;;; quad strips, polygons and line loops on Vulkan).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gfx-rewrites* nil "((from to group indices close) ...), topology codes"))

(defmacro defgfxrewrite (from to &key (group 0) indices close)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *gfx-rewrites*
           (append (remove ,(gfx-enum-code 'topology from) *gfx-rewrites* :key #'first)
                   (list (list ,(gfx-enum-code 'topology from) ,(gfx-enum-code 'topology to) ,group ',indices
                               ,(if close t nil)))))
     ',from))

(defgfxrewrite quad-list triangle-list :group 4 :indices (0 1 2 0 2 3))  ; quad a b c d: a b c, a c d
(defgfxrewrite quad-strip triangle-strip)                              ; the same vertices, the same triangles
(defgfxrewrite polygon triangle-fan)                                   ; convex: a fan from the first vertex
(defgfxrewrite line-loop line-strip :close t)                          ; the closing line back to the first

(defmacro define-gfx-rewrites ()
  "GFX-REWRITE-TOPOLOGY, GFX-REWRITE-INDEXED, GFX-REWRITE-COUNT and GFX-REWRITE-SOURCE from
   *GFX-REWRITES*, for code that is lowered (no lists at run time)"
  `(progn
     (defun gfx-rewrite-topology (topology)
       "the topology a draw of TOPOLOGY is drawn as"
       (declare (type u8 topology))
       (case topology ,@(mapcar (lambda (r) `(,(first r) ,(second r))) *gfx-rewrites*) (otherwise topology)))
     (defun gfx-rewrite-indexed (topology)
       "1 when a draw of TOPOLOGY is drawn over a list of its vertices (indices)"
       (declare (type u8 topology))
       (case topology
         (,(loop for r in *gfx-rewrites* when (or (> (third r) 0) (fifth r)) collect (first r)) 1)
         (otherwise 0)))
     (defun gfx-rewrite-count (topology count)
       "how many vertices of the list a draw of COUNT vertices of TOPOLOGY is drawn over"
       (declare (type u8 topology) (type u32 count))
       (case topology
         ,@(loop for r in *gfx-rewrites*
                 when (> (third r) 0) collect `(,(first r) (* ,(length (fourth r)) (floor count ,(third r))))
                 when (fifth r) collect `(,(first r) (if (< count 2) count (+ count 1))))
         (otherwise count)))
     (defun gfx-rewrite-source (topology h count)
       "the position, among the draw's COUNT vertices, of element H of the list it is drawn over"
       (declare (type u8 topology) (type u32 h count))
       (case topology
         ,@(loop for r in *gfx-rewrites*
                 when (> (third r) 0)
                   collect `(,(first r)
                             (+ (* ,(third r) (floor h ,(length (fourth r))))
                                (case (mod h ,(length (fourth r)))
                                  ,@(loop for o in (fourth r) for k from 0 collect `(,k ,o))
                                  (otherwise 0))))
                 when (fifth r) collect `(,(first r) (if (>= h count) 0 h)))
         (otherwise h)))))

(define-gfx-rewrites)
