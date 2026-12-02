;; a hand-built command buffer through the FIFO: the abstract state and
;; events it makes, jumps, calls, semaphores, a flip and a copy (after util.lisp)

(in-package :isa.rsx)

(defun f (x) (f32-bits x))

(defparameter *source*
   `(;; render target: 1280x720 A8R8G8B8 + Z24S8 in local memory
     (NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000 #xFEED0000)          ; COLOR_A, ZETA
     (NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash 1280 16) ,(ash 720 16)
      #x148 5120 #x00000000 #x00400000)                              ; clip h v, format, pitch A, offsets
     (NV4097_SET_SURFACE_PITCH_Z 5120)
     (NV4097_SET_SURFACE_COLOR_TARGET 1)
     ;; viewport (y flipped by a negative scale) and scissor
     (NV4097_SET_VIEWPORT_HORIZONTAL ,(ash 1280 16) ,(ash 720 16))
     (NV4097_SET_VIEWPORT_OFFSET 640.0 360.0 0.5 0.0 640.0 -360.0 0.5 0.0)
     (NV4097_SET_SCISSOR_HORIZONTAL ,(logior 16 (ash 1264 16)) ,(ash 720 16))
     ;; clear colour and depth/stencil
     (NV4097_SET_ZSTENCIL_CLEAR_VALUE #xFFFFFF00 #xFF204080)
     (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash 1280 16) ,(ash 720 16))
     (NV4097_CLEAR_SURFACE #xF3)
     (NV4097_CLEAR_SURFACE #x70)                                     ; RGB only
     p1
     ;; depth, blend, cull, stencil
     (NV4097_SET_DEPTH_FUNC #x203 1 1)                               ; func, mask, test
     (NV4097_SET_BLEND_ENABLE 1 #x03020302 #x03030303)               ; enable, src, dst factors
     (NV4097_SET_BLEND_EQUATION #x80068006)
     (NV4097_SET_COLOR_MASK #x01010100)                              ; no blue
     (NV4097_SET_CULL_FACE #x405 #x901)                              ; back, ccw
     (NV4097_SET_CULL_FACE_ENABLE 1)
     (NV4097_SET_STENCIL_TEST_ENABLE 1 #xFF #x207 #x80 #xFF #x1E00 #x1E00 #x1E01)
     (NV4097_SET_TWO_SIDED_STENCIL_TEST_ENABLE 1)
     (NV4097_SET_BACK_STENCIL_OP_ZPASS #x8507)
     ;; vertex input: float3 positions and ubyte4 colours, interleaved, 24 bytes
     (NV4097_SET_VERTEX_DATA_ARRAY_OFFSET #x00100000 #x00100010)
     (NV4097_SET_VERTEX_DATA_ARRAY_FORMAT #x1832 #x1844)
     ;; programs
     (NV4097_SET_SHADER_PROGRAM #x00200001)
     (NV4097_SET_TRANSFORM_PROGRAM_LOAD 0 0)                          ; load, start
     (NV4097_SET_TRANSFORM_PROGRAM #x401F9C6C #x0040000D #x8106C083 #x6041FF80
                                   #x401F9C6C #x0040080D #x8106C083 #x6041FF9D)
     (NV4097_SET_TRANSFORM_CONSTANT_LOAD 4 1.0 0.0 0.0 1.0)
     p2
     ;; a 300-vertex triangle list in two ranges: one draw
     (NV4097_SET_BEGIN_END 5)
     (:ni NV4097_DRAW_ARRAYS ,(logior 0 (ash 255 24)) ,(logior 256 (ash 43 24)) ,(logior 400 (ash 9 24)))
     (NV4097_SET_BEGIN_END 0)
     (:call indexed)
     (:jump after)
     indexed
     (NV4097_SET_INDEX_ARRAY_ADDRESS #x00300000 #x10)                ; local, u16
     (NV4097_SET_VERTEX_DATA_BASE_INDEX 7)
     (NV4097_SET_RESTART_INDEX_ENABLE 1 #xFFFF)
     (NV4097_SET_BEGIN_END 6)
     (NV4097_DRAW_INDEX_ARRAY ,(logior 0 (ash 99 24)))
     (NV4097_SET_BEGIN_END 0)
     (:return)
     after
     p3
     ;; labels: a back-end release (bytes swapped), an NV406E release and reference
     (NV4097_SET_CONTEXT_DMA_SEMAPHORE #x66606660)
     (NV4097_SET_SEMAPHORE_OFFSET #x10)
     (NV4097_BACK_END_WRITE_SEMAPHORE_RELEASE #x11223344)
     (NV406E_SET_CONTEXT_DMA_SEMAPHORE #x66606660 #x20)               ; DMA, offset
     (NV406E_SEMAPHORE_RELEASE 7)
     (NV406E_SET_REFERENCE #x55)
     (NV406E_SEMAPHORE_ACQUIRE 9)                                    ; waits for the PPU
     (GCM_FLIP_COMMAND 1)
     ;; copy 2 lines of 6 bytes in main memory
     (NV0039_SET_CONTEXT_DMA_BUFFER_IN #xFEED0001 #xFEED0001)
     (NV0039_OFFSET_IN #x8000 #x9000 16 32 6 2 #x101 0)
     (:nop)
     done
     (:jump done)))
(defparameter *commands* (rsx-assemble #x1000 *source*))
(defun at (label) (cdr (assoc label (rsx-assemble-labels #x1000 *source*))))

(defvar *rsx* (new-rsx))
(load-commands #x1000 *commands*)
(format t "~D words~%" (length *commands*))

;; the PPU's data: source of the copy
(dotimes (i 6) (mem-write 8 (+ +io-base+ #x8000 i) (+ #xA0 i)) (mem-write 8 (+ +io-base+ #x8010 i) (+ #xB0 i)))

(defun events (r)
  "run command by command, printing each draw and clear"
  (let ((draws (gfx-draw-serial (rsx-gfx r))) (clears (gfx-clear-serial (rsx-gfx r))) (n 0))
    (loop
      (rsx-run r 1)
      (let ((g (rsx-gfx r)))
        (unless (= (gfx-draw-serial g) draws)
          (setq draws (gfx-draw-serial g))
          (format t "  draw ~D: kind ~D count ~D first ~D vertex-offset ~D topology ~D~%" draws
                  (gfx-draw-kind g) (gfx-draw-count g) (gfx-draw-first g) (gfx-draw-vertex-offset g)
                  (gfx-primitive-topology g)))
        (unless (= (gfx-clear-serial g) clears)
          (setq clears (gfx-clear-serial g))
          (format t "  clear ~D (last of this command): aspects ~D attachment ~D mask ~X rgba ~A ~A ~A ~A depth ~A stencil ~D rect ~D ~D ~D ~D~%"
                  clears (gfx-clear-aspects g) (gfx-clear-attachment g) (gfx-clear-write-mask g)
                  (gfx-clear-r g) (gfx-clear-g g) (gfx-clear-b g) (gfx-clear-a g) (gfx-clear-depth g)
                  (gfx-clear-stencil g) (gfx-clear-x g) (gfx-clear-y g) (gfx-clear-width g) (gfx-clear-height g))))
      (incf n)
      (unless (= (rsx-status r) +rsx-limit+) (return)))
    (format t "  ~D steps: ~A, get ~X~%" n (status-name (rsx-status r)) (mem-read 32 (+ +control+ 4)))))

;; the PPU moves PUT in steps
(set-put (at 'p1))
(format t "to p1 (~X):~%" (at 'p1))
(events *rsx*)
(defvar *g1* (snapshot (rsx-gfx *rsx*)))
(show-changes "state after the surface setup" *g1*)

(set-put (at 'p2))
(format t "to p2 (~X):~%" (at 'p2))
(events *rsx*)
(defvar *g2* (snapshot (rsx-gfx *rsx*)))
(show-changes "changed by depth/blend/cull/stencil/arrays/programs" *g2* *g1*)
(format t "transform program: uploads ~D, words ~X ~X; constant 4: ~X ~X~%" (rsx-program-uploads *rsx*)
        (aref (rsx-program *rsx*) 0) (aref (rsx-program *rsx*) 7)
        (aref (rsx-constants *rsx*) 16) (aref (rsx-constants *rsx*) 19))

(set-put (at 'p3))
(format t "to p3 (~X), through a call:~%" (at 'p3))
(events *rsx*)
(show-changes "changed by the draws" (rsx-gfx *rsx*) *g2*)

(set-put (at 'done))
(format t "to done (~X):~%" (at 'done))
(run *rsx*)
(format t "label 10 ~X label 20 ~X ref ~X~%" (mem-read 32 (+ +labels+ #x10)) (mem-read 32 (+ +labels+ #x20))
        (mem-read 32 (+ +control+ 8)))
(mem-write 32 (+ +labels+ #x20) 9)                                   ; the PPU releases the semaphore
(run *rsx*)
(format t "flips ~D buffer ~D transfers ~D; copied ~X ~X ~X~%" (rsx-flips *rsx*) (rsx-flip-buffer *rsx*)
        (rsx-transfers *rsx*) (mem-read 32 (+ +io-base+ #x9000)) (mem-read 16 (+ +io-base+ #x9004))
        (mem-read 32 (+ +io-base+ #x9020)))
(format t "flip status ~D, handler calls owed ~D, label 10 after the flip ~X~%" (rsx-flip-status *rsx*)
        (rsx-flip-handlers *rsx*) (mem-read 32 (+ +labels+ #x10)))
(let ((g (rsx-gfx *rsx*)))                                          ; the flip, in the abstract state
  (format t "the state's flip ~D: buffer ~D at ~X, ~Dx~D pitch ~D format ~X~%" (gfx-ref g flip serial)
          (gfx-ref g flip buffer) (gfx-ref g flip address) (gfx-ref g flip width) (gfx-ref g flip height)
          (gfx-ref g flip pitch) (gfx-ref g flip format)))
(set-put (+ (at 'done) 4))
(run *rsx*)

;; errors: a return without a call
(load-commands #x2000 (rsx-assemble #x2000 '((:return))))
(set-put #x2004)
(run *rsx*)
(format t "commands ~D~%" (rsx-commands *rsx*))

;; the IO map: once a page is mapped, IO offsets go through the table
(let ((r (new-rsx)))
  (format t "linear: io 123456 at ~X~%" (rsx-io r #x123456))
  (rsx-map-io r #x30000000 #x00100000 #x00200000)
  (format t "mapped: io 123456 at ~X, io 2FFFFC at ~X, io 3 at ~X (unmapped)~%"
          (rsx-io r #x123456) (rsx-io r #x2FFFFC) (rsx-io r 3))
  (rsx-unmap-io r #x00200000 #x00100000)
  (format t "after unmapping 200000: io 2FFFFC at ~X, page 1 ~X~%" (rsx-io r #x2FFFFC) (aref (rsx-io-map r) 1)))
