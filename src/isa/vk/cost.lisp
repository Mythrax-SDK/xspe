;;;; cost.lisp - what Vulkan commands cost, and the cheapest way to make a state change.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every command has a cost class; *VK-COST-CLASSES* gives each class a
;;;; relative cost (the unit is one dynamic-state command recorded into a
;;;; command buffer). The numbers are rough, and meant to be tuned per
;;;; driver: *VK-COST-HOOK*, when set, is called as (hook command class
;;;; default) and returns the cost to use.
;;;;
;;;;   :dynamic   vkCmdSet*: a few words in the command buffer
;;;;   :bind      vertex, index and descriptor binds
;;;;   :draw      draws, clears, copies (actions)
;;;;   :pipeline  vkCmdBindPipeline: the GPU's whole state block reloads
;;;;   :pass      begin/end rendering: attachment loads, stores, barriers
;;;;   :create    vkCreateGraphicsPipelines: shader compilation, milliseconds
;;;;   :other     everything else
;;;;
;;;; A DEFVK's (:cost class) wins; otherwise the class follows from the
;;;; registry: vkCmdBind* is :bind, a command of a dynamic state :dynamic,
;;;; vkCreate*Pipelines :create, a render pass begin/end :pass, a command
;;;; whose tasks include action :draw.
;;;;
;;;; VK-STATE-CHANGE-PLAN is the decision the RSX translation makes for each
;;;; state change: given the fields that change and the dynamic states of the
;;;; bound pipeline, the cheapest commands that make the change, or a
;;;; pipeline switch (and, if no cached pipeline has the new state, a
;;;; pipeline creation).

(in-package :isa.vk)

