;;;; mmapper.lisp - LV2's mmapper: address areas and the memory mapped into them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A process reserves address areas (sys_mmapper_allocate_address: a
;;;; multiple of 256 MiB, aligned to 256 MiB..2 GiB), allocates memory
;;;; objects (sys_mmapper_allocate_shared_memory: 64 KiB or 1 MiB pages,
;;;; taken from the user memory sys_memory_allocate also takes from) and
;;;; maps a memory object at an address inside an area, chosen
;;;; (sys_mmapper_map_shared_memory) or searched for
;;;; (sys_mmapper_search_and_map). sysPrxForUser's sys_mmapper_*_memory
;;;; wrap the syscalls with the key SYS_MMAPPER_NO_SHM_KEY. The checks,
;;;; error codes and syscall numbers follow RPCS3's sys_mmapper.cpp,
;;;; sys_mmapper_.cpp and lv2.cpp, and the IPC key rules its sys_sync.h
;;;; (lv2_obj::create) [RPCS3] (facts only).
;;;;
;;;; The platform maps all of guest memory, so mapping is bookkeeping, with
;;;; what the guest can see of physical memory kept: a memory object is
;;;; zero when first mapped, and its contents follow it when it is mapped
;;;; again elsewhere. One mapping of an object at a time: a second one
;;;; (LV2 would alias the pages) is refused with CELL_EBUSY and said.
;;;;
;;;; Areas are searched from 0x10000000 up, as LV2 does, past what this
;;;; machine holds already: main memory, the HLE's objects and the user
;;;; memory (below 0x40000000), LV2's RSX context (0x40000000), the
;;;; loader's staging area (0x60000000..0x7FFFFFFF, src/lib/util.lisp) and
;;;; everything from 0xC0000000 (RSX local memory, stacks). A game's first
;;;; area is 0x50000000, as on the console; its third is 0x80000000, where
;;;; LV2 would give 0x70000000.

(in-package :sys.ps3.lv2)

