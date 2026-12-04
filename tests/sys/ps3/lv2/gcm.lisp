;; cellGcmSys driving the RSX: init, the IO map, labels, the command buffer
;; (writes, flushes, the segment wrap), flips and their status, handlers,
;; tiles (after check.lisp)

(in-package :sys.ps3.lv2)

(hle-reset)
(defparameter *m* #x00200000)
(defparameter *io* #x30100000)          ; the game's IO region: 1 MiB
(defvar *gcm* (hle-module "cellGcmSys"))
(defvar *cpu* (make-cpu))

(defun gcm (name &rest args) (apply (function call) *cpu* *gcm* (compute-nid name) args) (r3 *cpu*))
(defun ctx () (mem-read 32 (+ *m* #x700)))
(defun ctx-field (i) (mem-read 32 (+ (ctx) (* 4 i))))     ; begin end current callback
(defun control (i) (mem-read 32 (+ *gcm-control* (* 4 i)))) ; put get ref

;;; init: the context, the control registers, the RSX's windows
(check "init" (gcm "_cellGcmInitBody" (+ *m* #x700) #x10000 #x100000 *io*) cell_ok)
(check "context" (mapcar #'hexs (list (ctx-field 0) (ctx-field 1) (ctx-field 2)))
       (list "30101000" "30107FFC" "30101000"))
(check "callback" (ctx-field 3) (hle-opd-address (hle-index "cellGcmSys" "cellGcmCallback")))
(check "control" (mapcar #'hexs (list (control 0) (control 1) (control 2))) (list "00001000" "00001000" "FFFFFFFF"))
(check "control register" (gcm "cellGcmGetControlRegister") *gcm-control*)
(check "rsx windows" (list (rsx-control *gcm-rsx*) (rsx-label-base *gcm-rsx*) (hexs (rsx-io *gcm-rsx* #x1234)))
       (list *gcm-control* *gcm-labels* "30101234"))
(check "initial semaphore dma" (hexs (aref (rsx-regs *gcm-rsx*) (ash #x60 -2))) "66616661")
(check "bad alignment" (gcm "_cellGcmInitBody" (+ *m* #x700) #x10000 #x100000 (+ *io* #x100)) cell_gcm_error_invalid_alignment)

;;; the IO map
(let ((out (+ *m* #x800)))
  (check "map main" (list (gcm "cellGcmMapMainMemory" #x40000000 #x200000 out) (hexs (mem-read 32 out)))
         (list cell_ok "00100000"))
  (check "map another" (list (gcm "cellGcmMapMainMemory" #x40400000 #x100000 out) (hexs (mem-read 32 out)))
         (list cell_ok "00300000"))
  (check "map unaligned" (gcm "cellGcmMapMainMemory" #x40480000 #x100000 out) cell_gcm_error_failure)
  (gcm "cellGcmAddressToOffset" #x40123456 out)
  (check "address to offset" (hexs (mem-read 32 out)) "00223456")
  (gcm "cellGcmIoOffsetToAddress" #x00223456 out)
  (check "offset to address" (hexs (mem-read 32 out)) "40123456")
  (gcm "cellGcmGetOffsetTable" out)
  (let ((io-table (mem-read 32 out)) (ea-table (mem-read 32 (+ out 4))))
    (check "offset table" (mapcar #'hexs (list (mem-read 16 (+ io-table (* 2 #x401))) (mem-read 16 (+ ea-table (* 2 3)))
                                               (mem-read 16 (+ io-table (* 2 #x405)))))
           (list "00000002" "00000404" "0000FFFF")))
  (check "map at" (gcm "cellGcmMapEaIoAddress" #x50000000 #x00800000 #x100000) cell_ok)
  (check "rsx sees it" (hexs (rsx-io *gcm-rsx* #x00800010)) "50000010")
  (check "unmap" (gcm "cellGcmUnmapIoAddress" #x00100000) cell_ok)
  (check "unmapped" (list (gcm "cellGcmAddressToOffset" #x40123456 out) (rsx-io *gcm-rsx* #x00123456))
         (list cell_gcm_error_failure 0))
  (check "unmap by ea" (gcm "cellGcmUnmapEaIoAddress" #x50000000) cell_ok)
  (check "max io" (hexs (gcm "cellGcmGetMaxIoMapSize")) "10000000"))

;;; labels and reports
(check "label 3" (gcm "cellGcmGetLabelAddress" 3) (+ *gcm-labels* #x30))
(check "report local" (gcm "cellGcmGetReportDataAddressLocation" 2 0) (+ *gcm-labels* #x1420))

;;; the command buffer: the game writes at current, then flips
(defparameter *frame*
  (rsx-assemble 0 `((NV4097_SET_SURFACE_CLIP_HORIZONTAL ,(ash 64 16) ,(ash 32 16) #x128 256 0)
                    (NV4097_SET_COLOR_CLEAR_VALUE #xFF204080)
                    (NV4097_SET_CLEAR_RECT_HORIZONTAL ,(ash 64 16) ,(ash 32 16))
                    (NV4097_CLEAR_SURFACE #xF0)
                    (NV406E_SET_REFERENCE 7))))

(defun emit (words)
  (let ((at (ctx-field 2)))
    (dolist (w words) (mem-write 32 at w) (incf at 4))
    (mem-write 32 (+ (ctx) 8) at)))

(gcm "cellGcmSetDisplayBuffer" 0 0 256 64 32)
(gcm "cellGcmSetDisplayBuffer" 1 #x8000 256 64 32)
(gcm "cellGcmResetFlipStatus")
(check "flip waiting" (gcm "cellGcmGetFlipStatus") cell_gcm_display_flip_status_waiting)
(emit *frame*)
(check "nothing ran yet" (list (control 1) (gfx-clear-serial (rsx-gfx *gcm-rsx*))) (list #x1000 0))
(check "set flip" (gcm "cellGcmSetFlip" (ctx) 1) cell_ok)
(check "flipped" (list (gcm "cellGcmGetFlipStatus") (rsx-flips *gcm-rsx*) (rsx-flip-buffer *gcm-rsx*)
                       (gfx-clear-serial (rsx-gfx *gcm-rsx*)) (hexs (control 2)))
       (list cell_gcm_display_flip_status_done 1 1 1 "00000007"))
(check "caught up" (list (control 0) (control 1) (rsx-status *gcm-rsx*))
       (list (- (ctx-field 2) *io*) (- (ctx-field 2) *io*) +rsx-idle+))
(check "clear colour" (list (gfx-clear-r (rsx-gfx *gcm-rsx*)) (gfx-clear-a (rsx-gfx *gcm-rsx*)))
       (list (/ 32.0 255.0) 1.0))

;;; handlers: the flip handler is owed one call, the vblank handler one per vblank
(check "no handler" (gcm-next-handler) 0)
(gcm "cellGcmSetFlipHandler" #x12340)
(gcm "cellGcmSetVBlankHandler" #x56780)
(gcm "cellGcmSetFlip" (ctx) 0)
(gcm-vblank)
(check "flip handler" (list (gcm-next-handler) *gcm-handler-arg*) (list #x12340 1))
(check "vblank handler" (list (gcm-next-handler) (gcm "cellGcmGetVBlankCount")) (list #x56780 1))
(check "nothing more" (gcm-next-handler) 0)

;;; the user interrupt: a user command owes the user handler a call with its cause
(emit (rsx-assemble 0 '((GCM_SET_USER_COMMAND #x10001) (GCM_SET_USER_COMMAND 7))))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))
(gcm-service)
(check "user command, no handler" (list (rsx-user-count *gcm-rsx*) (gcm-next-handler) (rsx-user-count *gcm-rsx*))
       (list 2 0 0))
(gcm "cellGcmSetUserHandler" #x9ABC0)
(emit (rsx-assemble 0 '((GCM_SET_USER_COMMAND #x10001) (GCM_SET_USER_COMMAND 7))))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))
(gcm-service)
(check "user handler, first cause" (list (gcm-next-handler) (hexs *gcm-handler-arg*)) (list #x9ABC0 "00010001"))
(check "user handler, second cause" (list (gcm-next-handler) *gcm-handler-arg*) (list #x9ABC0 7))
(check "no more user calls" (gcm-next-handler) 0)


;;; wait for the flip, with the old flip command (no flush) and a label wait
(gcm "_cellGcmSetFlipCommandWithWaitLabel" (ctx) 1 5 9)
(gcm "cellGcmSetWaitFlip" (ctx))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))         ; the game's flush
(gcm-service)
(check "blocked on label 5" (list (rsx-status *gcm-rsx*) (rsx-flips *gcm-rsx*)) (list +rsx-blocked+ 2))
(mem-write 32 (+ *gcm-labels* #x50) 9)
(gcm-service)
(check "label released, flipped, flip waited" (list (rsx-status *gcm-rsx*) (rsx-flips *gcm-rsx*))
       (list +rsx-idle+ 3))

;;; the segment wrap: context->callback moves to the next segment, the RSX follows the jump
(mem-write 32 (+ (ctx) 8) (- (ctx-field 1) 8))                  ; nearly full
(emit (rsx-assemble 0 '((NV406E_SET_REFERENCE 11))))
(check "callback" (gcm "cellGcmCallback" (ctx) 8) cell_ok)
(check "next segment" (mapcar #'hexs (list (ctx-field 0) (ctx-field 1) (ctx-field 2)))
       (list "30108000" "3010FFFC" "30108000"))
(check "jump written" (hexs (mem-read 32 #x30107FFC)) "20008000")
(emit (rsx-assemble 0 '((NV406E_SET_REFERENCE 12))))
(mem-write 32 *gcm-control* (- (ctx-field 2) *io*))
(gcm-service)
(check "after the jump" (list (hexs (control 2)) (hexs (control 1))) (list "0000000C" "00008008"))
(mem-write 32 (+ (ctx) 8) (- (ctx-field 1) 4))                  ; the last word: wrap back
(gcm "cellGcmCallback" (ctx) 8)
(check "back to the first" (mapcar #'hexs (list (ctx-field 0) (ctx-field 1))) (list "30101000" "30107FFC"))

;;; tiles, z-cull, pitches
(check "tile" (gcm "cellGcmSetTile" 1 0 #x100000 #x400000 #x1400 0 0 0) cell_ok)
(let ((t1 (+ (gcm "cellGcmGetTileInfo") 16)))
  (check "tile info" (mapcar #'hexs (list (mem-read 32 t1) (mem-read 32 (+ t1 4)) (mem-read 32 (+ t1 8))
                                          (mem-read 32 (+ t1 12))))
         (list "00100001" "004F0000" "00001400" "4007E000")))
(check "tile bad" (gcm "cellGcmSetTile" 1 0 #x100 #x400000 #x1400 0 0 0) cell_gcm_error_invalid_alignment)
(check "tile info, unbound" (gcm "cellGcmSetTileInfo" 2 1 #x200000 #x10000 #x200 0 3 1) cell_ok)
(let ((t2 (+ (gcm "cellGcmGetTileInfo") 32)))
  (check "tile info 2" (mapcar #'hexs (list (mem-read 32 t2) (mem-read 32 (+ t2 4)) (mem-read 32 (+ t2 8))
                                          (mem-read 32 (+ t2 12))))
         (list "80200012" "80200000" "00000200" "40006003")))
(check "tile info bad enum" (gcm "cellGcmSetTileInfo" 2 2 #x200000 #x10000 #x200 0 3 1) cell_gcm_error_invalid_enum)
(check "tiled pitches" (list (gcm "cellGcmGetTiledPitchSize" 0) (gcm "cellGcmGetTiledPitchSize" 5120)
                             (gcm "cellGcmGetTiledPitchSize" 1281) (gcm "cellGcmGetTiledPitchSize" #x10001))
       (list 0 #x1400 #x600 0))
;;; a flip without the FIFO
(check "flip immediate" (list (gcm "cellGcmSetFlipImmediate" 1) (rsx-flips *gcm-rsx*) (rsx-flip-buffer *gcm-rsx*)
                              (gcm-next-handler))
       (list cell_ok 4 1 #x12340))
(check "flip immediate, bad id" (list (gcm "cellGcmSetFlipImmediate" 8) (rsx-flips *gcm-rsx*))
       (list cell_gcm_error_failure 4))

;;; a handler's call ends with its thread. The game creates a thread right after: it takes
;;; the slot the handler left (the lowest free one). The next owed call starts all the same,
;;; where the platform once took the new thread in that slot for the handler still running
;;; and started no handler again (host threads: the game's create comes before the
;;; platform's next look)
(plat-reset)
(gcm "cellGcmSetFlip" (ctx) 0)
(plat-handlers)
(defparameter *first-handler* *plat-handler*)
(check "a handler call runs" (list (< *first-handler* ppu-thread-max) (aref *thr-entry* *first-handler*))
       (list t #x12340))
(gcm "cellGcmSetFlip" (ctx) 0)
(plat-handlers)
(check "the next call waits for it" *plat-handler* *first-handler*)
(thread-exit *first-handler* 0)
(let ((param (+ *m* #x900)) (id (+ *m* #x910)))
  (mem-write 32 param #x77770) (mem-write 32 (+ param 4) 0)
  (check "the game creates a thread" (list (sc *cpu* 52 id param 0 0 1000 #x4000 0 0) (mem-read 64 id))
         (list cell_ok (ppu-thread-id *first-handler*))))
(plat-handlers)
(check "the next call runs beside it" (list (/= *plat-handler* *first-handler*) (< *plat-handler* ppu-thread-max)
                                            (aref *thr-entry* (min *plat-handler* (- ppu-thread-max 1))))
       (list t t #x12340))

(format t "gcm: ~D commands, ~D flips~%" (rsx-commands *gcm-rsx*) (rsx-flips *gcm-rsx*))
