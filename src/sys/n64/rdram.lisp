;;;; rdram.lisp - RDRAM: its size, its hidden ninth bits, the chips' registers; the RDRAM interface (RI).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/memory/rdram.c, src/interfaces/ri.c and
;;;; include/aether64/bus.h ([N64BREW] "RDRAM", "RDRAM Interface").
;;;;
;;;; RDRAM is 4 MiB, or 8 MiB with the Expansion Pak (*RDRAM-SIZE*), at
;;;; physical 0 of the core's guest memory, big-endian as the console has
;;;; it. Each byte has a ninth bit the CPU never sees on its data bus; the
;;;; RDP keeps coverage in them. They are kept two to a 16-bit word, one
;;;; byte each (bit 1 the high byte's, bit 0 the low byte's), in guest
;;;; memory at +HIDDEN-BASE+ + paddr / 2, outside the N64's physical map. A
;;;; CPU write drives them with the lowest data bit of each 16-bit lane it
;;;; writes; in the MI's ebus test mode a read of RDRAM answers with the
;;;; four hidden bits of the word instead (bus.lisp). The RDP owns them
;;;; (src/isa/rdp/state.lisp: rdp-hidden-write32, rdp-hidden-read32); the
;;;; machine's writers call its functions, and its RDRAM size follows
;;;; *RDRAM-SIZE* (n64-reset).
;;;;
;;;; The chips' registers (0x03F0_0000): 03F0_0000h + 400h * ID reaches the
;;;; chip whose DeviceId is ID, where IDs count MiB and a chip ignores the
;;;; ID bits inside its size (a 2 MiB chip answers 0 and 1, the Expansion
;;;; Pak's 4 MiB chip 4 to 7); bit 19 (03F8_0000h) broadcasts a write to
;;;; every chip. The chips are on a chain: an access reaches a chip only if
;;;; every chip before it has DeviceEnable (Mode bit 1) set, which is how
;;;; IPL3 gives each chip its own ID. The registers are byte-swapped on the
;;;; bus; they repeat every 40h bytes, numbers 10 to 15 read 0. The odd
;;;; ones (DeviceId, Mode, Manufacturer) read 0 unless MI_MODE has its RDRAM
;;;; register mode. Only the register file is modelled: memory stays at 0
;;;; whatever the IDs say.
;;;;
;;;; The RI (0470_0000h): eight registers (MODE CONFIG CURRENT_LOAD SELECT
;;;; REFRESH LATENCY RERROR WERROR), stored; only boot code uses them.
;;;;
;;;; LLE only: the hidden bits' update by CPU writes and their ebus-test
;;;; reads (bus.lisp); the chips' registers read back (in HLE they read 0
;;;; and writes are dropped: IPL3 finds the RI already configured and skips
;;;; sizing, boot.lisp).

(in-package :sys.n64)