(defconstant sys_memory_page_size_mask #xF00)
(defconstant sys_mmapper_no_shm_key #xFFFF000000000000)

(defconstant mm-area-max 16)
(defconstant mm-area-unit #x10000000)          ; areas are multiples of 256 MiB
(defconstant mm-search-start #x10000000)
(defconstant mm-search-end #xC0000000)

;; the areas: base 0 is a free slot
(declaim (type (simple-array (unsigned-byte 32) (16)) *mm-area-base* *mm-area-size* *mm-area-flags*))
(defparameter *mm-area-base* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mm-area-size* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mm-area-flags* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

;; a memory object (OBJ-MEM): its size, page alignment, the address it is
;; mapped at (0: none) and the one it was last mapped at (0: never)
(defmacro mem-size (s) `(aref *obj-a* ,s))
(defmacro mem-align (s) `(aref *obj-b* ,s))
(defmacro mem-mapped (s) `(aref *obj-c* ,s))
(defmacro mem-last (s) `(aref *obj-d* ,s))

(defun mm-reset ()
  (setq *mm-used* 0)
  (dotimes (i mm-area-max)
    (setf (aref *mm-area-base* i) 0 (aref *mm-area-size* i) 0 (aref *mm-area-flags* i) 0)))

(defun mm-overlap-p (a asize b bsize)
  (declare (type (unsigned-byte 64) a asize b bsize))
  (and (< a (+ b bsize)) (< b (+ a asize))))

(defun mm-reserved-p (addr size)
  "T when [ADDR, ADDR+SIZE) meets what the machine holds, or an area"
  (declare (type (unsigned-byte 64) addr size))
  (or (mm-overlap-p addr size 0 #x50000000)               ; main, HLE, user memory, RSX context
      (mm-overlap-p addr size #x60000000 #x20000000)      ; the loader's staging area
      (mm-overlap-p addr size mm-search-end #x40000000)
      (let ((hit 0))
        (declare (type (unsigned-byte 1) hit))
        (dotimes (i mm-area-max)
          (when (and (/= (aref *mm-area-base* i) 0)
                     (mm-overlap-p addr size (aref *mm-area-base* i) (aref *mm-area-size* i)))
            (setq hit 1)))
        (= hit 1))))

(defun mm-area-of (addr)
  "the area slot holding ADDR, or MM-AREA-MAX"
  (declare (type (unsigned-byte 32) addr))
  (dotimes (i mm-area-max mm-area-max)
    (let ((b (aref *mm-area-base* i)))
      (when (and (/= b 0) (>= addr b) (< (- addr b) (aref *mm-area-size* i)))
        (return i)))))

(defun mm-area-page (a)
  "the page size of area slot A"
  (declare (type (unsigned-byte 32) a))
  (if (= (logand (aref *mm-area-flags* a) sys_memory_page_size_mask) sys_memory_page_size_64k)
      #x10000
      #x100000))

(defun mm-range-free-p (addr size)
  "T when no memory object is mapped in [ADDR, ADDR+SIZE)"
  (declare (type (unsigned-byte 64) addr size))
  (let ((free 1))
    (declare (type (unsigned-byte 1) free))
    (dotimes (i obj-max)
      (when (and (= (aref *obj-kind* i) obj-mem) (/= (mem-mapped i) 0)
                 (mm-overlap-p addr size (mem-mapped i) (mem-size i)))
        (setq free 0)))
    (= free 1)))

(defun mm-place (s addr)
  "map memory object S at ADDR: zero the first time, its contents moved after"
  (declare (type (unsigned-byte 32) s addr))
  (let ((last (mem-last s)) (n (ash (mem-size s) -3)))
    (if (= last 0)
        (dotimes (i n) (mem-write 64 (+ addr (* 8 i)) 0))
        (when (/= last addr)
          (dotimes (i n) (mem-write 64 (+ addr (* 8 i)) (mem-read 64 (+ last (* 8 i)))))))
    (setf (mem-mapped s) addr (mem-last s) addr)))

;;; ---- address areas ---------------------------------------------------------------

(deflv2 330 "sys_mmapper_allocate_address" ((size u64) (flags u64) (alignment u64) (alloc-addr u32))
  (let ((align (if (= alignment 0) mm-area-unit alignment))
        (page (logand flags sys_memory_page_size_mask)))
    (cond ((/= (mod size mm-area-unit) 0) cell_ealign)
          ((> size #xFFFFFFFF) cell_enomem)
          ((not (or (= page 0) (= page sys_memory_page_size_64k) (= page sys_memory_page_size_1m)))
           cell_einval)
          ;; access rights with SPU page-fault notification need an SPU right
          ((and (/= (logand flags #xFF) 0) (/= (logand flags #x10000) 0) (= (logand flags 3) 0))
           cell_einval)
          ((not (or (= align #x10000000) (= align #x20000000) (= align #x40000000) (= align #x80000000)))
           cell_ealign)
          ;; as sys_memory_allocate here: a null out-pointer
          ((= alloc-addr 0) cell_efault)
          (t
           (let ((slot mm-area-max))
             (dotimes (i mm-area-max)
               (when (and (= slot mm-area-max) (= (aref *mm-area-base* i) 0)) (setq slot i)))
             (when (or (= size 0) (= slot mm-area-max)) (return-from hle cell_enomem))
             ;; the first ALIGN boundary at or above the search's start
             (let ((a (* align (ceiling mm-search-start align))))
               (declare (type (unsigned-byte 64) a))
               (loop while (<= (+ a size) mm-search-end) do
                 (unless (mm-reserved-p a size)
                   (setf (aref *mm-area-base* slot) a (aref *mm-area-size* slot) size
                         (aref *mm-area-flags* slot) flags)
                   (mem-write 32 alloc-addr a)
                   (return-from hle cell_ok))
                 (setq a (+ a align))))
             cell_enomem)))))

(deflv2 331 "sys_mmapper_free_address" ((addr u32))
  (let ((a (mm-area-of addr)))
    (cond ((or (= a mm-area-max) (/= (aref *mm-area-base* a) addr)) cell_einval)
          ((not (mm-range-free-p addr (aref *mm-area-size* a))) cell_ebusy)
          (t (setf (aref *mm-area-base* a) 0 (aref *mm-area-size* a) 0 (aref *mm-area-flags* a) 0)
             cell_ok))))

;;; ---- memory objects --------------------------------------------------------------

(deflv2 332 "sys_mmapper_allocate_shared_memory" ((ipc-key u64) (size u64) (flags u64) (mem-id u32))
  (let ((page (logand flags sys_memory_page_size_mask)))
    (cond ((= size 0) cell_ealign)
          ((not (or (= page 0) (= page sys_memory_page_size_64k) (= page sys_memory_page_size_1m)))
           cell_einval)
          ((/= (mod size (if (= page sys_memory_page_size_64k) #x10000 #x100000)) 0) cell_ealign)
          ((= mem-id 0) cell_efault)
          (t
           (let ((align (if (= page sys_memory_page_size_64k) #x10000 #x100000)))
             (when (/= ipc-key sys_mmapper_no_shm_key)
               ;; a key names memory shared between processes; this process
               ;; already holding it is EEXIST, or EPERM for another shape
               (let ((found obj-max))
                 (dotimes (i obj-max)
                   (when (and (= found obj-max) (= (aref *obj-kind* i) obj-mem)
                              (= (aref *obj-key* i) ipc-key))
                     (setq found i)))
                 (cond ((/= found obj-max)
                        (return-from hle (if (and (= (mem-size found) size) (= (mem-align found) align))
                                             cell_eexist
                                             cell_eperm)))
                       ;; neither SYS_SYNC_NEWLY_CREATED (0xC000) nor NOT_CARE (0x8000): find only
                       ((= (logand flags #x8000) 0) (return-from hle cell_esrch)))))
             (when (> size (user-memory-free)) (return-from hle cell_enomem))
             (obj-create obj-mem 0 mem-id
               (setf (mem-size slot) size (mem-align slot) align
                     (aref *obj-key* slot) (if (= ipc-key sys_mmapper_no_shm_key) 0 ipc-key))
               (setq *mm-used* (+ *mm-used* size))))))))

(deflv2 329 "sys_mmapper_free_shared_memory" ((mem-id u32))
  (let ((s (obj-find mem-id obj-mem)))
    (cond ((= s obj-max) cell_esrch)
          ((/= (mem-mapped s) 0) cell_ebusy)
          (t (setq *mm-used* (- *mm-used* (mem-size s)))
             (obj-delete s)
             cell_ok))))

(deflv2 334 "sys_mmapper_map_shared_memory" ((addr u32) (mem-id u32) (flags u64))
  (let ((a (mm-area-of addr)) (s (obj-find mem-id obj-mem)))
    (cond ((= a mm-area-max) cell_einval)
          ((= s obj-max) cell_esrch)
          ((< (mem-align s) (mm-area-page a)) cell_einval)
          ((/= (mod addr (mm-area-page a)) 0) cell_ealign)
          ((/= (mem-mapped s) 0)
           (lib:say 1 "mmapper: memory " (hex mem-id 8) " is mapped at " (hex (mem-mapped s) 8)
                    "; a second mapping at " (hex addr 8) " is refused (CELL_EBUSY): aliasing is not modelled")
           cell_ebusy)
          ((or (> (+ addr (mem-size s)) (+ (aref *mm-area-base* a) (aref *mm-area-size* a)))
               (not (mm-range-free-p addr (mem-size s))))
           cell_ebusy)
          (t (mm-place s addr) cell_ok))))

(deflv2 337 "sys_mmapper_search_and_map" ((start-addr u32) (mem-id u32) (flags u64) (alloc-addr u32))
  (let ((a (mm-area-of start-addr)) (s (obj-find mem-id obj-mem)))
    (cond ((or (= a mm-area-max) (/= (aref *mm-area-base* a) start-addr)) cell_einval)
          ((= s obj-max) cell_esrch)
          ((< (mem-align s) (mm-area-page a)) cell_ealign)
          ((/= (mem-mapped s) 0)
           (lib:say 1 "mmapper: memory " (hex mem-id 8) " is mapped at " (hex (mem-mapped s) 8)
                    "; a second mapping in the area at " (hex start-addr 8)
                    " is refused (CELL_EBUSY): aliasing is not modelled")
           cell_ebusy)
          ((= alloc-addr 0) cell_efault)
          (t
           (let ((p start-addr) (end (+ start-addr (aref *mm-area-size* a))) (size (mem-size s)))
             (declare (type (unsigned-byte 64) p end size))
             (loop while (<= (+ p size) end) do
               (when (mm-range-free-p p size)
                 (mm-place s p)
                 (mem-write 32 alloc-addr p)
                 (return-from hle cell_ok))
               (setq p (+ p (mem-align s))))
             cell_enomem)))))

(deflv2 335 "sys_mmapper_unmap_shared_memory" ((addr u32) (mem-id u32))
  (let ((found obj-max))
    (dotimes (i obj-max)
      (when (and (= found obj-max) (= (aref *obj-kind* i) obj-mem) (/= (mem-mapped i) 0)
                 (= (mem-mapped i) addr))
        (setq found i)))
    (cond ((or (= (mm-area-of addr) mm-area-max) (= found obj-max)) cell_einval)
          ((= mem-id 0) cell_efault)
          (t (setf (mem-mapped found) 0)
             (mem-write 32 mem-id (obj-id found))
             cell_ok))))

;;; ---- sysPrxForUser's wrappers ------------------------------------------------------

(defhle "sysPrxForUser" "sys_mmapper_allocate_memory" ((size u32) (flags u64) (mem-id u32))
  (call-lv2 "sys_mmapper_allocate_shared_memory" cpu sys_mmapper_no_shm_key size flags mem-id))

(defhle "sysPrxForUser" "sys_mmapper_free_memory" ((mem-id u32))
  (call-lv2 "sys_mmapper_free_shared_memory" cpu mem-id))

(defhle "sysPrxForUser" "sys_mmapper_map_memory" ((addr u32) (mem-id u32) (flags u64))
  (call-lv2 "sys_mmapper_map_shared_memory" cpu addr mem-id flags))

(defhle "sysPrxForUser" "sys_mmapper_unmap_memory" ((addr u32) (mem-id u32))
  (call-lv2 "sys_mmapper_unmap_shared_memory" cpu addr mem-id))
