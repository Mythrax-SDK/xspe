;;;; shader.lisp - the placeholder shaders: untextured, coloured vertices, built as SPIR-V at run time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Until the RSX's vertex and fragment programs are translated, every draw
;;;; uses one fixed pair, written with the SPIR-V module builder of
;;;; src/isa/spirv (emit.lisp):
;;;;
;;;;   vertex    location 0 (RSX array 0, the position) goes to Position as
;;;;             it is: the arrays are taken to hold clip coordinates
;;;;             location 3 (RSX array 3, the diffuse colour) goes to
;;;;             location 0 (the presenter feeds white when array 3 is off)
;;;;   fragment  location 0 in, colour attachment 0 out; the masked clear's
;;;;             (frame.lisp) to every attachment of its rendering, 1 to 4
;;;;
;;;; The words land in the arena, then in vkCreateShaderModule.

(in-package :present)

(defmacro define-present-spv ()
  `(progn
     (declaim (type isa.spirv::spv-module *present-spv*)
              (type (simple-array (unsigned-byte 32) (,(isa.spirv::spv-total-words))) *present-spv-words*))
     (defvar *present-spv* (isa.spirv::make-spv-module))
     (defvar *present-spv-words* (isa.spirv::make-spv-words))))
(define-present-spv)

(defun present-spv-clear (m)
  "make module M empty"
  (declare (type isa.spirv::spv-module m))
  (setf (isa.spirv::spvm-cap-n m) 0 (isa.spirv::spvm-ext-n m) 0 (isa.spirv::spvm-import-n m) 0
        (isa.spirv::spvm-model-n m) 0 (isa.spirv::spvm-entry-n m) 0 (isa.spirv::spvm-mode-n m) 0
        (isa.spirv::spvm-debug-n m) 0 (isa.spirv::spvm-annot-n m) 0 (isa.spirv::spvm-types-n m) 0
        (isa.spirv::spvm-code-n m) 0 (isa.spirv::spvm-bound m) 1 (isa.spirv::spvm-overflow m) 0)
  nil)

(defun present-vertex-shader (m)
  "the vertex shader: position through, colour from location 3 to location 0"
  (declare (type isa.spirv::spv-module m))
  (present-spv-clear m)
  (isa.spirv:spv-op m OpCapability 'Shader)
  (isa.spirv:spv-op m OpMemoryModel 'Logical 'GLSL450)
  (let* ((main (isa.spirv::spv-id m))
         (void (isa.spirv:spv-op m OpTypeVoid :new))
         (fn (isa.spirv:spv-op m OpTypeFunction :new void))
         (f32 (isa.spirv:spv-op m OpTypeFloat :new 32))
         (v4 (isa.spirv:spv-op m OpTypeVector :new f32 4))
         (in (isa.spirv:spv-op m OpTypePointer :new 'Input v4))
         (out (isa.spirv:spv-op m OpTypePointer :new 'Output v4))
         (pos (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (col (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (glpos (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (vcol (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)))
    (isa.spirv:spv-op m OpEntryPoint 'Vertex main "main" pos col glpos vcol)
    (isa.spirv:spv-op m OpDecorate pos 'Location 0)
    (isa.spirv:spv-op m OpDecorate col 'Location 3)
    (isa.spirv:spv-op m OpDecorate glpos 'BuiltIn 'Position)
    (isa.spirv:spv-op m OpDecorate vcol 'Location 0)
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    ;; (an operand is a form evaluated while the instruction is written: load first)
    (let ((p (isa.spirv:spv-op m OpLoad v4 :new pos)) (c (isa.spirv:spv-op m OpLoad v4 :new col)))
      (isa.spirv:spv-op m OpStore glpos p)
      (isa.spirv:spv-op m OpStore vcol c))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

(defun present-fragment-shader (m outputs)
  "the fragment shader: the interpolated colour to colour attachments 0..OUTPUTS-1 (1 to 4)"
  (declare (type isa.spirv::spv-module m) (type u8 outputs))
  (present-spv-clear m)
  (isa.spirv:spv-op m OpCapability 'Shader)
  (isa.spirv:spv-op m OpMemoryModel 'Logical 'GLSL450)
  (let* ((main (isa.spirv::spv-id m))
         (void (isa.spirv:spv-op m OpTypeVoid :new))
         (fn (isa.spirv:spv-op m OpTypeFunction :new void))
         (f32 (isa.spirv:spv-op m OpTypeFloat :new 32))
         (v4 (isa.spirv:spv-op m OpTypeVector :new f32 4))
         (in (isa.spirv:spv-op m OpTypePointer :new 'Input v4))
         (out (isa.spirv:spv-op m OpTypePointer :new 'Output v4))
         (col (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (t0 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (t1 (if (> outputs 1) (isa.spirv:spv-op-in m :types OpVariable out :new 'Output) 0))
         (t2 (if (> outputs 2) (isa.spirv:spv-op-in m :types OpVariable out :new 'Output) 0))
         (t3 (if (> outputs 3) (isa.spirv:spv-op-in m :types OpVariable out :new 'Output) 0)))
    (case outputs
      (1 (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" col t0))
      (2 (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" col t0 t1))
      (3 (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" col t0 t1 t2))
      (otherwise (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" col t0 t1 t2 t3)))
    (isa.spirv:spv-op m OpExecutionMode main 'OriginUpperLeft)
    (isa.spirv:spv-op m OpDecorate col 'Location 0)
    (isa.spirv:spv-op m OpDecorate t0 'Location 0)
    (when (> outputs 1) (isa.spirv:spv-op m OpDecorate t1 'Location 1))
    (when (> outputs 2) (isa.spirv:spv-op m OpDecorate t2 'Location 2))
    (when (> outputs 3) (isa.spirv:spv-op m OpDecorate t3 'Location 3))
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    (let ((c (isa.spirv:spv-op m OpLoad v4 :new col)))
      (isa.spirv:spv-op m OpStore t0 c)
      (when (> outputs 1) (isa.spirv:spv-op m OpStore t1 c))
      (when (> outputs 2) (isa.spirv:spv-op m OpStore t2 c))
      (when (> outputs 3) (isa.spirv:spv-op m OpStore t3 c)))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

(defun present-shader-module (a device kind)
  "the vertex shader (KIND 0), or the fragment shader to KIND colour attachments (1 to 4)
   as a module -> its handle, 0 on failure"
  (declare (type vk-arena a) (type (unsigned-byte 64) device) (type u8 kind))
  (let ((m *present-spv*) (words *present-spv-words*))
    (if (= kind 0) (present-vertex-shader m) (present-fragment-shader m (min kind 4)))
    (let ((n (isa.spirv:spv-finish m words #x00010000)))
      (if (= n 0)
          0
          (let ((code (vk-alloc a "uint32_t" n)))
            (if (= (vka-overflow a) 1)
                0
                (progn
                  (dotimes (i n)
                    (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
                  (vk-emit-shader-module a device code (* 4 n)))))))))
