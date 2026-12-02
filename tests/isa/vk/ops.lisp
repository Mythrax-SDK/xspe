;; the graphics machine (src/core/gfx.lisp): its registers, its operations,
;; and the Vulkan commands matched to each (VK-OP-PLAN)

(in-package :isa.vk)

(setq *print-pretty* nil)
(let ((m (find-gpu 'gfx)) (files (find-regs 'gfx)))
  (format t "machine ~(~A~): state ~(~A~), ~D registers~%" (gpu-name m) (gpu-state m) (length files))
  (dolist (r '(primitive-topology viewport-x viewport-count depth-test draw-count flip-address))
    (let ((f (regs-file 'gfx r)))
      (format t "  ~(~A~) count ~A width ~D (~A)~%" (rf-name f) (rf-count f) (rf-width f) (rf-doc f)))))
(defun names (x)
  "X with every symbol as its name, so the output does not depend on packages"
  (cond ((symbolp x) (if (or (null x) (keywordp x)) x (string-downcase (symbol-name x))))
        ((consp x) (cons (names (car x)) (names (cdr x))))
        (t x)))
(dolist (op *gfx-ops*)
  (let ((uses (cdr (assoc (symbol-name (gop-name op)) *vk-format-op-uses* :test #'string=))))
    (if uses
        (format t "~A ~A: a format primitive, matched per format for~{ ~(~S~)~} (rsx_fmtdiff)~%"
                (names (gop-name op)) (names (mapcar #'first (gop-params op))) uses)
        (if (and (null (gop-writes op)) (null (vk-op-commands (gop-name op))))
            (format t "~A ~A: a read primitive, its meaning only (no host form matched yet)~%"
                    (names (gop-name op)) (names (mapcar #'first (gop-params op))))
            (format t "~A ~A: writes ~A~%  made by ~S~%" (names (gop-name op)) (names (mapcar #'first (gop-params op)))
                    (names (gop-writes op)) (vk-op-commands (gop-name op)))))))
(dolist (q (list (list 'draw :kind (gfx-code draw-kind direct) :vertex-offset 0)
                 (list 'draw :kind (gfx-code draw-kind indexed))
                 (list 'draw :kind (gfx-code draw-kind direct) :vertex-offset 5)
                 (list 'draw-indirect :kind (gfx-code draw-kind indexed-indirect))
                 (list 'clear :aspects 1)
                 (list 'clear-masked :mask 7)
                 (list 'flip)))
  (format t "~(~S~) -> ~S~%" q (apply #'vk-op-plan q)))
;; the topologies a host lacks, rewritten (DEFGFXREWRITE): the list a draw of 9 vertices is drawn over
(dolist (r *gfx-rewrites*)
  (let ((from (first r)))
    (format t "~A -> ~A, indexed ~D: ~S~%" (names (nth from (gfx-enum-names 'topology)))
            (names (nth (gfx-rewrite-topology from) (gfx-enum-names 'topology))) (gfx-rewrite-indexed from)
            (loop for h below (gfx-rewrite-count from 9) collect (gfx-rewrite-source from h 9)))))