(defparameter *vk-cost-classes*
  '((:dynamic . 1) (:bind . 2) (:draw . 4) (:other . 4) (:pipeline . 25) (:pass . 60) (:create . 100000)))

(defvar *vk-cost-hook* nil "nil, or a function (command class default-cost) -> cost")

(defun vk-dynamic-command-p (name)
  (let ((key (vk-key name)))
    (some (lambda (d) (string= (vk-key (cdr d)) key)) (vk-dynamic-list))))

(defun vk-cost-class (name)
  (let* ((c (vk-find-command name)) (n (vkc-name c)) (tasks (or (vkc-tasks c) "")))
    (flet ((starts (prefix) (and (>= (length n) (length prefix)) (string= prefix (subseq n 0 (length prefix))))))
      (or (getf (vkc-sem c) :cost)
          (cond ((string= n "vkCmdBindPipeline") :pipeline)
                ((starts "vkCmdBind") :bind)
                ((vk-dynamic-command-p n) :dynamic)
                ((and (starts "vkCreate") (search "Pipelines" n)) :create)
                ((or (starts "vkCmdBeginRender") (starts "vkCmdEndRender")) :pass)
                ((search "action" tasks) :draw)
                (t :other))))))

(defun vk-cost (name)
  "the relative cost of one call of command NAME"
  (let* ((class (vk-cost-class name))
         (default (or (cdr (assoc class *vk-cost-classes*)) 4)))
    (if *vk-cost-hook* (funcall *vk-cost-hook* (vkc-name (vk-find-command name)) class default) default)))

(defun vk-field-writers (group field)
  "the commands with semantics whose DEFVK assigns (gs GROUP ... FIELD)"
  (let ((key (list (symbol-name group) (symbol-name field))) (out nil))
    (dolist (c *vk-command-list* (nreverse out))
      (when (and (vkc-sem c)
                 (member key (mapcar (lambda (w) (mapcar #'symbol-name w)) (getf (vkc-sem c) :writes))
                         :test #'equal))
        (push (vkc-name c) out)))))

(defun vk-command-dynamic-state (name)
  "the VK_DYNAMIC_STATE_ that lets command NAME override a pipeline, or nil"
  (car (find (vk-key name) (vk-dynamic-list) :key (lambda (d) (vk-key (cdr d))) :test #'string=)))

;; Where a field that changes goes:
;;   a dynamic-state command   when the bound pipeline enables its state
;;   a plain state command     a command with no dynamic state (an
;;                             extension's, like vkCmdSetPrimitiveRestartIndexEXT),
;;                             when the device has it (:COMMANDS)
;;   a bind                    binding fields (buffers, sets)
;;   a pass restart            fields only vkCmdBeginRendering sets (the
;;                             attachments and the render area): end the
;;                             rendering and begin it again
;;   a pipeline                fields pipeline creation sets
;;   the shader key            fields no Vulkan object holds, outside the
;;                             vertex input (alpha test, shade model, point
;;                             size): they select the shaders, so a pipeline too
;;   the data                  such fields of the vertex input (a programmable
;;                             restart index): the vertex or index data is
;;                             converted when it is uploaded

(defun vk-pipeline-field-p (gf)
  "does pipeline creation set field GF (group field)?"
  (member (mapcar #'symbol-name gf) (mapcar (lambda (w) (mapcar #'symbol-name w)) *vk-pipeline-writes*)
          :test #'equal))

(defun vk-state-command-p (name)
  "a state command outside every dynamic state (it never interacts with a pipeline)?"
  (and (not (vk-command-dynamic-state name))
       (member (vk-cost-class name) '(:other :dynamic))
       (search "state" (or (vkc-tasks (vk-find-command name)) ""))))

(defun vk-state-change-plan (fields &key dynamic (pipeline-cached t) commands)
  "FIELDS: ((group field) ...) that change; DYNAMIC: the VK_DYNAMIC_STATE_
   names the bound pipeline enables; PIPELINE-CACHED: whether a pipeline
   with the new baked state exists; COMMANDS: the state commands outside
   dynamic states the device has (extensions). -> (:cost n :commands
   (names...) :pipeline nil, :switch or :create :pass nil or :restart
   :shader-key (fields) :data (fields)). Each field goes to its cheapest
   allowed writer; a baked field that no enabled dynamic state covers
   needs a pipeline switch."
  (let ((commands-out nil) (pipeline nil) (pass nil) (shader-key nil) (data nil))
    (dolist (gf fields)
      (let* ((f (gfx-find-field (first gf) (second gf)))
             (all (vk-field-writers (first gf) (second gf)))
             (writers (remove-if-not
                       (lambda (c)
                         (and (not (member (vk-cost-class c) '(:pipeline :create :pass)))
                              (or (gff-binding f)
                                  (let ((d (vk-command-dynamic-state c)))
                                    (if d
                                        (member d dynamic :test #'string-equal)
                                        (and (vk-state-command-p c)
                                             (member c commands :test #'string-equal)))))))
                       all))
             (best (car (stable-sort (copy-list writers) #'< :key #'vk-cost)))
             (pipeline-needed (if pipeline-cached :switch :create)))
        (cond (best
               (unless (some (lambda (w) (member w commands-out :test #'string=)) writers) ; already chosen
                 (push best commands-out)))
              ((and all (every (lambda (c) (eq (vk-cost-class c) :pass)) all))
               (setq pass :restart))
              ((vk-pipeline-field-p gf)
               (setq pipeline pipeline-needed))
              ((eq (gff-part f) :vertex-input)
               (push gf data))
              (t
               (push gf shader-key)
               (setq pipeline pipeline-needed)))))
    (setq commands-out (nreverse commands-out))
    (list :cost (+ (reduce #'+ (mapcar #'vk-cost commands-out) :initial-value 0)
                   (case pipeline
                     (:switch (vk-cost "vkCmdBindPipeline"))
                     (:create (+ (vk-cost "vkCmdBindPipeline") (vk-cost "vkCreateGraphicsPipelines")))
                     (t 0))
                   (if pass (+ (vk-cost "vkCmdEndRendering") (vk-cost "vkCmdBeginRendering")) 0))
          :commands commands-out :pipeline pipeline :pass pass
          :shader-key (nreverse shader-key) :data (nreverse data))))

;;; ---- operations ------------------------------------------------------------------------------------
;;;
;;; The graphics machine's operations (DEFGFXOP: draw, clear, flip...) are
;;; matched to the commands whose DEFVK calls them: vkCmdDraw is
;;; (gfx-draw gfx direct vertex-count instance-count first-vertex 0
;;; first-instance), so it makes a draw whose kind is direct and whose
;;; vertex offset is 0, the rest given by its parameters. VK-OP-PLAN picks
;;; the cheapest command that makes a given operation; an operation no
;;; command makes (flip) is the presenter's own, at run time.

(defun vk-op-constant (form)
  "FORM's value when it is a constant (a number, a GFX-CODE), else :free"
  (cond ((numberp form) form)
        ((and (consp form) (eq (car form) 'gfx-code)) (gfx-enum-code (second form) (third form)))
        (t :free)))

(defun vk-op-calls (op body)
  "the calls of operation OP in BODY: each its argument forms (the state's left out)"
  (let ((fn (gop-fn op)) (out nil))
    (labels ((walk (x)
               (when (consp x)
                 (when (eq (car x) fn) (push (cddr x) out))
                 (mapc #'walk x))))
      (walk body))
    (nreverse out)))

(defun vk-op-commands (name)
  "the commands that make operation NAME: ((command (param value ...)) ...), each call of the
   operation in a command's DEFVK, with the parameters it fixes (constants) and their values"
  (let ((op (gfx-op name)) (out nil))
    (dolist (c *vk-command-list* (nreverse out))
      (when (vkc-sem c)
        (dolist (args (vk-op-calls op (getf (vkc-sem c) :body)))
          (push (list (vkc-name c)
                      (loop for p in (gop-params op) for a in args
                            for v = (vk-op-constant a)
                            unless (eq v :free) append (list (intern (symbol-name (first p)) :keyword) v)))
                out))))))

(defparameter *vk-format-op-uses*
  '(("TEXEL" :texture :shadow) ("VERTEX-ELEMENT" :vertex) ("WRITE-BACK" :color :depth))
  "the format primitives (src/isa/vk/format.lisp) and the plan uses each is matched for")

(defun vk-format-op-plan (name format use)
  "the host plan of format primitive NAME for guest FORMAT (a code) and USE (its first by default)"
  (let* ((uses (cdr (assoc (symbol-name name) *vk-format-op-uses* :test #'string=)))
         (use (or use (first uses)))
         (g (texfmt-find format nil)))
    (unless (member use uses)
      (error "~A is matched for ~{~S~^ and ~}, not ~S" name uses use))
    (let ((p (and g (vk-plan g use))))
      (if p
          (list :op name :format format :use use :host (tf-name (getf p :host)) :transform (getf p :transform)
                :cost (texfmt-cost p))
          (list :op name :format format :use use :host nil)))))

(defun vk-op-plan (name &rest values)
  "the cheapest command that makes operation NAME with the parameter VALUES given
   (:param value ...): one that fixes none of them otherwise. -> (:op name :command c
   :cost n :fixes (...)), or (:op name :command nil :host :presenter) when no command
   makes it: the presenter's run time does. A format primitive (texel, vertex-element,
   write-back: :format code [:use u]) is matched by the format plans (VK-FORMAT-OP-PLAN)"
  (when (assoc (symbol-name name) *vk-format-op-uses* :test #'string=)
    (return-from vk-op-plan (vk-format-op-plan name (getf values :format) (getf values :use))))
  (let ((best nil))
    (dolist (m (vk-op-commands name))
      (when (loop for (k v) on values by #'cddr
                  always (let ((fixed (getf (second m) k :free))) (or (eq fixed :free) (eql fixed v))))
        (when (or (null best) (< (vk-cost (first m)) (vk-cost (first best))))
          (setq best m))))
    (if best
        (list :op name :command (first best) :cost (vk-cost (first best)) :fixes (second best))
        (list :op name :command nil :host :presenter))))
