;;;; gcmsys.lisp - cellGcmSys: the RSX's driver: initialisation, IO map, labels, display, flips.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The HLE owns one RSX machine (*GCM-RSX*, src/isa/rsx) and drives it:
;;;;
;;;;   memory   RSX local memory is at #xC0000000. _cellGcmInitBody maps the
;;;;            game's IO region (ioAddress, ioSize) at IO offset 0; more main
;;;;            memory is mapped in 1 MiB pages (cellGcmMapMainMemory,
;;;;            cellGcmMapEaIoAddress). The RSX keeps IO page -> EA page
;;;;            (rsx-io-map); the HLE keeps EA page -> IO page (*GCM-EA-IO*)
;;;;            and mirrors both into the guest's offset table
;;;;            (cellGcmGetOffsetTable).
;;;;   FIFO     the default command buffer is the start of the IO region:
;;;;            segments of 32 KiB, the first 4 KiB reserved. The game writes
;;;;            commands at context->current and moves PUT in the control
;;;;            registers (put, get, ref). When a segment is full it calls
;;;;            context->callback, cellGcmCallback here: flush, jump to the
;;;;            next segment.
;;;;   service  the RSX runs synchronously when something calls GCM-SERVICE:
;;;;            the flip functions, cellGcmGetFlipStatus, the callback, and
;;;;            the PPU scheduler (when a thread yields, sleeps or the PPU is
;;;;            idle: see src/isa/rsx/README.md).
;;;;   LV2      the areas LV2's RSX context gives the driver are where LV2
;;;;            puts them (some programs use the addresses directly): the
;;;;            DMA control at #x40100000 (put, get, ref at +#x40), the
;;;;            driver info at #x40200000 (per-head flip flags), the reports
;;;;            at #x40300000: the label area (256 labels of 16 bytes, then
;;;;            the reports at +#x1400, 2048 of 16 bytes).
;;;;   display  up to 8 display buffers; a flip method (GCM_FLIP_COMMAND)
;;;;            marks the flip done and owes the flip handler a call, which
;;;;            the scheduler delivers (GCM-NEXT-HANDLER).
;;;;
;;;; *GCM-TRACE* 1 prints each call that configures the RSX, with its
;;;; arguments (through the console host interfaces).

(in-package :sys.ps3.lv2)

