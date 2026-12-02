;;;; state.lisp - the RSX machine: registers, abstract state, memory windows, the FIFO's own state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RSX's state is its method registers (the last value written to each
;;;; of the 16384 method addresses), the abstract graphics state the methods
;;;; derive from them (GFX, src/core/gfx.lisp), and what the registers cannot
;;;; hold: the transform program and constants, the call return address, the
;;;; draw being collected between SET_BEGIN_END methods.
;;;;
;;;; Memory. The RSX addresses memory by offset within a location:
;;;;   local (CELL_GCM_LOCATION_LOCAL 0, DMA object #xFEED0000)  RSX local
;;;;     memory, at LOCAL-BASE (#xC0000000) in the guest's address space
;;;;   main (CELL_GCM_LOCATION_MAIN 1, DMA object #xFEED0001)  main memory
;;;;     through the IO map; the HLE maps IO offset 0 at IO-BASE, linearly
;;;;   semaphores (#x66606660 read/write, #x66616661 read)  the label area
;;;;     at LABEL-BASE; reports (#x66626660) at LABEL-BASE + #x1400
;;;; The FIFO's GET and PUT are IO offsets. CONTROL is the effective address
;;;; of the CellGcmControl registers: PUT at +0, GET at +4, REF at +8.
;;;;
;;;; IO map. The HLE maps main memory into the IO space in 1 MiB pages
;;;; (cellGcmMapEaIoAddress, cellGcmMapMainMemory): IO-MAP holds the
;;;; effective page of each of the 512 IO pages (#xFFFF unmapped). Until
;;;; the first page is mapped, IO offset 0 is at IO-BASE and the space is
;;;; linear (what the tests set up by hand).
;;;;
;;;; Display. The HLE registers up to 8 display buffers (offsets in local
;;;; memory); a flip method selects one, marks the flip done (FLIP-STATUS 0,
;;;; CELL_GCM_DISPLAY_FLIP_STATUS_DONE) and counts a flip handler call for
;;;; the HLE to deliver.
;;;;
;;;; Events. Each clear, draw and flip calls (RSX-EVENT rsx kind) after the
;;;; abstract state records it (gfx-clear, gfx-draw, FLIP-BUFFER). Here it
;;;; does nothing; the presenter (src/present) defines it again to turn each
;;;; event into Vulkan commands while the state is that of the event. A
;;;; build without a presenter (the HLE tests, the disc test) keeps this one.

(in-package :isa.rsx)

(defconstant +rsx-running+ 0)
(defconstant +rsx-idle+ 1)           ; GET reached PUT
(defconstant +rsx-spin+ 2)           ; a jump to itself: waiting for the PPU to patch it
(defconstant +rsx-blocked+ 3)        ; a semaphore acquire that does not hold yet
(defconstant +rsx-limit+ 4)          ; the command budget of RSX-RUN ran out
(defconstant +rsx-error+ 5)          ; an invalid command, a call within a call, a return without one

(defmacro rsx-program-words () 2176)    ; 544 transform instructions of 4 words
(defmacro rsx-constant-words () 1872)   ; 468 transform constants of 4 words

(defstruct (rsx (:conc-name rsx-))
  (gfx (make-gfx) :type gfx)
  (regs (make-array 16384 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16384)))
  ;; memory windows, set by the HLE (cellGcmSys)
  (io-base 0 :type u32)
  (io-size 0 :type u32)
  (local-base #xC0000000 :type u32)
  (control 0 :type u32)
  (label-base 0 :type u32)
  (driver-info 0 :type u32)             ; the driver's info area (per-head flip flags), 0 none
  ;; the command processor
  (status 0 :type u8)
  (call-return 3 :type u32)             ; 3: no call in progress
  (commands 0 :type u32)                ; commands processed
  ;; the draw being collected between SET_BEGIN_END(primitive) and SET_BEGIN_END(0)
  (draw-open 0 :type u1)
  (draw-kind 0 :type u8)
  (draw-first 0 :type u32)
  (draw-count 0 :type u32)
  ;; the transform (vertex) program engine
  (program (make-array 2176 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2176)))
  (program-uploads 0 :type u32)         ; words uploaded so far: part of the program's identity
  (constants (make-array 1872 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (1872)))
  ;; the IO map: effective 1 MiB page of each IO page, #xFFFF unmapped
  (io-map (make-array 512 :element-type '(unsigned-byte 16) :initial-element #xFFFF)
   :type (simple-array (unsigned-byte 16) (512)))
  (io-mapped 0 :type u1)                ; 1 once a page is mapped: IO-BASE is no longer used
  ;; display buffers (cellGcmSetDisplayBuffer): offsets in local memory
  (display-offset (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-pitch (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-width (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-height (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (display-count 0 :type u8)
  ;; flips and transfers
  (flips 0 :type u32)
  (flip-buffer 0 :type u32)
  (flip-status 0 :type u8)              ; 0 done, 1 waiting (cellGcmResetFlipStatus)
  (flip-handlers 0 :type u32)           ; flip handler calls owed to the PPU
  ;; user interrupts (GCM_SET_USER_COMMAND) owed to the PPU: their causes,
  ;; the oldest at USER-HEAD
  (user-causes (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (user-head 0 :type u8)
  (user-count 0 :type u8)
  (transfers 0 :type u32))

;; a machine as MAKE-RSX makes it, in place (the HLE's RSX is a global)
(defmacro rsx-fill (array n value)
  (let ((a (gensym "A")))
    `(let ((,a ,array)) (dotimes (i ,n) (setf (aref ,a i) ,value)))))

(defmacro define-rsx-reset ()
  `(defun rsx-reset (rsx)
     "RSX as it was made: registers, state, windows, FIFO, display"
     (declare (type rsx rsx))
     (let ((gfx (rsx-gfx rsx)))
       ,@(mapcar (lambda (f)
                   (let* ((acc (gfx-sym 'gfx (gff-slot f)))
                          (elt (gfx-lisp-type (gff-type f)))
                          (init (or (gff-default f) (if (eq elt 'single-float) 0.0 0))))
                     (if (and (gff-index f) (not (gff-count f)))
                         `(rsx-fill (,acc gfx) ,(gff-index f) ,init)
                         `(setf (,acc gfx) ,init))))
                 *gfx-fields*))
     (rsx-fill (rsx-regs rsx) 16384 0)
     (rsx-fill (rsx-program rsx) 2176 0)
     (rsx-fill (rsx-constants rsx) 1872 0)
     (rsx-fill (rsx-io-map rsx) 512 #xFFFF)
     (rsx-fill (rsx-display-offset rsx) 8 0)
     (rsx-fill (rsx-display-pitch rsx) 8 0)
     (rsx-fill (rsx-display-width rsx) 8 0)
     (rsx-fill (rsx-display-height rsx) 8 0)
     (rsx-fill (rsx-user-causes rsx) 16 0)
     (setf (rsx-io-base rsx) 0 (rsx-io-size rsx) 0 (rsx-local-base rsx) #xC0000000
           (rsx-control rsx) 0 (rsx-label-base rsx) 0 (rsx-driver-info rsx) 0 (rsx-status rsx) 0 (rsx-call-return rsx) 3
           (rsx-commands rsx) 0 (rsx-draw-open rsx) 0 (rsx-draw-kind rsx) 0 (rsx-draw-first rsx) 0
           (rsx-draw-count rsx) 0 (rsx-program-uploads rsx) 0 (rsx-io-mapped rsx) 0
           (rsx-display-count rsx) 0 (rsx-flips rsx) 0 (rsx-flip-buffer rsx) 0 (rsx-flip-status rsx) 0
           (rsx-flip-handlers rsx) 0 (rsx-user-head rsx) 0 (rsx-user-count rsx) 0 (rsx-transfers rsx) 0)
     nil))
(define-rsx-reset)

(defconstant +rsx-event-clear+ 1)    ; (gs clear ...) holds the clear
(defconstant +rsx-event-draw+ 2)     ; (gs draw ...) holds the draw, the state is the draw's
(defconstant +rsx-event-flip+ 3)     ; RSX-FLIP-BUFFER is shown

;; a machine defines it again (src/sys/ps3/present.lisp): no direct calls
(declaim (notinline rsx-event))

(defun rsx-event (rsx kind)
  "the RSX's event sink: called after each clear, draw and flip (KIND
   +RSX-EVENT-...+). Nothing here; a machine defines it again for its presenter."
  (declare (type rsx rsx) (type u8 kind) (ignorable rsx kind))
  nil)

(defun rsx-io (rsx offset)
  "the effective address of IO offset OFFSET (0 if it is not mapped)"
  (declare (type rsx rsx) (type u32 offset))
  (if (= (rsx-io-mapped rsx) 0)
      (wrap 32 (+ (rsx-io-base rsx) offset))
      (let ((page (ash offset -20)))
        (if (or (>= page 512) (= (aref (rsx-io-map rsx) page) #xFFFF))
            0
            (logior (ash (aref (rsx-io-map rsx) page) 20) (ldb (byte 20 0) offset))))))

(defun rsx-map-io (rsx ea io size)
  "map SIZE bytes of main memory at EA to IO offset IO (all multiples of 1 MiB)"
  (declare (type rsx rsx) (type u32 ea io size))
  (setf (rsx-io-mapped rsx) 1)
  (dotimes (i (ash size -20))
    (let ((page (+ (ash io -20) i)))
      (when (< page 512)
        (setf (aref (rsx-io-map rsx) page) (ldb (byte 16 0) (+ (ash ea -20) i))))))
  nil)

(defun rsx-unmap-io (rsx io size)
  "unmap SIZE bytes of IO space at IO (multiples of 1 MiB)"
  (declare (type rsx rsx) (type u32 io size))
  (dotimes (i (ash size -20))
    (let ((page (+ (ash io -20) i)))
      (when (< page 512)
        (setf (aref (rsx-io-map rsx) page) #xFFFF))))
  nil)

(defun rsx-address (rsx location offset)
  "the effective address of OFFSET in LOCATION (a CELL_GCM_LOCATION_ or a DMA object), 0 if unknown"
  (declare (type rsx rsx) (type u32 location offset))
  (case location
    ((0 #xFEED0000) (wrap 32 (+ (rsx-local-base rsx) offset)))
    ((1 #xFEED0001) (rsx-io rsx offset))
    ((#x66606660 #x66616661) (wrap 32 (+ (rsx-label-base rsx) offset)))
    (#x66626660 (wrap 32 (+ (rsx-label-base rsx) #x1400 offset)))
    (otherwise 0)))

(defun rsx-bit (value bit)
  "1 when bit BIT of VALUE is set"
  (declare (type u32 value) (type u8 bit))
  (ldb (byte 1 bit) value))

(defun rsx-unorm8 (value shift)
  "the byte of VALUE at SHIFT as a float in [0, 1]"
  (declare (type u32 value) (type u8 shift))
  (/ (float (ldb (byte 8 shift) value) 1.0) 255.0))
