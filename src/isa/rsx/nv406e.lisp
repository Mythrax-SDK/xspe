;;;; nv406e.lisp - NV406E (the channel's DMA class): reference, semaphores; and the GCM driver methods.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A semaphore is a 32-bit word in the label area (or any DMA object's
;;;; memory). ACQUIRE stalls the FIFO until the word equals the value;
;;;; RELEASE writes it. RSX-RUN returns with status +RSX-BLOCKED+ on an
;;;; acquire that does not hold, and retries the whole command next time.

(in-package :isa.rsx)

(define-rsx-registers
  (NV406E_SET_CONTEXT_DMA_SEMAPHORE #x0060)
  (NV406E_SEMAPHORE_OFFSET #x0064))

(defmethod-rsx NV406E_SET_REFERENCE #x0050 (value)
  "the value at REF of the control registers (once everything before is done)"
  (mem-write 32 (+ (rsx-control rsx) 8) value))

(defun rsx-semaphore-406e (rsx)
  (declare (type rsx rsx))
  (rsx-address rsx (mreg NV406E_SET_CONTEXT_DMA_SEMAPHORE) (mreg NV406E_SEMAPHORE_OFFSET)))

(defmethod-rsx NV406E_SEMAPHORE_ACQUIRE #x0068 (value)
  (unless (= (mem-read 32 (rsx-semaphore-406e rsx)) value)
    (setf (rsx-status rsx) +rsx-blocked+)))

(defmethod-rsx NV406E_SEMAPHORE_RELEASE #x006C (value)
  (mem-write 32 (rsx-semaphore-406e rsx) value))

;;; ---- the GCM driver's methods (the hypervisor's, in the real system) --------------------------------

(define-rsx-registers
  (GCM_SET_DRIVER_OBJECT #xE000)
  (GCM_SET_USER_COMMAND #xEB00 "TODO: raises the user interrupt (cellGcmSetUserHandler)"))

(defun rsx-flip (rsx buffer)
  "show display buffer BUFFER: the flip is done, label 1 (what cellGcmSetWaitFlip
   waits on) is cleared, the flip handler is owed a call, the presenter is told"
  (declare (type rsx rsx) (type u32 buffer))
  (setf (rsx-flip-buffer rsx) (ldb (byte 3 0) buffer)
        (rsx-flips rsx) (wrap 32 (+ (rsx-flips rsx) 1))
        (rsx-flip-status rsx) 0
        (rsx-flip-handlers rsx) (wrap 32 (+ (rsx-flip-handlers rsx) 1)))
  ;; the abstract state's flip: a display buffer is A8R8G8B8 (CELL_GCM_SURFACE_A8R8G8B8)
  (let ((b (ldb (byte 3 0) buffer)))
    (gfx-flip (rsx-gfx rsx) b (wrap 32 (+ (rsx-local-base rsx) (aref (rsx-display-offset rsx) b)))
              (aref (rsx-display-width rsx) b) (aref (rsx-display-height rsx) b) (aref (rsx-display-pitch rsx) b)
              (rsx-color-format-code 8)))
  (unless (= (rsx-label-base rsx) 0)
    (dotimes (i 4)
      (mem-write 32 (+ (rsx-label-base rsx) #x10 (* 4 i)) 0)))
  (rsx-event rsx +rsx-event-flip+))

;; the driver info area: 8 heads of #x40 bytes from #x10B8, each with its
;; flip flags word at +8
(defconstant rsx-driver-head-flags #x10C0)
(defconstant rsx-driver-head-size #x40)

(defmethod-rsx GCM_DRIVER_QUEUE (#xE940 8 4) (value i)
  "queue display buffer VALUE for a flip of head I: the head's flip flags get
   bit 30 (queued) and bit VALUE (none for VALUE >= 32), as a PS3 shows"
  (unless (= (rsx-driver-info rsx) 0)
    (let ((a (+ (rsx-driver-info rsx) rsx-driver-head-flags (* rsx-driver-head-size i))))
      (mem-write 32 a (logior (mem-read 32 a) #x40000000 (if (< value 32) (ash 1 value) 0))))))

(defmethod-rsx GCM_FLIP_HEAD (#xE920 2 4) (value i)
  "flip head I to display buffer VALUE (bits 0..2)"
  (rsx-flip rsx value))

(defmethod-rsx GCM_FLIP_COMMAND #xFEAC (value)
  "the flip that cellGcmSetFlipCommand writes: display buffer VALUE"
  (rsx-flip rsx value))