(defconstant cell_gcm_error_failure #x802100FF)
(defconstant cell_gcm_error_no_io_page_table #x80210001)
(defconstant cell_gcm_error_invalid_enum #x80210002)
(defconstant cell_gcm_error_invalid_value #x80210003)
(defconstant cell_gcm_error_invalid_alignment #x80210004)
(defconstant cell_gcm_error_address_overwrap #x80210005)

(defconstant cell_gcm_location_local 0)
(defconstant cell_gcm_location_main 1)
(defconstant cell_gcm_display_flip_status_done 0)
(defconstant cell_gcm_display_flip_status_waiting 1)
(defconstant cell_gcm_display_vsync 2)

(defconstant rsx-local-base #xC0000000)
(defconstant rsx-local-size #x0F900000)
(defconstant gcm-segment #x8000)          ; the default command buffer's segments: 32 KiB
(defconstant gcm-io-pages 256)            ; IO space for main memory: 256 MiB
(defconstant gcm-label-area #x9400)       ; 256 labels, then 2048 reports at +#x1400
(defconstant gcm-report-main #x0E000000)  ; IO offset of the main-memory reports
(defconstant lv2-rsx-control #x40100040)  ; put, get, ref in LV2's DMA control area
(defconstant lv2-rsx-driver-info #x40200000)
(defconstant lv2-rsx-driver-info-size #x4000)
(defconstant lv2-rsx-reports #x40300000)  ; the label area

(define-guest-struct cell-gcm-config
  (local-address u32) (io-address u32) (local-size u32) (io-size u32)
  (memory-frequency u32) (core-frequency u32))

(define-guest-struct cell-gcm-context-data
  (begin u32) (end u32) (current u32) (callback u32))

(define-guest-struct cell-gcm-control
  (put u32) (get u32) (ref u32))

(define-guest-struct cell-gcm-offset-table
  (io-address u32) (ea-address u32))

(define-guest-struct cell-gcm-display-info
  (offset u32) (pitch u32) (width u32) (height u32))

(define-guest-struct cell-gcm-tile-info
  (tile u32) (limit u32) (pitch u32) (format u32))

(define-guest-struct cell-gcm-zcull-info
  (region u32) (size u32) (start u32) (offset u32) (status0 u32) (status1 u32))

(declaim (type rsx *gcm-rsx*)
         (type (unsigned-byte 32) *gcm-io-address* *gcm-io-size* *gcm-context* *gcm-control*
               *gcm-context-pointer* *gcm-segments* *gcm-labels* *gcm-offset-table* *gcm-display-info*
               *gcm-tile-info* *gcm-zcull-info* *gcm-flip-handler* *gcm-vblank-handler* *gcm-user-handler*
               *gcm-queue-handler* *gcm-graphics-handler* *gcm-flip-mode* *gcm-vblank-count*
               *gcm-vblank-handlers* *gcm-reserved* *gcm-command-size* *gcm-segment-size* *gcm-handler-arg*)
         (type (unsigned-byte 64) *gcm-last-flip-time* *gcm-last-vblank-time*)
         (type (unsigned-byte 8) *gcm-trace*)
         (type (simple-array (unsigned-byte 16) (4096)) *gcm-ea-io*))
(defparameter *gcm-rsx* (make-rsx))
(defparameter *gcm-io-address* 0)
(defparameter *gcm-io-size* 0)
(defparameter *gcm-context* 0)          ; the default CellGcmContextData, 0 before init
(defparameter *gcm-context-pointer* 0)  ; where the game keeps its context pointer
(defparameter *gcm-control* 0)          ; the control registers (put, get, ref)
(defparameter *gcm-segments* 0)         ; 32 KiB segments in the default command buffer
(defparameter *gcm-labels* 0)           ; the label area
(defparameter *gcm-offset-table* 0)     ; u16 ioAddress[3072] then eaAddress[512], #xFFFF unmapped
(defparameter *gcm-display-info* 0)     ; CellGcmDisplayInfo[8]
(defparameter *gcm-tile-info* 0)        ; CellGcmTileInfo[15]
(defparameter *gcm-zcull-info* 0)       ; CellGcmZcullInfo[8]
(defparameter *gcm-ea-io* (make-array 4096 :element-type '(unsigned-byte 16) :initial-element #xFFFF))
(defparameter *gcm-flip-handler* 0)     ; OPDs of the handlers, 0 for none
(defparameter *gcm-vblank-handler* 0)
(defparameter *gcm-user-handler* 0)
(defparameter *gcm-queue-handler* 0)
(defparameter *gcm-graphics-handler* 0)
(defparameter *gcm-flip-mode* cell_gcm_display_vsync)
(defparameter *gcm-vblank-count* 0)
(defparameter *gcm-vblank-handlers* 0)  ; vblank handler calls owed
(defparameter *gcm-handler-arg* 0)      ; the argument of the handler GCM-NEXT-HANDLER returned
(defparameter *gcm-reserved* 0)         ; IO space reserved by cellGcmReserveIoMapSize
(defparameter *gcm-command-size* #x400)
(defparameter *gcm-segment-size* #x100)
(defparameter *gcm-last-flip-time* 0)
(defparameter *gcm-last-vblank-time* 0)  ; the clock at the last vblank (cellGcmGetLastSecondVTime)
(defparameter *gcm-trace* 0)

(defun gcm-reset ()
  (rsx-reset *gcm-rsx*)
  (setq *gcm-io-address* 0 *gcm-io-size* 0 *gcm-context* 0 *gcm-context-pointer* 0 *gcm-control* 0
        *gcm-segments* 0 *gcm-labels* 0 *gcm-offset-table* 0 *gcm-display-info* 0 *gcm-tile-info* 0
        *gcm-zcull-info* 0 *gcm-flip-handler* 0 *gcm-vblank-handler* 0 *gcm-user-handler* 0
        *gcm-queue-handler* 0 *gcm-graphics-handler* 0 *gcm-flip-mode* cell_gcm_display_vsync
        *gcm-vblank-count* 0 *gcm-vblank-handlers* 0 *gcm-handler-arg* 0 *gcm-reserved* 0
        *gcm-command-size* #x400 *gcm-segment-size* #x100 *gcm-last-flip-time* 0
        *gcm-last-vblank-time* 0)
  (dotimes (i 4096) (setf (aref *gcm-ea-io* i) #xFFFF)))

;;; ---- tracing -------------------------------------------------------------------------------------

(defun gcm-trace-word (x)
  (declare (type (unsigned-byte 32) x))
  (host-write-string " ")
  (host-write-hex x 1))

;; (gcm-trace "name" a b ...): one line when *GCM-TRACE* is 1
(defmacro gcm-trace (name &rest values)
  `(when (= *gcm-trace* 1)
     (host-write-string "gcm: ")
     (host-write-string ,name)
     ,@(mapcar (lambda (v) `(gcm-trace-word (ldb (byte 32 0) ,v))) values)
     (host-newline)))

;;; ---- the IO map ----------------------------------------------------------------------------------

(defun gcm-map (ea io size)
  "map SIZE bytes at EA to IO offset IO (multiples of 1 MiB), in the RSX, the
   reverse table and the guest's offset table"
  (declare (type (unsigned-byte 32) ea io size))
  (rsx-map-io *gcm-rsx* ea io size)
  (dotimes (i (ash size -20))
    (let ((e (+ (ash ea -20) i)) (o (+ (ash io -20) i)))
      (setf (aref *gcm-ea-io* e) o)
      (unless (= *gcm-offset-table* 0)
        (when (< e 3072) (mem-write 16 (+ *gcm-offset-table* (* 2 e)) o))
        (when (< o 512) (mem-write 16 (+ *gcm-offset-table* 6144 (* 2 o)) e))))))

(defun gcm-unmap (io size)
  "unmap SIZE bytes of IO space at IO"
  (declare (type (unsigned-byte 32) io size))
  (dotimes (i (ash size -20))
    (let ((o (+ (ash io -20) i)))
      (when (< o 512)
        (let ((ea (aref (rsx-io-map *gcm-rsx*) o)))
          (unless (= ea #xFFFF)
            (setf (aref *gcm-ea-io* ea) #xFFFF)
            (unless (= *gcm-offset-table* 0)
              (when (< ea 3072) (mem-write 16 (+ *gcm-offset-table* (* 2 ea)) #xFFFF))
              (mem-write 16 (+ *gcm-offset-table* 6144 (* 2 o)) #xFFFF)))))))
  (rsx-unmap-io *gcm-rsx* io size))

(defun gcm-io-offset (ea)
  "the IO offset of main memory at EA, or #xFFFFFFFF when it is not mapped"
  (declare (type (unsigned-byte 32) ea))
  (let ((o (aref *gcm-ea-io* (ash ea -20))))
    (if (= o #xFFFF) #xFFFFFFFF (logior (ash o 20) (ldb (byte 20 0) ea)))))

(defun gcm-io-free-p (io pages)
  "are PAGES IO pages from page IO all unmapped?"
  (declare (type (unsigned-byte 32) io pages))
  (dotimes (i pages t)
    (unless (= (aref (rsx-io-map *gcm-rsx*) (+ io i)) #xFFFF)
      (return nil))))

;;; ---- the service: run the RSX --------------------------------------------------------------------

(defconstant gcm-service-budget #x100000)  ; commands per call

(defun gcm-service ()
  "Run the RSX's FIFO from GET towards PUT -> its status (+RSX-IDLE+ when it
   caught up). Cheap when there is nothing to do. The PPU scheduler calls it
   whenever a thread yields, sleeps or waits and when every thread waits;
   the GCM functions that wait for the RSX call it themselves."
  (if (= *gcm-control* 0)
      +rsx-idle+
      (progn
        (rsx-run *gcm-rsx* gcm-service-budget)
        (rsx-status *gcm-rsx*))))

(defun gcm-vblank ()
  "A vertical blank (60 times a second, from the platform's timer): count it
   and owe the vblank handler a call"
  (setq *gcm-vblank-count* (wrap 32 (+ *gcm-vblank-count* 1))
        *gcm-last-vblank-time* (clock-now))
  (unless (= *gcm-vblank-handler* 0)
    (setq *gcm-vblank-handlers* (wrap 32 (+ *gcm-vblank-handlers* 1))))
  nil)

(defun gcm-next-handler ()
  "The next handler call the RSX owes the PPU -> the OPD of the handler (0
   for none); its argument is then *GCM-HANDLER-ARG*. Flip handlers first,
   then user handlers (the cause of each user command, in order), then
   vblank handlers. The scheduler runs it as an interrupt thread would:
   handler(arg), on a stack of its own."
  (let ((r *gcm-rsx*))
    (when (and (> (rsx-user-count r) 0) (= *gcm-user-handler* 0))
      (loop while (> (rsx-user-count r) 0) do (rsx-take-user-cause r)))   ; nobody to tell
    (cond ((and (> (rsx-flip-handlers r) 0) (/= *gcm-flip-handler* 0))
           (setf (rsx-flip-handlers r) (- (rsx-flip-handlers r) 1))
           (setq *gcm-handler-arg* 1)            ; the head
           *gcm-flip-handler*)
          ((> (rsx-user-count r) 0)
           (setq *gcm-handler-arg* (rsx-take-user-cause r))
           *gcm-user-handler*)
          ((> *gcm-vblank-handlers* 0)
           (setq *gcm-vblank-handlers* (- *gcm-vblank-handlers* 1) *gcm-handler-arg* 1)
           *gcm-vblank-handler*)
          (t
           (setf (rsx-flip-handlers r) 0)        ; nobody to tell
           0))))

;;; ---- the command buffer --------------------------------------------------------------------------

(defun gcm-next-segment (current)
  "the begin of the default command buffer's segment after the one CURRENT is in"
  (declare (type (unsigned-byte 32) current))
  (let ((k (floor (- current *gcm-io-address*) gcm-segment)))
    (if (>= (+ k 1) *gcm-segments*)
        (+ *gcm-io-address* #x1000)
        (+ *gcm-io-address* (* (+ k 1) gcm-segment)))))

(defun gcm-flush (context)
  "PUT to CONTEXT's current position (when it is the default context), then run the RSX"
  (declare (type (unsigned-byte 32) context))
  (when (= context *gcm-context*)
    (let ((o (gcm-io-offset (guest-ref cell-gcm-context-data current context))))
      (unless (= o #xFFFFFFFF)
        (guest-set cell-gcm-control put *gcm-control* o))))
  (gcm-service))

(defun gcm-wrap (context)
  "the default context's segment is full: flush it, end it with a jump to the
   next segment and continue there once the RSX has left it"
  (declare (type (unsigned-byte 32) context))
  (let* ((current (guest-ref cell-gcm-context-data current context))
         (next (gcm-next-segment current)))
    (gcm-flush context)
    (mem-write 32 current (logior #x20000000 (gcm-io-offset next)))    ; the old jump
    (guest-set cell-gcm-context-data begin context next)
    (guest-set cell-gcm-context-data current context next)
    (guest-set cell-gcm-context-data end context (- (+ (logand next (lognot (- gcm-segment 1))) gcm-segment) 4))
    (gcm-trace "wrap" current next (rsx-status *gcm-rsx*))
    cell_ok))

(defhle "cellGcmSys" "cellGcmCallback" ((context u32) (count u32))
  ;; context->callback of the default context: the RSX runs synchronously, so
  ;; once it has caught up with PUT the next segment is free
  (gcm-wrap context))

(defun gcm-reserve (context words)
  "room for WORDS words at CONTEXT's current position (wrapping the default context)"
  (declare (type (unsigned-byte 32) context words))
  (when (and (= context *gcm-context*)
             (> (+ (guest-ref cell-gcm-context-data current context) (* 4 words))
                (guest-ref cell-gcm-context-data end context)))
    (gcm-wrap context))
  nil)

(defun gcm-command (context method count a b)
  "write a command of COUNT (1 or 2) arguments A, B to METHOD at CONTEXT's current position"
  (declare (type (unsigned-byte 32) context method count a b))
  (gcm-reserve context (+ count 1))
  (let ((at (guest-ref cell-gcm-context-data current context)))
    (mem-write 32 at (logior (ash count 18) method))
    (mem-write 32 (+ at 4) a)
    (when (= count 2) (mem-write 32 (+ at 8) b))
    (guest-set cell-gcm-context-data current context (+ at 4 (* 4 count)))))

;; method addresses by name, at expansion time
(defmacro gcm-method (name) (rmi-base (rsx-find-method name)))

;;; ---- initialisation ------------------------------------------------------------------------------

;; the registers the real cellGcmInit leaves set: DMA objects and default surfaces
(defmacro gcm-initial-registers ()
  `(progn
     ,@(mapcar (lambda (p)
                 `(rsx-method *gcm-rsx* ,(rmi-base (rsx-find-method (first p))) ,(second p)))
               '((NV406E_SET_CONTEXT_DMA_SEMAPHORE #x66616661)
                 (NV4097_SET_CONTEXT_DMA_SEMAPHORE #x66606660)
                 (NV4097_SET_CONTEXT_DMA_REPORT #x66626660)
                 (NV4097_SET_CONTEXT_DMA_COLOR_A #xFEED0000) (NV4097_SET_CONTEXT_DMA_COLOR_B #xFEED0000)
                 (NV4097_SET_CONTEXT_DMA_COLOR_C #xFEED0000) (NV4097_SET_CONTEXT_DMA_COLOR_D #xFEED0000)
                 (NV4097_SET_CONTEXT_DMA_ZETA #xFEED0000)
                 (NV4097_SET_SURFACE_FORMAT #x121) (NV4097_SET_SURFACE_COLOR_TARGET 1)
                 (NV4097_SET_SURFACE_PITCH_A #x40) (NV4097_SET_SURFACE_PITCH_B #x40)
                 (NV4097_SET_SURFACE_PITCH_C #x40) (NV4097_SET_SURFACE_PITCH_D #x40)
                 (NV4097_SET_SURFACE_PITCH_Z #x40) (NV4097_SET_CONTROL0 #x100000)))))

(defhle "cellGcmSys" "_cellGcmInitBody" ((context u32) (cmd-size u32) (io-size u32) (io-address u32))
  (gcm-trace "_cellGcmInitBody" context cmd-size io-size io-address)
  (cond ((or (= context 0) (= io-address 0)) cell_gcm_error_failure)
        ((or (/= (logand io-address #xFFFFF) 0) (/= (logand io-size #xFFFFF) 0) (< cmd-size gcm-segment))
         cell_gcm_error_invalid_alignment)
        ((> io-size (ash gcm-io-pages 20)) cell_gcm_error_invalid_value)
        (t
         (gcm-reset)
         (let ((r *gcm-rsx*))
           (setq *gcm-io-address* io-address *gcm-io-size* io-size
                 *gcm-segments* (floor cmd-size gcm-segment)
                 *gcm-context* (hle-alloc (guest-sizeof cell-gcm-context-data) 16)
                 *gcm-context-pointer* context
                 *gcm-control* lv2-rsx-control
                 *gcm-labels* lv2-rsx-reports
                 *gcm-offset-table* (hle-alloc (* 2 (+ 3072 512)) 16)
                 *gcm-display-info* (hle-alloc (* 8 (guest-sizeof cell-gcm-display-info)) 16)
                 *gcm-tile-info* (hle-alloc (* 15 (guest-sizeof cell-gcm-tile-info)) 16)
                 *gcm-zcull-info* (hle-alloc (* 8 (guest-sizeof cell-gcm-zcull-info)) 16))
           (when (or (= *gcm-context* 0) (= *gcm-control* 0) (= *gcm-labels* 0) (= *gcm-offset-table* 0)
                     (= *gcm-display-info* 0) (= *gcm-tile-info* 0) (= *gcm-zcull-info* 0))
             (return-from hle cell_gcm_error_failure))
           (guest-fill *gcm-labels* gcm-label-area 0)
           (guest-fill lv2-rsx-driver-info lv2-rsx-driver-info-size 0)
           (guest-fill *gcm-offset-table* (* 2 (+ 3072 512)) #xFF)
           (guest-fill *gcm-display-info* (* 8 (guest-sizeof cell-gcm-display-info)) 0)
           (guest-fill *gcm-tile-info* (* 15 (guest-sizeof cell-gcm-tile-info)) 0)
           (guest-fill *gcm-zcull-info* (* 8 (guest-sizeof cell-gcm-zcull-info)) 0)
           ;; the RSX: its windows, the IO region at IO offset 0, the FIFO at the first segment
           (setf (rsx-io-base r) io-address (rsx-io-size r) io-size (rsx-control r) *gcm-control*
                 (rsx-label-base r) *gcm-labels* (rsx-driver-info r) lv2-rsx-driver-info (rsx-flip-status r) cell_gcm_display_flip_status_done)
           (gcm-map io-address 0 io-size)
           (gcm-initial-registers)
           (guest-set cell-gcm-control put *gcm-control* #x1000)
           (guest-set cell-gcm-control get *gcm-control* #x1000)
           (guest-set cell-gcm-control ref *gcm-control* #xFFFFFFFF)
           ;; the default context: the first segment after the 4 KiB reserved at the start
           (guest-set cell-gcm-context-data begin *gcm-context* (+ io-address #x1000))
           (guest-set cell-gcm-context-data end *gcm-context* (- (+ io-address gcm-segment) 4))
           (guest-set cell-gcm-context-data current *gcm-context* (+ io-address #x1000))
           (guest-set cell-gcm-context-data callback *gcm-context*
                      (hle-opd-address (hle-index "cellGcmSys" "cellGcmCallback")))
           (mem-write 32 context *gcm-context*)
           cell_ok))))

(defhle "cellGcmSys" "cellGcmGetConfiguration" ((config u32))
  (:returns void)
  (guest-set cell-gcm-config local-address config rsx-local-base)
  (guest-set cell-gcm-config io-address config *gcm-io-address*)
  (guest-set cell-gcm-config local-size config rsx-local-size)
  (guest-set cell-gcm-config io-size config *gcm-io-size*)
  (guest-set cell-gcm-config memory-frequency config 650000000)
  (guest-set cell-gcm-config core-frequency config 500000000))

(defhle "cellGcmSys" "cellGcmGetControlRegister" ()
  (:returns u32)
  *gcm-control*)

(defhle "cellGcmSys" "cellGcmGetDefaultCommandWordSize" ()
  (:returns u32)
  *gcm-command-size*)

(defhle "cellGcmSys" "cellGcmGetDefaultSegmentWordSize" ()
  (:returns u32)
  *gcm-segment-size*)

(defhle "cellGcmSys" "cellGcmInitDefaultFifoMode" ((mode s32)) cell_ok)
(defhle "cellGcmSys" "cellGcmSetDefaultFifoSize" ((buffer-size u32) (segment-size u32)) cell_ok)

(defhle "cellGcmSys" "cellGcmSetDefaultCommandBuffer" ()
  (:returns void)
  (unless (= *gcm-context-pointer* 0)
    (mem-write 32 *gcm-context-pointer* *gcm-context*)))

(defhle "cellGcmSys" "cellGcmSetDefaultCommandBufferAndSegmentWordSize" ((buffer-size u32) (segment-size u32))
  (if (or (/= (guest-ref cell-gcm-control put *gcm-control*) #x1000)
          (/= (guest-ref cell-gcm-control get *gcm-control*) #x1000)
          (< buffer-size (* 2 segment-size)) (>= segment-size #x80000000))
      cell_gcm_error_failure
      (progn (setq *gcm-command-size* buffer-size *gcm-segment-size* segment-size)
             cell_ok)))

;;; ---- labels and reports --------------------------------------------------------------------------

(defhle "cellGcmSys" "cellGcmGetLabelAddress" ((index u8))
  (:returns u32)
  (+ *gcm-labels* (* 16 index)))

(defun gcm-report-address (index location)
  (declare (type (unsigned-byte 32) index location))
  (if (= location cell_gcm_location_main)
      (rsx-io *gcm-rsx* (wrap 32 (+ gcm-report-main (* 16 (ldb (byte 20 0) index)))))
      (+ *gcm-labels* #x1400 (* 16 (ldb (byte 11 0) index)))))

(defhle "cellGcmSys" "cellGcmGetReportDataAddressLocation" ((index u32) (location u32))
  (:returns u32)
  (gcm-report-address index location))

(defhle "cellGcmSys" "cellGcmGetReportDataAddress" ((index u32))
  (:returns u32)
  (gcm-report-address index cell_gcm_location_local))

(defhle "cellGcmSys" "cellGcmGetReportDataLocation" ((index u32) (location u32))
  (:returns u32)
  (gcm-service)
  (mem-read 32 (+ (gcm-report-address index location) 8)))

(defhle "cellGcmSys" "cellGcmGetReport" ((type u32) (index u32))
  (:returns u32)
  (gcm-service)
  (if (or (< type 1) (> type 5))
      #xFFFFFFFF
      (mem-read 32 (+ (gcm-report-address index cell_gcm_location_local) 8))))

(defhle "cellGcmSys" "cellGcmGetTimeStamp" ((index u32))
  (:returns u64)
  (gcm-service)
  (mem-read 64 (gcm-report-address index cell_gcm_location_local)))

(defhle "cellGcmSys" "cellGcmGetTimeStampLocation" ((index u32) (location u32))
  (:returns u64)
  (gcm-service)
  (mem-read 64 (gcm-report-address index location)))

;;; ---- the IO map ----------------------------------------------------------------------------------

(defhle "cellGcmSys" "cellGcmAddressToOffset" ((address u32) (offset u32))
  (cond ((= offset 0) cell_gcm_error_failure)
        ((and (>= address rsx-local-base) (< (- address rsx-local-base) rsx-local-size))
         (mem-write 32 offset (- address rsx-local-base))
         cell_ok)
        ((= (gcm-io-offset address) #xFFFFFFFF) cell_gcm_error_failure)
        (t (mem-write 32 offset (gcm-io-offset address))
           cell_ok)))

(defhle "cellGcmSys" "cellGcmIoOffsetToAddress" ((io u32) (address u32))
  (let ((ea (rsx-io *gcm-rsx* io)))
    (if (or (= ea 0) (= address 0))
        cell_gcm_error_failure
        (progn (mem-write 32 address ea) cell_ok))))

(defhle "cellGcmSys" "cellGcmGetOffsetTable" ((table u32))
  (:returns void)
  (guest-set cell-gcm-offset-table io-address table *gcm-offset-table*)
  (guest-set cell-gcm-offset-table ea-address table (+ *gcm-offset-table* 6144)))

(defhle "cellGcmSys" "cellGcmGetMaxIoMapSize" ()
  (:returns u32)
  (- (ash gcm-io-pages 20) *gcm-reserved*))

(defhle "cellGcmSys" "cellGcmReserveIoMapSize" ((size u32))
  (cond ((/= (logand size #xFFFFF) 0) cell_gcm_error_invalid_alignment)
        ((> (+ size *gcm-reserved*) (ash gcm-io-pages 20)) cell_gcm_error_invalid_value)
        (t (setq *gcm-reserved* (+ *gcm-reserved* size)) cell_ok)))

(defhle "cellGcmSys" "cellGcmUnreserveIoMapSize" ((size u32))
  (cond ((/= (logand size #xFFFFF) 0) cell_gcm_error_invalid_alignment)
        ((> size *gcm-reserved*) cell_gcm_error_invalid_value)
        (t (setq *gcm-reserved* (- *gcm-reserved* size)) cell_ok)))

(defun gcm-map-checked (ea io size)
  (declare (type (unsigned-byte 32) ea io size))
  (cond ((or (= size 0) (/= (logand ea #xFFFFF) 0) (/= (logand io #xFFFFF) 0) (/= (logand size #xFFFFF) 0))
         cell_gcm_error_failure)
        ((or (= *gcm-control* 0) (> (+ (ash io -20) (ash size -20)) gcm-io-pages)) cell_gcm_error_failure)
        (t (gcm-map ea io size) cell_ok)))

(defhle "cellGcmSys" "cellGcmMapEaIoAddress" ((ea u32) (io u32) (size u32))
  (gcm-trace "cellGcmMapEaIoAddress" ea io size)
  (gcm-map-checked ea io size))

(defhle "cellGcmSys" "cellGcmMapEaIoAddressWithFlags" ((ea u32) (io u32) (size u32) (flags u32))
  (gcm-trace "cellGcmMapEaIoAddressWithFlags" ea io size flags)
  (gcm-map-checked ea io size))

(defhle "cellGcmSys" "cellGcmMapMainMemory" ((ea u32) (size u32) (offset u32))
  (gcm-trace "cellGcmMapMainMemory" ea size)
  (if (or (= size 0) (/= (logand ea #xFFFFF) 0) (/= (logand size #xFFFFF) 0) (= *gcm-control* 0))
      cell_gcm_error_failure
      (let ((pages (ash size -20)) (limit (- gcm-io-pages (ash *gcm-reserved* -20))))
        (dotimes (io limit cell_gcm_error_no_io_page_table)
          (when (and (<= (+ io pages) limit) (gcm-io-free-p io pages))
            (gcm-map ea (ash io 20) size)
            (mem-write 32 offset (ash io 20))
            (gcm-trace "  -> io" (ash io 20))
            (return cell_ok))))))

(defhle "cellGcmSys" "cellGcmMapLocalMemory" ((address u32) (size u32))
  (mem-write 32 address rsx-local-base)
  (mem-write 32 size rsx-local-size)
  cell_ok)

(defhle "cellGcmSys" "cellGcmUnmapIoAddress" ((io u32))
  ;; unmaps the run of pages mapped together from IO
  (if (or (/= (logand io #xFFFFF) 0) (>= (ash io -20) 512)
          (= (aref (rsx-io-map *gcm-rsx*) (ash io -20)) #xFFFF))
      cell_gcm_error_failure
      (let ((n 0) (first-ea (aref (rsx-io-map *gcm-rsx*) (ash io -20))))
        (loop while (and (< (+ (ash io -20) n) 512)
                         (= (aref (rsx-io-map *gcm-rsx*) (+ (ash io -20) n)) (+ first-ea n)))
              do (setq n (+ n 1)))
        (gcm-unmap io (ash n 20))
        cell_ok)))

(defhle "cellGcmSys" "cellGcmUnmapEaIoAddress" ((ea u32))
  (let ((io (gcm-io-offset ea)))
    (if (= io #xFFFFFFFF)
        cell_gcm_error_failure
        (call-hle "cellGcmSys" "cellGcmUnmapIoAddress" cpu (logand io #xFFF00000)))))

;;; ---- display buffers and flips -------------------------------------------------------------------

(defhle "cellGcmSys" "cellGcmSetDisplayBuffer"
    ((id u8) (offset u32) (pitch u32) (width u32) (height u32))
  (gcm-trace "cellGcmSetDisplayBuffer" id offset pitch width height)
  (if (> id 7)
      cell_gcm_error_failure
      (let ((r *gcm-rsx*) (info (+ *gcm-display-info* (* id (guest-sizeof cell-gcm-display-info)))))
        (setf (aref (rsx-display-offset r) id) offset (aref (rsx-display-pitch r) id) pitch
              (aref (rsx-display-width r) id) width (aref (rsx-display-height r) id) height)
        (when (> (+ id 1) (rsx-display-count r)) (setf (rsx-display-count r) (+ id 1)))
        (unless (= *gcm-display-info* 0)
          (guest-set cell-gcm-display-info offset info offset)
          (guest-set cell-gcm-display-info pitch info pitch)
          (guest-set cell-gcm-display-info width info width)
          (guest-set cell-gcm-display-info height info height))
        cell_ok)))

(defhle "cellGcmSys" "cellGcmGetDisplayInfo" ()
  (:returns u32)
  *gcm-display-info*)

(defhle "cellGcmSys" "cellGcmGetCurrentDisplayBufferId" ((id u32))
  (mem-write 8 id (rsx-flip-buffer *gcm-rsx*))
  cell_ok)

(defhle "cellGcmSys" "cellGcmGetFlipStatus" ()
  (:returns u32)
  (gcm-service)
  (rsx-flip-status *gcm-rsx*))

(defhle "cellGcmSys" "cellGcmResetFlipStatus" ()
  (:returns void)
  (setf (rsx-flip-status *gcm-rsx*) cell_gcm_display_flip_status_waiting))

(defhle "cellGcmSys" "cellGcmSetFlipStatus" ()
  (:returns void)
  (setf (rsx-flip-status *gcm-rsx*) cell_gcm_display_flip_status_done))

(defhle "cellGcmSys" "cellGcmSetFlipMode" ((mode u32))
  (:returns void)
  (gcm-trace "cellGcmSetFlipMode" mode)
  (setq *gcm-flip-mode* mode))

(defhle "cellGcmSys" "cellGcmSetFlipHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetFlipHandler" handler)
  (setq *gcm-flip-handler* handler))

(defhle "cellGcmSys" "cellGcmSetVBlankHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetVBlankHandler" handler)
  (setq *gcm-vblank-handler* handler))

(defhle "cellGcmSys" "cellGcmSetUserHandler" ((handler u32))
  (:returns void)
  (gcm-trace "cellGcmSetUserHandler" handler)
  (setq *gcm-user-handler* handler))

(defhle "cellGcmSys" "cellGcmSetQueueHandler" ((handler u32))
  (:returns void)
  (setq *gcm-queue-handler* handler))

(defhle "cellGcmSys" "cellGcmSetGraphicsHandler" ((handler u32))
  (:returns void)
  (setq *gcm-graphics-handler* handler))

(defun gcm-prepare-flip (context id)
  "write the flip of display buffer ID at CONTEXT's current position -> ID, or an error"
  (declare (type (unsigned-byte 32) context id))
  (gcm-trace "flip" context id)
  (if (> id 7)
      cell_gcm_error_failure
      (progn (gcm-command context (gcm-method GCM_FLIP_COMMAND) 1 id 0)
             id)))

(defhle "cellGcmSys" "cellGcmSetPrepareFlip" ((context u32) (id u32))
  (gcm-prepare-flip context id))

(defhle "cellGcmSys" "cellGcmSetFlip" ((context u32) (id u32))
  ;; the flip and the commands before it go to the RSX now
  (if (= (gcm-prepare-flip context id) cell_gcm_error_failure)
      cell_gcm_error_failure
      (progn (gcm-flush context)
             (setq *gcm-last-flip-time* (clock-now))
             cell_ok)))

(defhle "cellGcmSys" "_cellGcmSetFlipCommand" ((context u32) (id u32))
  (:returns void)
  (gcm-prepare-flip context id))

(defhle "cellGcmSys" "_cellGcmSetFlipCommandWithWaitLabel" ((context u32) (id u32) (label u32) (value u32))
  (:returns void)
  ;; wait for the label to hold VALUE, then flip
  (gcm-command context (gcm-method NV406E_SEMAPHORE_OFFSET) 2 (* 16 (ldb (byte 8 0) label)) value)
  (gcm-prepare-flip context id))

(defhle "cellGcmSys" "cellGcmSetFlipImmediate" ((id u8))
  ;; the flip, without the FIFO: display buffer ID now, the flip handler owed
  (gcm-trace "flip immediate" id)
  (cond ((> id 7) cell_gcm_error_failure)
        (t (rsx-flip *gcm-rsx* id)
           (setq *gcm-last-flip-time* (clock-now))
           cell_ok)))

(defhle "cellGcmSys" "cellGcmSetWaitFlip" ((context u32))
  (:returns void)
  ;; the FIFO waits until the last flip is done: label 1 is 0 (rsx-flip clears it)
  (gcm-command context (gcm-method NV406E_SEMAPHORE_OFFSET) 2 #x10 0))

(defhle "cellGcmSys" "cellGcmSetUserCommand" ((context u32) (cause u32))
  (:returns void)
  (gcm-command context (gcm-method GCM_SET_USER_COMMAND) 1 cause 0))

(defhle "cellGcmSys" "cellGcmGetLastFlipTime" ()
  (:returns u64)
  *gcm-last-flip-time*)

;; the time (system time, microseconds) of the last vblank of the second
;; field; the output is progressive, so of the last vblank
(defhle "cellGcmSys" "cellGcmGetLastSecondVTime" ()
  (:returns u64)
  *gcm-last-vblank-time*)

(defhle "cellGcmSys" "cellGcmGetVBlankCount" ()
  (:returns u64)
  *gcm-vblank-count*)

(defhle "cellGcmSys" "cellGcmGetCurrentField" ()
  (:returns u32)
  0)

(defhle "cellGcmSys" "cellGcmSetSecondVFrequency" ((frequency u32)) (:returns void) nil)
(defhle "cellGcmSys" "cellGcmSetVBlankFrequency" ((frequency u32)) (:returns void) nil)
(defhle "cellGcmSys" "cellGcmSetDebugOutputLevel" ((level s32)) (:returns void) nil)

;;; ---- tiles and z-cull ----------------------------------------------------------------------------

(defun gcm-set-tile (index location offset size pitch comp base bank)
  "check a tile region and record it in the guest's tile info -> CELL_OK or an error"
  (declare (type (unsigned-byte 32) index location offset size pitch comp base bank))
  (cond ((or (>= index 15) (>= base 2048) (>= bank 4)) cell_gcm_error_invalid_value)
        ((or (/= (logand offset #xFFFF) 0) (/= (logand size #xFFFF) 0) (/= (logand pitch #xFF) 0))
         cell_gcm_error_invalid_alignment)
        ((or (>= location 2) (and (/= comp 0) (or (< comp 7) (> comp 12)))) cell_gcm_error_invalid_enum)
        (t
         ;; TODO: the RSX does not untile; the tile region is recorded for the game
         (let ((t0 (+ *gcm-tile-info* (* index (guest-sizeof cell-gcm-tile-info))))
               (last (if (= size 0) 0 (- size 1))))
           (guest-set cell-gcm-tile-info tile t0
                      (logior (+ location 1) (ash bank 4) (ash (ash offset -16) 16) (ash location 31)))
           (guest-set cell-gcm-tile-info limit t0
                      (logior (ash (ash (wrap 32 (+ offset last)) -16) 16) (ash location 31)))
           (guest-set cell-gcm-tile-info pitch t0 (ash (ash pitch -8) 8))
           (guest-set cell-gcm-tile-info format t0
                      (wrap 32 (logior base (ash (+ base (ash last -16)) 13) (ash comp 26) (ash 1 30)))))
         cell_ok)))

(defhle "cellGcmSys" "cellGcmSetTile"
    ((index u8) (location u8) (offset u32) (size u32) (pitch u32) (comp u8) (base u16) (bank u8))
  (gcm-trace "cellGcmSetTile" index location offset size pitch comp base bank)
  (gcm-set-tile index location offset size pitch comp base bank))

;; the same region without binding it (RPCS3's cellGcmSys.cpp [RPCS3]): the
;; tile is in effect from cellGcmBindTile on
(defhle "cellGcmSys" "cellGcmSetTileInfo"
    ((index u8) (location u8) (offset u32) (size u32) (pitch u32) (comp u8) (base u16) (bank u8))
  (gcm-trace "cellGcmSetTileInfo" index location offset size pitch comp base bank)
  (gcm-set-tile index location offset size pitch comp base bank))

(defhle "cellGcmSys" "cellGcmBindTile" ((index u8))
  (if (>= index 15) cell_gcm_error_invalid_value cell_ok))

(defhle "cellGcmSys" "cellGcmUnbindTile" ((index u8))
  (if (>= index 15) cell_gcm_error_invalid_value cell_ok))

(defhle "cellGcmSys" "cellGcmSetInvalidateTile" ((index u8)) (:returns void) nil)

(defhle "cellGcmSys" "cellGcmGetTileInfo" ()
  (:returns u32)
  *gcm-tile-info*)

(defun gcm-zcull (index offset width height start z-format aa-format direction format s-func s-ref s-mask)
  (declare (type (unsigned-byte 32) index offset width height start z-format aa-format direction format
                 s-func s-ref s-mask))
  (if (>= index 8)
      cell_gcm_error_invalid_value
      (let ((z (+ *gcm-zcull-info* (* index (guest-sizeof cell-gcm-zcull-info)))))
        (guest-set cell-gcm-zcull-info region z
                   (logior 1 (ash (ldb (byte 4 0) z-format) 4) (ash (ldb (byte 4 0) aa-format) 8)))
        (guest-set cell-gcm-zcull-info size z
                   (wrap 32 (logior (ash (ash width -6) 22) (ash (ash height -6) 6))))
        (guest-set cell-gcm-zcull-info start z (logand start (lognot #xFFF)))
        (guest-set cell-gcm-zcull-info offset z offset)
        (guest-set cell-gcm-zcull-info status0 z
                   (wrap 32 (logior (ash (ldb (byte 1 0) direction) 1) (ash (ldb (byte 1 0) format) 2)
                                    (ash (ldb (byte 4 0) s-func) 12) (ash (ldb (byte 8 0) s-ref) 16)
                                    (ash (ldb (byte 8 0) s-mask) 24))))
        (guest-set cell-gcm-zcull-info status1 z (logior #x2000 (ash #x20 16)))
        cell_ok)))

(defhle "cellGcmSys" "cellGcmBindZcull"
    ((index u8) (offset u32) (width u32) (height u32) (start u32) (z-format u32) (aa-format u32)
     (direction u32) (format u32) (s-func u32) (s-ref u32) (s-mask u32))
  (gcm-trace "cellGcmBindZcull" index offset width height)
  (gcm-zcull index offset width height start z-format aa-format direction format s-func s-ref s-mask))

(defhle "cellGcmSys" "cellGcmSetZcull"
    ((index u8) (offset u32) (width u32) (height u32) (start u32) (z-format u32) (aa-format u32)
     (direction u32) (format u32) (s-func u32) (s-ref u32) (s-mask u32))
  (:returns void)
  (gcm-zcull index offset width height start z-format aa-format direction format s-func s-ref s-mask))

(defhle "cellGcmSys" "cellGcmUnbindZcull" ((index u8))
  (if (>= index 8) cell_gcm_error_invalid_value cell_ok))

(defhle "cellGcmSys" "cellGcmGetZcullInfo" ()
  (:returns u32)
  *gcm-zcull-info*)

;; the pitches a tile takes
(declaim (type (simple-array (unsigned-byte 32) (33)) *gcm-tiled-pitches*))
(defparameter *gcm-tiled-pitches*
  (make-array 33 :element-type '(unsigned-byte 32)
                 :initial-contents '(#x0000 #x0200 #x0300 #x0400 #x0500 #x0600 #x0700 #x0800
                                     #x0A00 #x0C00 #x0D00 #x0E00 #x1000 #x1400 #x1800 #x1A00
                                     #x1C00 #x2000 #x2800 #x3000 #x3400 #x3800 #x4000 #x5000
                                     #x6000 #x6800 #x7000 #x8000 #xA000 #xC000 #xD000 #xE000
                                     #x10000)))

(defun gcm-tiled-pitch (size)
  "the smallest tile pitch that holds SIZE bytes (0 for 0 or above #x10000)"
  (declare (type (unsigned-byte 32) size))
  (dotimes (i 32 0)
    (when (and (< (aref *gcm-tiled-pitches* i) size) (<= size (aref *gcm-tiled-pitches* (+ i 1))))
      (return (aref *gcm-tiled-pitches* (+ i 1))))))

(defhle "cellGcmSys" "cellGcmGetTiledPitchSize" ((size u32))
  (:returns u32)
  (gcm-tiled-pitch size))

(defhle-todo "cellGcmSys"
  "cellGcmInitSystemMode" "cellGcmTerminate" "cellGcmGetNotifyDataAddress"
  "cellGcmDumpGraphicsError" "cellGcmSortRemapEaIoAddress" "cellGcmInitCursor"
  "cellGcmSetCursorPosition" "cellGcmSetCursorDisable" "cellGcmSetCursorEnable" "cellGcmUpdateCursor"
  "cellGcmSetCursorImageOffset" "cellGcmGetDisplayBufferByFlipIndex")