(defconstant +rdram-4mb+ #x400000)
(defconstant +rdram-8mb+ #x800000)
(defconstant +hidden-base+ +rdp-hidden-base+)  ; the hidden bits, paddr / 2: the RDP's (src/isa/rdp)

(declaim (type u32 *rdram-size*))
(defparameter *rdram-size* +rdram-8mb+)

;;; ---- the chips' registers ------------------------------------------------------------------------

(defconstant rr-type 0)
(defconstant rr-id 1)
(defconstant rr-delay 2)
(defconstant rr-mode 3)
(defconstant rr-ras 6)
(defconstant rr-manufacturer 9)

(declaim (type (simple-array (unsigned-byte 32) (30)) *chip-regs*)
         (type (simple-array (unsigned-byte 16) (3)) *chip-id*)
         (type (simple-array (unsigned-byte 8) (3)) *chip-mib*)
         (type u8 *chips*))
(defparameter *chip-regs* (make-array 30 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *chip-id* (make-array 3 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *chip-mib* (make-array 3 :element-type '(unsigned-byte 8) :initial-element 2))
(defparameter *chips* 2)

(defmacro chip-reg (c r) `(aref *chip-regs* (+ (* 10 ,c) ,r)))

(defun id-encode (id)
  "DeviceId keeps the ID's bits 0-5 in bits 2-7, 6-14 in 15-23 and 15 in 31"
  (declare (type u32 id))
  (logior (ash (logand id #x3F) 2) (ash (logand (ash id -6) #x1FF) 15) (ash (logand (ash id -15) 1) 31)))

(defun id-decode (v)
  (declare (type u32 v))
  (logior (logand (ash v -2) #x3F) (ash (logand (ash v -15) #x1FF) 6) (ash (ash v -31) 15)))

(defun rdram-reset-chips (configured)
  "the chips at power on (all at ID 0, disabled), or with CONFIGURED 1 as a retail IPL3 leaves them"
  (declare (type u8 configured))
  (setq *chips* (if (> *rdram-size* +rdram-4mb+) 3 2))
  (dotimes (i 3)
    (dotimes (r 10) (setf (chip-reg i r) 0))
    (setf (aref *chip-id* i) 0 (aref *chip-mib* i) (if (< i 2) 2 4))
    ;; NEC parts: 2 banks of 512 rows of 2 KiB, 9-bit bytes
    (setf (chip-reg i rr-type) #x100019B4 (chip-reg i rr-manufacturer) #x00050000)
    (when (= configured 1)
      (setf (aref *chip-id* i) (* 2 i)
            (chip-reg i rr-id) (id-encode (* 2 i))
            (chip-reg i rr-delay) #x08183828          ; write 1, ack 3, read 7, ack window 5
            (chip-reg i rr-mode) #xC6                 ; auto current, X2, auto-skip, enabled
            (chip-reg i rr-ras) #x040A1C10)))         ; precharge 1, sense 7, restore 10 / 4
  nil)

(defun chip-at (p)
  "the chip an access to P reaches -> its index, or 3 for none"
  (declare (type u32 p))
  (let ((id (logand (ash p -10) #x1FF)) (found 3))
    (declare (type u32 id) (type u8 found))
    (dotimes (i *chips*)
      (when (= found 3)
        (let ((mask (logand (lognot (- (aref *chip-mib* i) 1)) #xFFFF)))
          (cond ((= (logand id mask) (logand (aref *chip-id* i) mask)) (setq found i))
                ((not (logbitp 1 (chip-reg i rr-mode))) (setq found 4))))))   ; the chain stops here
    (if (= found 4) 3 found)))

(defun chip-write (c r v mask)
  (declare (type u8 c r) (type u32 v mask))
  (unless (or (= r rr-type) (= r rr-manufacturer) (>= r 10))
    (setf (chip-reg c r) (logior (logand (chip-reg c r) (lognot mask)) (logand v mask)))
    (when (= r rr-id) (setf (aref *chip-id* c) (id-decode (chip-reg c r)))))
  nil)

(defun rdram-reg-read (p)
  (declare (type u32 p))
  ;; LLE: the chips' registers (only the PIF ROM and IPL3's sizing read them)
  (build-case
    (:hle 0)
    (t (let ((c (chip-at p)) (r (logand (ash p -2) #xF)))
         (cond ((/= (logand p #x80000) 0) 0)            ; broadcast: writes only
               ((or (= c 3) (>= r 10)) 0)
               ((and (logbitp 0 r) (not (logbitp 9 *mi-mode*))) 0)
               (t (let ((v (chip-reg c r)))
                    ;; Delay: each byte holds a 3-bit delay in bits 5:3, above its field's fixed width
                    (when (= r rr-delay) (setq v (logior (logand v #x38383838) #x03020303)))
                    (bswap 32 v))))))))

(defun rdram-reg-write (p v mask)
  (declare (type u32 p v mask))
  ;; LLE: the chips' registers (see rdram-reg-read)
  (build-case
    (:hle nil)
    (t (let ((r (logand (ash p -2) #xF)) (bv (bswap 32 v)) (bm (bswap 32 mask)))
         (if (/= (logand p #x80000) 0)
             (dotimes (i *chips*) (chip-write i r bv bm))
             (let ((c (chip-at p)))
               (unless (= c 3) (chip-write c r bv bm)))))))
  nil)

;;; ---- the RI ---------------------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 32) (8)) *ri*))
(defparameter *ri* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))

(defun ri-read (p)
  (declare (type u32 p))
  (aref *ri* (ash (logand p #x1F) -2)))

(defun ri-write (p v mask)
  (declare (type u32 p v mask))
  (let ((i (ash (logand p #x1F) -2)))
    (setf (aref *ri* i) (logior (logand (aref *ri* i) (lognot mask)) (logand v mask))))
  nil)

(defun ri-reset ()
  (dotimes (i 8) (setf (aref *ri* i) 0))
  nil)

;;; ---- code lines -----------------------------------------------------------------------------------
;; A recompiler (src/rec/mipsi386.lisp) translates the CPU's code from
;; RDRAM; what it translated must not change under it. It marks the 256-byte
;; lines it read code from (*CODE-LINES*); a write to RDRAM, by the CPU or a
;; DMA, into a marked line unmarks it and queues it (*CODE-DIRTY*), and the
;; recompiler drops the blocks that may hold its code before it runs
;; another (all of them when more lines were written than the queue holds:
;; *CODE-OVERFLOW*). Data next to code shares a 4 KiB page with it, not a
;; line, mostly ([OPTN64] core/hle/codetrack.s tracks 256-byte lines too).
;; A build whose CPU runs in its interpreter only (the interp switch) has
;; none of this.

(defconstant +code-queue+ 64)
(declaim (type (simple-array u8 (32768)) *code-lines*) (type (simple-array u32 (64)) *code-dirty*)
         (type u8 *code-ndirty* *code-overflow*))
(defparameter *code-lines* (make-array 32768 :element-type '(unsigned-byte 8) :initial-element 0)
  "1 for each 256-byte line of RDRAM (8 MiB) a recompiled block holds code of")
(defparameter *code-dirty* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "the marked lines written since the recompiler last looked")
(defparameter *code-ndirty* 0)
(defparameter *code-overflow* 0 "1: more lines were written than *CODE-DIRTY* holds")

(defun code-line-check (p)
  (declare (type u32 p))
  (let ((ln (ash p -8)))
    (when (and (< ln 32768) (/= (aref *code-lines* ln) 0))
      (setf (aref *code-lines* ln) 0)
      (if (< *code-ndirty* +code-queue+)
          (progn (setf (aref *code-dirty* *code-ndirty*) ln)
                 (setq *code-ndirty* (+ *code-ndirty* 1)))
          (setq *code-overflow* 1))))
  nil)

(defmacro code-write (p)
  "RDRAM at physical P is written (header)"
  `(build-case (:interp nil) (t (code-line-check ,p))))
