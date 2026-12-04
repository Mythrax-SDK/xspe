;;;; iopk.lisp - the IOP's kernel as HLE: its libraries, and loadcore's module loader and linker.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Libraries. A library is a name of 8 bytes and a version (major in the
;;;; high byte). The kernel's own are HLE, numbered from 1 (+IOP-HLE-LIBS+):
;;;; an import of one is linked to the trap of its function (iopcpu.lisp).
;;;; A module's own is an export table it registers with loadcore's
;;;; RegisterLibraryEntries [PS2SDK] irx.h, loadcore.c:
;;;;
;;;;   export table: #x41C00000, next, version (16 bits), mode (16), name[8],
;;;;                 then the functions' addresses up to a 0
;;;;   import table: #x41E00000, next, version, mode, name[8], then a stub
;;;;                 per function, `jr ra` and `addiu zero, zero, number`,
;;;;                 up to two 0 words
;;;;
;;;; As loadcore.c does: an import links to the registered library of the same
;;;; name and major version (the minor is not compared); a stub's first word
;;;; becomes `j` to the function, and a number past the table's end leaves
;;;; the stub as it was (`jr ra`); with no such library the module does not
;;;; load (KE_LINKERR, -200, from modload). A registration of a name and major
;;;; already there whose minor is not newer is refused (KE_LIBRARY_FOUND,
;;;; -212); a newer one takes its place.
;;;;
;;;; Modules (IRX): ELF32 MIPS files of type #xFF80 [PS2SDK] (Play!'s
;;;; IopBios.cpp, LoadExecutable and RelocateElf): their one PT_LOAD program
;;;; is copied to memory the kernel gives (its bss, memsz past filesz,
;;;; zeroed), relocated by its SHT_REL sections against that base alone
;;;; (R_MIPS_32: the word + base; R_MIPS_26: the jump's target + base;
;;;; R_MIPS_HI16 with the R_MIPS_LO16 after it: the address they make + base,
;;;; the high half rounded for the low half's sign), its import tables, found
;;;; as loadcore finds them, by the magic word in the image, linked, and its
;;;; entry called with argc and argv (the path, then the arguments) and gp
;;;; from the .iopmod section (type #x70000080: module info, entry, gp, text,
;;;; data and bss sizes, version, name). The entry's result's low 2 bits:
;;;; 0 stays resident, 1 does not, 2 stays and can be removed.
;;;;
;;;; A module's entry runs as modload runs it [PS2SDK] modload.c: in a
;;;; thread of priority 8 with a stack of 4096 bytes, its arguments at the
;;;; stack's top; when it returns, its result is the module's, the thread
;;;; goes, and a module that does not stay (1) gives its memory back.
;;;;
;;;; Memory (sysmem): the 2 MiB in blocks of 256 bytes, allocated from the
;;;; bottom (mode 0), the top (1) or an address (2) as ps2sdk's sysmem.c
;;;; does; the kernel keeps #x0-#xFFFF (the traps at #x1000, the interrupt
;;;; stack under #xF000), modules and stacks have the rest.
;;;;
;;;; The kernel's libraries here, by number: 1 loadcore, 2 sysclib, 3 thbase,
;;;; 4 thsemap, 5 thevent (iopthr.lisp), 6 intrman, 7 sysmem, 8 stdio, 9 sifcmd,
;;;; 10 sifman (iopsif.lisp), 11 dmacman, 12 vblank, 13 thfpool, 14 modload,
;;;; 15 secrman, 16 timrman, 17 cdvdman, 18 ioman (iopk2.lisp), 19 thmsgbx
;;;; (iopthr.lisp). A function without HLE returns -1, counted and said.

(in-package :sys.ps2)

(defconstant +iop-libs+ 64)
(defconstant +iop-modules+ 64)
(defconstant +iop-mem-base+ #x10000)
(defconstant +iop-start-stack+ #xD000)
(defconstant +iop-argv+ #xD000)
(defconstant +ke-linkerr+ -200)
(defconstant +ke-illegal-object+ -201)
(defconstant +ke-library-found+ -212)
(defconstant +ke-library-notfound+ -213)
(defconstant +ke-illegal-library+ -214)
(defconstant +ke-no-memory+ -400)

;; the HLE libraries, by number: name (two words, little-endian) and version (ps2sdk's import tables')
(defconstant +lib-loadcore+ 1)
(defconstant +lib-sysclib+ 2)

(declaim (type (simple-array (unsigned-byte 32) (64)) *iop-lib-n0* *iop-lib-n1* *iop-lib-ver* *iop-lib-table*
               *iop-lib-count* *iop-lib-hle*)
         (type (unsigned-byte 32) *iop-libs-used*))
(defparameter *iop-lib-n0* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-lib-n1* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-lib-ver* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-lib-table* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; an export table (IOP)
(defparameter *iop-lib-count* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; its functions
(defparameter *iop-lib-hle* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))   ; the HLE number, or 0
(defparameter *iop-libs-used* 0)

(declaim (type (simple-array (unsigned-byte 32) (64)) *iop-mod-base* *iop-mod-size* *iop-mod-entry* *iop-mod-gp*
               *iop-mod-version* *iop-mod-start* *iop-mod-n0* *iop-mod-n1* *iop-mod-text* *iop-mod-data*
               *iop-mod-bss*)
         (type (unsigned-byte 32) *iop-mods* *iop-mem-next* *iop-mod-starting*))
(defparameter *iop-mod-base* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-size* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-entry* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-gp* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-version* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-start* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; the entry's result
(defparameter *iop-mod-n0* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; the name's first 8 bytes
(defparameter *iop-mod-n1* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-text* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; .iopmod's sizes
(defparameter *iop-mod-data* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mod-bss* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-mods* 0)               ; modules loaded; a module's id is its index + 1
(defparameter *iop-mem-next* +iop-mem-base+)   ; (unused since sysmem)
(defparameter *iop-mod-starting* 0)       ; the module whose entry runs (its id), 0: none

(defmacro iop-not-there (lib fn)
  `(progn (setq *iop-hle-missing* (+ *iop-hle-missing* 1))
          (say 0 "iop: " ,lib "'s function " (udec ,fn) " has no HLE: it returns -1")
          (iop-return #xFFFFFFFF)))

(declaim (type (unsigned-byte 32) *iop-hle-missing*))
(defparameter *iop-hle-missing* 0)        ; calls of kernel functions without HLE

(defmacro iop-mem32 (va) `(ram-read32 (iop-flat (logand ,va #x1FFFFFFF))))

(defun iop-mem-write32 (va v)
  (declare (type (unsigned-byte 32) va v))
  (ram-write32 (iop-flat (logand va #x1FFFFFFF)) v)
  nil)

(defun iop-lib-add (n0 n1 ver table count hle)
  "a library in the kernel's list -> its index, or -1 when the list is full"
  (declare (type (unsigned-byte 32) n0 n1 ver table count hle))
  (if (>= *iop-libs-used* +iop-libs+)
      -1
      (let ((i *iop-libs-used*))
        (setf (aref *iop-lib-n0* i) n0 (aref *iop-lib-n1* i) n1 (aref *iop-lib-ver* i) ver
              (aref *iop-lib-table* i) table (aref *iop-lib-count* i) count (aref *iop-lib-hle* i) hle)
        (setq *iop-libs-used* (+ i 1))
        i)))

(defun iop-lib-find (n0 n1 major)
  "the library of that name and major version -> its index, or -1"
  (declare (type (unsigned-byte 32) n0 n1 major))
  (dotimes (i *iop-libs-used* -1)
    (when (and (= (aref *iop-lib-n0* i) n0) (= (aref *iop-lib-n1* i) n1)
               (= (ash (aref *iop-lib-ver* i) -8) major))
      (return i))))

(defun iop-kernel-reset ()
  "the kernel with its own libraries and no module"
  (setq *iop-libs-used* 0 *iop-mods* 0 *iop-mem-next* +iop-mem-base+ *iop-mod-starting* 0)
  ;; the names as two little-endian words, the versions of ps2sdk's import tables
  (iop-lib-add #x64616F6C #x65726F63 #x0101 0 0 1)          ; loadcore
  (iop-lib-add #x63737973 #x0062696C #x0101 0 0 2)          ; sysclib
  (iop-lib-add #x61626874 #x00006573 #x0101 0 0 3)          ; thbase
  (iop-lib-add #x65736874 #x0070616D #x0102 0 0 4)          ; thsemap
  (iop-lib-add #x76656874 #x00746E65 #x0101 0 0 5)          ; thevent
  (iop-lib-add #x72746E69 #x006E616D #x0102 0 0 6)          ; intrman
  (iop-lib-add #x6D737973 #x00006D65 #x0101 0 0 7)          ; sysmem
  (iop-lib-add #x69647473 #x0000006F #x0102 0 0 8)          ; stdio
  (iop-lib-add #x63666973 #x0000646D #x0101 0 0 9)          ; sifcmd
  (iop-lib-add #x6D666973 #x00006E61 #x0101 0 0 10)         ; sifman
  (iop-lib-add #x63616D64 #x006E616D #x0101 0 0 11)         ; dmacman (iopk2.lisp)
  (iop-lib-add #x616C6276 #x00006B6E #x0101 0 0 12)         ; vblank
  (iop-lib-add #x70666874 #x006C6F6F #x0101 0 0 13)         ; thfpool
  (iop-lib-add #x6C646F6D #x0064616F #x0101 0 0 14)         ; modload
  (iop-lib-add #x72636573 #x006E616D #x0101 0 0 15)         ; secrman
  (iop-lib-add #x726D6974 #x006E616D #x0101 0 0 16)         ; timrman
  (iop-lib-add #x64766463 #x006E616D #x0101 0 0 17)         ; cdvdman
  (iop-lib-add #x616D6F69 #x0000006E #x0101 0 0 18)         ; ioman
  (iop-lib-add #x736D6874 #x00786267 #x0101 0 0 19)         ; thmsgbx (iopthr.lisp)
  (iop-timrman-reset)
  (dotimes (k 32) (setf (aref *fpl-used* k) 0))
  (setq *cd-callback* 0 *cd-cmdfunc* 0 *iodrvs* 0 *ioman-refused* 0)
  ;; cdvdman's handler holds the CDVD line, enabled
  (setf (aref *iop-intr-func* +iop-cdvd-line+) +iop-trap-cdvdman+ (aref *iop-intr-arg* +iop-cdvd-line+) 0)
  (setq *iop-imask* (logior *iop-imask* (ash 1 +iop-cdvd-line+)))
  ;; intrman's handler holds the DMA line; sifman's and sifcmd's hold SIF0's and SIF1's channels, enabled as their
  ;; starts enable them ([PS2SDK] sifman.c's sif_dma_init, sifcmd.c's _start)
  (setf (aref *iop-intr-func* 3) +iop-trap-intrman-dma+ (aref *iop-intr-arg* 3) 0
        (aref *iop-intr-func* #x2A) +iop-trap-sifman+ (aref *iop-intr-arg* #x2A) 0
        (aref *iop-intr-func* #x2B) +iop-trap-sifcmd+ (aref *iop-intr-arg* #x2B) 0)
  (iop-dma-intr-enable #x2A)
  (iop-dma-intr-enable #x22B)
  (iop-sif-reset)
  (iop-mem-reset)
  (iop-thr-reset)
  (setq *iop-ictrl* 1 *iop-tty-n* 0 *iop-strtok* 0)
  (iop-intc-update)
  nil)

;;; ---- sysmem: blocks of the 2 MiB --------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 32) (256)) *iop-blk-start* *iop-blk-size*)
         (type (unsigned-byte 32) *iop-blks*))
(defparameter *iop-blk-start* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-blk-size* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-blks* 0)               ; blocks in use, by address

(defun iop-mem-reset ()
  (setf (aref *iop-blk-start* 0) 0 (aref *iop-blk-size* 0) +iop-mem-base+)
  (setq *iop-blks* 1)
  nil)

(defun iop-gap-end (k)
  "the end of the gap after block K (the next block's start, or the memory's end)"
  (declare (type (unsigned-byte 32) k))
  (if (< (+ k 1) *iop-blks*) (aref *iop-blk-start* (+ k 1)) +iop-size+))

(defun iop-alloc (mode size addr)
  "AllocSysMemory(MODE, SIZE, ADDR): 0 the lowest room, 1 the highest, 2 at ADDR -> the block's address, or 0.
   SIZE is rounded up to 256 in 32 bits, as [PS2SDK] sysmem.c's allocSysMemory_internal does: 0, and a size the
   rounding wraps (a negative one), make no block"
  (declare (type (unsigned-byte 32) mode size addr))
  (let* ((blocks (ash (wrap 32 (+ size 255)) -8)) (n (* 256 blocks)) (at 0) (after 0) (found 0))
    (declare (type (unsigned-byte 32) blocks n at after found))
    (when (or (= blocks 0) (>= *iop-blks* 256)) (return-from iop-alloc 0))
    (dotimes (k *iop-blks*)
      (let ((gap (+ (aref *iop-blk-start* k) (aref *iop-blk-size* k))) (end (iop-gap-end k)))
        (declare (type (unsigned-byte 32) gap end))
        (case mode
          (0 (when (and (= found 0) (>= (- end gap) n)) (setq at gap after k found 1)))
          (1 (when (>= (- end gap) n) (setq at (- end n) after k found 1)))
          (t (when (and (>= addr gap) (<= (+ addr n) end)) (setq at addr after k found 1))))))
    (if (= found 0)
        0
        (progn
          (loop for j from *iop-blks* downto (+ after 2) do
            (setf (aref *iop-blk-start* j) (aref *iop-blk-start* (- j 1)) (aref *iop-blk-size* j) (aref *iop-blk-size* (- j 1))))
          (setf (aref *iop-blk-start* (+ after 1)) at (aref *iop-blk-size* (+ after 1)) n)
          (setq *iop-blks* (+ *iop-blks* 1))
          at))))

(defun iop-free (addr)
  "FreeSysMemory(ADDR) -> 0, or -1 when no block starts there"
  (declare (type (unsigned-byte 32) addr))
  (let ((k 0))
    (declare (type (unsigned-byte 32) k))
    (loop while (and (< k *iop-blks*) (/= (aref *iop-blk-start* k) addr)) do (setq k (+ k 1)))
    (if (or (= k 0) (>= k *iop-blks*))
        -1
        (progn
          (loop for j from k below (- *iop-blks* 1) do
            (setf (aref *iop-blk-start* j) (aref *iop-blk-start* (+ j 1)) (aref *iop-blk-size* j) (aref *iop-blk-size* (+ j 1))))
          (setq *iop-blks* (- *iop-blks* 1))
          0))))

(defun iop-free-sizes (largest)
  "the largest free room (LARGEST 1), or all of it added up"
  (declare (type (unsigned-byte 32) largest))
  (let ((r 0))
    (declare (type (unsigned-byte 32) r))
    (dotimes (k *iop-blks*)
      (let ((gap (- (iop-gap-end k) (+ (aref *iop-blk-start* k) (aref *iop-blk-size* k)))))
        (setq r (if (= largest 1) (max r gap) (+ r gap)))))
    r))

;;; ---- loading ---------------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 32) (8)) *iop-hi16-at*))
(defparameter *iop-hi16-at* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))

(defun iop-relocate (elf base size)
  "apply the SHT_REL sections of the ELF at flat ELF to the image at IOP address BASE (SIZE bytes) -> 0, or
   -201 for a relocation of a type the loader has not, out of the image, or a HI16 with no LO16 after it"
  (declare (type (unsigned-byte 32) elf base size))
  (let ((shoff (ram-read32 (+ elf 32))) (shnum (ram-read16 (+ elf 48))) (hi-n 0) (img (iop-flat base)))
    (declare (type (unsigned-byte 32) shoff shnum hi-n img))
    (dotimes (s shnum 0)
      (let ((sh (+ elf shoff (* 40 s))))
        (when (= (ram-read32 (+ sh 4)) 9)          ; SHT_REL
          (let ((rel (+ elf (ram-read32 (+ sh 16)))) (n (floor (ram-read32 (+ sh 20)) 8)))
            (dotimes (k n)
              (let* ((off (ram-read32 (+ rel (* 8 k)))) (type (logand (ram-read32 (+ rel (* 8 k) 4)) #xFF))
                     (a (+ img off)))
                (when (> (+ off 4) size)
                  (say 0 "iop: a relocation at " (hex off 8) " is past the module's " (udec size)
                       " bytes: the module does not load (-201)")
                  (return-from iop-relocate +ke-illegal-object+))
                (case type
                  (2 (ram-write32 a (wrap 32 (+ (ram-read32 a) base))))
                  (4 (let ((w (ram-read32 a)))
                       (ram-write32 a (logior (logand w #xFC000000)
                                              (logand (+ (logand w #x3FFFFFF) (ash base -2)) #x3FFFFFF)))))
                  ;; a HI16 waits for the LO16 after it (one or more HI16s may share it)
                  (5 (when (>= hi-n 8)
                       (say 0 "iop: more than 8 HI16 relocations before a LO16: the module does not load (-201)")
                       (return-from iop-relocate +ke-illegal-object+))
                     (setf (aref *iop-hi16-at* hi-n) off)
                     (setq hi-n (+ hi-n 1)))
                  (6 (let* ((w (ram-read32 a)) (lo (sext 16 (logand w #xFFFF))))
                       (ram-write32 a (logior (logand w #xFFFF0000) (logand (+ lo base) #xFFFF)))
                       (dotimes (j hi-n)
                         (let* ((h (+ img (aref *iop-hi16-at* j))) (hw (ram-read32 h))
                                (ahl (wrap 32 (+ (ash (logand hw #xFFFF) 16) lo base))))
                           (ram-write32 h (logior (logand hw #xFFFF0000) (logand (ash (+ ahl #x8000) -16) #xFFFF)))))
                       (setq hi-n 0)))
                  (t (say 0 "iop: a relocation of type " (udec type) " at " (hex off 8)
                          ": the IOP's loader has no such type: the module does not load (-201)")
                     (return-from iop-relocate +ke-illegal-object+)))))
            (unless (= hi-n 0)
              (say 0 "iop: a HI16 relocation with no LO16 after it: the module does not load (-201)")
              (return-from iop-relocate +ke-illegal-object+))))))))

(defun iop-link-imports (base size who)
  "link the import tables in the image at IOP address BASE (SIZE bytes) -> 0, or -200 when a library is not there
   (said, with WHO, the flat address of the module's name)"
  (declare (type (unsigned-byte 32) base size who))
  (let ((img (iop-flat base)))
    (declare (type (unsigned-byte 32) img))
    (do ((off 0 (+ off 4))) ((> (+ off 20) size) 0)
      (when (and (= (ram-read32 (+ img off)) #x41E00000) (= (logand (ram-read16 (+ img off 10)) 7) 0)
                 (iop-import-table-p (+ img off) (- size off)))
        (let* ((t0 (+ img off)) (n0 (ram-read32 (+ t0 12))) (n1 (ram-read32 (+ t0 16)))
               (ver (ram-read16 (+ t0 8))) (lib (iop-lib-find n0 n1 (ash ver -8))))
          (declare (type (signed-byte 32) lib))
          (if (< lib 0)
              (progn
                (say 0 "iop: " (text who (cstr-len who 64)) " imports " (text (+ t0 12) (cstr-len (+ t0 12) 8)) " "
                     (udec (ash ver -8)) "." (udec (logand ver #xFF))
                     ": no library of that name and major version: the module does not load (-200)")
                (return-from iop-link-imports +ke-linkerr+))
              (let ((s (+ t0 20)))
                (declare (type (unsigned-byte 32) s))
                (loop while (/= (ram-read32 s) 0) do
                  (let ((fn (logand (ram-read32 (+ s 4)) #xFFFF)) (target 0))
                    (declare (type (unsigned-byte 32) fn target))
                    (if (/= (aref *iop-lib-hle* lib) 0)
                        (if (< fn 128)
                            (setq target (+ +iop-trap-base+ (* 4 (+ +iop-trap-first-lib+ (* 128 (- (aref *iop-lib-hle* lib) 1)) fn))))
                            (say 0 "iop: an import of function " (udec fn) " of a kernel library: past its 128, left `jr ra`"))
                        (when (< fn (aref *iop-lib-count* lib))
                          (setq target (iop-mem32 (+ (aref *iop-lib-table* lib) 20 (* 4 fn))))))
                    (unless (= target 0)
                      (ram-write32 s (logior #x08000000 (logand (ash target -2) #x3FFFFFF)))))
                  (setq s (+ s 8)))
                ;; linked (mode bit 1), as loadcore's aLinkClient marks it
                (ram-write16 (+ t0 10) (logior (logand (ram-read16 (+ t0 10)) (lognot 6)) 2))))))))
  0)

(defun iop-import-table-p (a room)
  "is there an import table's stub list at flat A (ROOM bytes): stubs whose second word is an addiu, up to two
   0 words (loadcore's CheckCallerStub)"
  (declare (type (unsigned-byte 32) a room))
  (let ((s (+ a 20)) (end (+ a room)) (n 0))
    (declare (type (unsigned-byte 32) s end n))
    (loop while (and (<= (+ s 8) end) (/= (ram-read32 s) 0) (= (ash (ram-read32 (+ s 4)) -26) 9)
                     (or (= (ram-read32 s) #x03E00008) (= (ash (ram-read32 s) -26) 2))) do
      (setq s (+ s 8) n (+ n 1)))
    (and (> n 0) (<= (+ s 8) end) (= (ram-read32 s) 0) (= (ram-read32 (+ s 4)) 0))))

(defun iop-load-module (elf size)
  "load the IRX of SIZE bytes at flat ELF: copied, relocated, linked -> its id (1 on), or a kernel error (-201
   not an IRX, -400 no memory, -200 an import not there), said"
  (declare (type (unsigned-byte 32) elf size))
  (unless (and (>= size 52) (= (ram-read32 elf) #x464C457F) (= (logand (ram-read16 (+ elf 16)) #xFFFE) #xFF80)
               (= (ram-read16 (+ elf 18)) 8))
    (say 0 "iop: a module that is not an IRX (an ELF of type #xFF80 for MIPS): it does not load (-201)")
    (return-from iop-load-module +ke-illegal-object+))
  (when (>= *iop-mods* +iop-modules+)
    (say 0 "iop: more than " (udec +iop-modules+) " modules: it does not load (-400)")
    (return-from iop-load-module +ke-no-memory+))
  (let ((phoff (ram-read32 (+ elf 28))) (phnum (ram-read16 (+ elf 44))) (load 0) (iopmod 0))
    (declare (type (unsigned-byte 32) phoff phnum load iopmod))
    (when (> (+ phoff (* 32 phnum)) size)
      (say 0 "iop: an IRX whose program headers end past its " (udec size) " bytes: it does not load (-201)")
      (return-from iop-load-module +ke-illegal-object+))
    (dotimes (i phnum)
      (let ((ph (+ elf phoff (* 32 i))))
        (case (ram-read32 ph)
          (1 (setq load ph))
          (#x70000080 (setq iopmod (+ elf (ram-read32 (+ ph 4))))))))
    (when (or (= load 0) (= iopmod 0))
      (say 0 "iop: an IRX without its program or its .iopmod: it does not load (-201)")
      (return-from iop-load-module +ke-illegal-object+))
    (let* ((filesz (ram-read32 (+ load 16))) (memsz (ram-read32 (+ load 20)))
           (base (iop-alloc 0 memsz 0)) (id (+ *iop-mods* 1)))
      (declare (type (unsigned-byte 32) filesz memsz base id))
      (when (= base 0)
        (say 0 "iop: a module of " (udec memsz) " bytes: no room for it (" (udec (iop-free-sizes 1))
             " the largest): it does not load (-400)")
        (return-from iop-load-module +ke-no-memory+))
      (guest-move (iop-flat base) (+ elf (ram-read32 (+ load 4))) filesz)
      (guest-zero (+ (iop-flat base) filesz) (- memsz filesz))
      (let ((r (iop-relocate elf base filesz)))
        (unless (= r 0) (iop-free base) (return-from iop-load-module r)))
      (let ((r (iop-link-imports base filesz (+ iopmod 26))))
        (unless (= r 0) (iop-free base) (return-from iop-load-module r)))
      (let ((i *iop-mods*))
        ;; its name, for modload (iopk2.lisp's +IOP-MOD-NAMES+)
        (let ((n (min 63 (cstr-len (+ iopmod 26) 63))))
          (guest-zero (iop-flat (+ +iop-mod-names+ (* 64 i))) 64)
          (guest-move (iop-flat (+ +iop-mod-names+ (* 64 i))) (+ iopmod 26) n))
        (setf (aref *iop-mod-base* i) base (aref *iop-mod-size* i) memsz
              (aref *iop-mod-entry* i) (wrap 32 (+ base (ram-read32 (+ elf 24))))
              (aref *iop-mod-gp* i) (wrap 32 (+ base (ram-read32 (+ iopmod 8))))
              (aref *iop-mod-version* i) (ram-read16 (+ iopmod 24))
              (aref *iop-mod-start* i) #xFFFFFFFF
              (aref *iop-mod-n0* i) (iop-name-word (+ iopmod 26) 0)
              (aref *iop-mod-n1* i) (iop-name-word (+ iopmod 26) 4)
              (aref *iop-mod-text* i) (ram-read32 (+ iopmod 12)) (aref *iop-mod-data* i) (ram-read32 (+ iopmod 16))
              (aref *iop-mod-bss* i) (ram-read32 (+ iopmod 20))))
      (setq *iop-mods* id)
      (when (>= *kern-log* 1)
        (say 0 "iop: module " (udec id) " " (text (+ iopmod 26) (cstr-len (+ iopmod 26) 64)) " at " (hex base 8)
             ", " (udec memsz) " bytes"))
      id)))

(defun iop-name-word (a k)
  "the word of bytes K-K+3 of the NUL-ended name at flat A, its bytes after the NUL 0"
  (declare (type (unsigned-byte 32) a k))
  (let ((n (cstr-len a 8)) (w 0))
    (declare (type (unsigned-byte 32) n w))
    (dotimes (j 4)
      (when (< (+ k j) n) (setq w (logior w (ash (ram-read8 (+ a k j)) (* 8 j))))))
    w))

(defun iop-start-module (id path path-len args args-len)
  "start module ID's entry as modload does: a thread of priority 8 and 4096 bytes of stack runs it with argc and
   argv (the PATH-LEN bytes at flat PATH, then the ARGS-LEN bytes at flat ARGS, strings one after the other),
   gp its own -> 0, or -400 when there is no room for the thread"
  (declare (type (unsigned-byte 32) id path path-len args args-len))
  (let ((stack (iop-alloc 1 4096 0)) (th 0))
    (declare (type (unsigned-byte 32) stack th))
    (loop for k from 1 below +iop-thr-max+ do (when (= (aref *ithr-status* k) 0) (setq th k) (return)))
    (when (or (= stack 0) (= th 0))
      (say 0 "iop: no room for module " (udec id) "'s start thread: it does not start (-400)")
      (return-from iop-start-module +ke-no-memory+))
    ;; the arguments at the stack's top: the strings, then argv; sp under them
    (let* ((i (- id 1)) (top (+ stack 4096)) (argv (- top 512)) (p (+ argv 256)) (argc 1) (n0 (min path-len 200)))
      (declare (type (unsigned-byte 32) i top argv p argc n0))
      (guest-move (iop-flat p) path n0)
      (iop-bus-write 8 (+ p n0) 0)
      (iop-mem-write32 argv p)
      (setq p (+ p n0 1))
      (let ((k 0))
        (declare (type (unsigned-byte 32) k))
        (loop while (and (< k (min args-len 200)) (< argc 50) (< (+ p (- args-len k)) top)) do
          (let ((n (cstr-len (+ args k) (- args-len k))))
            (iop-mem-write32 (+ argv (* 4 argc)) p)
            (guest-move (iop-flat p) (+ args k) n)
            (iop-bus-write 8 (+ p n) 0)
            (setq p (+ p n 1) k (+ k n 1) argc (+ argc 1)))))
      (iop-mem-write32 (+ argv (* 4 argc)) 0)
      (setf (aref *ithr-status* th) +ths-dormant+ (aref *ithr-iprio* th) 8 (aref *ithr-attr* th) #x02000000
            (aref *ithr-option* th) 0 (aref *ithr-entry* th) (aref *iop-mod-entry* i) (aref *ithr-stack* th) stack
            (aref *ithr-ssize* th) 4096 (aref *ithr-gp* th) (aref *iop-mod-gp* i))
      (iop-start-thread th argc +iop-trap-start-return+)
      (setf (aref *iop-ctx* (+ (* th 40) 5)) argv (aref *iop-ctx* (+ (* th 40) 29)) (- argv 16)
            (aref *ithr-option* th) id)
      (when (/= *iop-cur* 0) (iop-preempt))))
  0)

(defun iop-module-started (v)
  "the entry run by the current thread (a module's start) returned V: the module's result; the thread goes with
   its stack, and a module that does not stay its memory"
  (declare (type (unsigned-byte 32) v))
  (let* ((c *iop-cur*) (id (if (= c 0) 0 (aref *ithr-option* c))))
    (declare (type (unsigned-byte 32) c id))
    (unless (or (= id 0) (> id *iop-mods*))
      (setf (aref *iop-mod-start* (- id 1)) v)
      (when (>= *kern-log* 1)
        (say 0 "iop: module " (udec id) "'s start returned " (hex v 8)))
      (when (= (logand v 3) 1) (iop-free (aref *iop-mod-base* (- id 1))))
      (iop-loadfile-done id v))
    (iop-thread-ended 1))
  nil)

;;; ---- the kernel's libraries ------------------------------------------------------------------

(defun iop-register-library (table)
  "loadcore's RegisterLibraryEntries(TABLE) -> 0, or -214 (not an export table), -212 (that name and major,
   not older, there already), -400 (the list is full)"
  (declare (type (unsigned-byte 32) table))
  (if (/= (iop-mem32 table) #x41C00000)
      +ke-illegal-library+
      (let* ((n0 (iop-mem32 (+ table 12))) (n1 (iop-mem32 (+ table 16)))
             (ver (logand (iop-mem32 (+ table 8)) #xFFFF)) (old (iop-lib-find n0 n1 (ash ver -8))) (count 0))
        (declare (type (signed-byte 32) old) (type (unsigned-byte 32) count))
        (loop while (and (< count 512) (/= (iop-mem32 (+ table 20 (* 4 count))) 0)) do (setq count (+ count 1)))
        (cond ((and (>= old 0) (<= (logand ver #xFF) (logand (aref *iop-lib-ver* old) #xFF))) +ke-library-found+)
              ((>= old 0)
               (setf (aref *iop-lib-ver* old) ver (aref *iop-lib-table* old) table (aref *iop-lib-count* old) count
                     (aref *iop-lib-hle* old) 0)
               0)
              ((< (iop-lib-add n0 n1 ver table count 0) 0) +ke-no-memory+)
              (t 0)))))

(defconstant +iop-sink-flat+ #x1C210000)  ; where a kernel function's bad pointer lands (64 KiB)

(defun iop-cstr (va)
  "the flat address of the IOP's memory at VA; a VA that is not memory is said, the IOP stops, and a sink stands
   for it"
  (declare (type (unsigned-byte 32) va))
  (let ((f (iop-flat (logand va #x1FFFFFFF))))
    (if (/= f 0)
        f
        (progn (say 0 "iop: a kernel function's pointer " (hex va 8) " is not memory: the IOP stops")
               (setq *iop-halt* 1)
               +iop-sink-flat+))))

(defun iop-loadcore (fn)
  (declare (type (unsigned-byte 16) fn))
  (case fn
    ((4 5) (iop-return 0))                                   ; FlushIcache, FlushDcache: nothing cached here
    (6 (iop-return (wrap 32 (iop-register-library (iop-gpr 4)))))
    (t (iop-not-there "loadcore" fn))))

(defun iop-sysclib (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)) (a2 (iop-gpr 6)))
    (declare (type (unsigned-byte 32) a0 a1 a2))
    (case fn
      (12 (guest-move (iop-cstr a0) (iop-cstr a1) a2) (iop-return a0))           ; memcpy
      (14 (dotimes (i a2) (iop-bus-write 8 (+ a0 i) (logand a1 #xFF))) (iop-return a0)) ; memset
      (22 (iop-return (wrap 32 (iop-strcmp a0 a1))))                             ; strcmp
      (23 (let ((n (cstr-len (iop-cstr a1) #x100000)))                           ; strcpy
            (guest-move (iop-cstr a0) (iop-cstr a1) (+ n 1)) (iop-return a0)))
      (27 (iop-return (cstr-len (iop-cstr a0) #x100000)))                        ; strlen
      (t (iop-sysclib-more fn a0 a1 a2)))))

(defun iop-strcmp (a b)
  (declare (type (unsigned-byte 32) a b))
  (let ((i 0))
    (declare (type (unsigned-byte 32) i))
    (loop
      (let ((x (iop-bus-read 8 (+ a i))) (y (iop-bus-read 8 (+ b i))))
        (when (or (/= x y) (= x 0)) (return (- x y)))
        (setq i (+ i 1))))))

(defun iop-dma-irq (ch)
  "DMA channel CH's interrupt code: #x20-#x26 for 0-6, #x28-#x2D for 7-12, #x27 being the bus error's ([PS2SDK]
   intrman.h)"
  (declare (type (unsigned-byte 32) ch))
  (if (< ch 7) (+ #x20 ch) (+ #x21 ch)))

(defun iop-dma-intr-enable (irq)
  "EnableIntr of a DMA channel's code (IRQ's low byte; bits 8 and 9 the options it writes to DICR's and DICR2's low
   bits): its enable in DICR or DICR2, DICR's master enable and the DMA line in I_MASK, as intrman.c's EnableIntr
   -> 0, or KE_ILLEGAL_INTRCODE (-101)"
  (declare (type (unsigned-byte 32) irq))
  (let ((i (logand irq #xFF)) (o (logand (ash irq -8) 3)) (r 0))
    (declare (type (unsigned-byte 32) i o) (type (signed-byte 32) r))
    (cond ((and (>= i #x20) (<= i #x26))
           (let ((c (- i #x20)))
             (iop-dma-write 29 (logior (logand (aref *iop-dma* 29) #xFFFFFF (lognot (ash 1 c)))
                                       (if (logbitp 0 o) (ash 1 c) 0) (ash 1 (+ 16 c)) #x800000))
             (iop-dma-write 61 (logior (logand (aref *iop-dma* 61) #xFFFFFF (lognot (ash 1 c)))
                                       (if (logbitp 1 o) (ash 1 c) 0)))))
          ((and (>= i #x28) (<= i #x2D))
           (let ((k (- i #x28)))
             (iop-dma-write 61 (logior (logand (aref *iop-dma* 61) #xFFFFFF (lognot (ash 1 (+ k 7))))
                                       (if (logbitp 1 o) (ash 1 (+ k 7)) 0) (ash 1 (+ 16 k))))
             (iop-dma-write 29 (logior (logand (aref *iop-dma* 29) #x7FFFFF) #x800000))))
          (t (setq r -101)))
    (when (= r 0)
      (setq *iop-imask* (logior *iop-imask* 8))
      (iop-intc-update))
    r))

(defun iop-dma-intr-disable (i res)
  "DisableIntr of DMA channel code I, its old state (the code and its options, or KE_INTRDISABLE) at RES (0: none):
   the channel's enable cleared, as intrman.c's DisableIntr; the caller set to return 0, KE_INTRDISABLE (-103) or
   KE_ILLEGAL_INTRCODE (-101)"
  (declare (type (unsigned-byte 32) i res))
  (let ((r 0) (old #xFFFFFF99))
    (declare (type (signed-byte 32) r) (type (unsigned-byte 32) old))
    (cond ((and (>= i #x20) (<= i #x26))
           (let ((c (- i #x20)) (d (logand (aref *iop-dma* 29) #xFFFFFF)))
             (if (logbitp (+ 16 c) d)
                 (progn (setq old (logior i (if (logbitp c d) #x100 0) (if (logbitp c (aref *iop-dma* 61)) #x200 0)))
                        (iop-dma-write 29 (logand d (lognot (ash 1 (+ 16 c))))))
                 (setq r -103))))
          ((and (>= i #x28) (<= i #x2D))
           (let ((k (- i #x28)) (d (logand (aref *iop-dma* 61) #xFFFFFF)))
             (if (logbitp (+ 16 k) d)
                 (progn (setq old (logior i (if (logbitp (+ k 7) d) #x200 0)))
                        (iop-dma-write 61 (logand d (lognot (ash 1 (+ 16 k))))))
                 (setq r -103))))
          (t (setq r -101)))
    (unless (= res 0) (iop-mem-write32 res old))
    (iop-return (wrap 32 r)))
  nil)

(declaim (type (unsigned-byte 32) *iop-dma-calling*))
(defparameter *iop-dma-calling* 0)        ; the channel whose handler intrman's DMA handler called

(defun iop-dma-flagged ()
  "the first channel whose flag is up, DICR's 0-6 then DICR2's 7-12 -> it, or 13 with none"
  (let ((r 13))
    (declare (type (unsigned-byte 32) r))
    (dotimes (c 7) (when (and (= r 13) (logbitp (+ 24 c) (aref *iop-dma* 29))) (setq r c)))
    (dotimes (k 6) (when (and (= r 13) (logbitp (+ 24 k) (aref *iop-dma* 61))) (setq r (+ k 7))))
    r))

(defun iop-dma-intr-off (ch)
  "channel CH's interrupt turned off in DICR or DICR2"
  (declare (type (unsigned-byte 32) ch))
  (if (< ch 7)
      (iop-dma-write 29 (logand (aref *iop-dma* 29) #xFFFFFF (lognot (ash 1 (+ 16 ch)))))
      (iop-dma-write 61 (logand (aref *iop-dma* 61) #xFFFFFF (lognot (ash 1 (+ 9 ch))))))
  nil)

(defun iop-intrman-dma ()
  "intrman's handler of the DMA line (3), at its trap ([PS2SDK] intrman.c's dma_interrupt_handler): each channel
   whose flag is up, DICR's then DICR2's, its flag cleared and the handler of its code called; a channel with no
   handler, or whose handler returns 0, has its interrupt turned off. With no flag left it returns 1"
  (loop
    (let ((ch (iop-dma-flagged)))
      (declare (type (unsigned-byte 32) ch))
      (when (= ch 13)
        (iop-set-gpr 2 1)
        (mips-reset *iop* +iop-trap-return+)
        (return))
      (if (< ch 7)
          (iop-dma-write 29 (logior (logand (aref *iop-dma* 29) #xFFFFFF) (ash 1 (+ 24 ch))))
          (iop-dma-write 61 (logior (logand (aref *iop-dma* 61) #xFFFFFF) (ash 1 (+ 17 ch)))))
      (let ((irq (iop-dma-irq ch)))
        (if (= (aref *iop-intr-func* irq) 0)
            (iop-dma-intr-off ch)
            (progn (setq *iop-dma-calling* ch)
                   (iop-call-guest (aref *iop-intr-func* irq) (aref *iop-intr-arg* irq) 0 0 +iop-cont-dmach+)
                   (return))))))
  nil)

(defun iop-dma-handler-returned (v)
  "the handler of channel *IOP-DMA-CALLING* returned V: 0 turns its interrupt off; intrman's handler goes on"
  (declare (type (unsigned-byte 32) v))
  (when (= v 0) (iop-dma-intr-off *iop-dma-calling*))
  (iop-intrman-dma)
  nil)

(defun iop-intrman (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)) (a2 (iop-gpr 6)) (a3 (iop-gpr 7)))
    (declare (type (unsigned-byte 32) a0 a1 a2 a3))
    (case fn
      (4 (cond ((= *iop-in-intr* 1) (iop-return (wrap 32 +ke-illegal-context+)))  ; RegisterIntrHandler(irq, mode,
               ((> a0 #x2D) (iop-return (wrap 32 -101)))                         ; handler, arg): a line or a DMA
               ((or (= a0 +iop-kernel-timer-line+) (= a0 0) (= a0 11) (/= (aref *iop-intr-func* a0) 0))   ; channel
                (iop-return (wrap 32 -104)))
               (t (setf (aref *iop-intr-func* a0) a2 (aref *iop-intr-arg* a0) a3) (iop-return 0))))
      (5 (cond ((> a0 #x2D) (iop-return (wrap 32 -101)))                         ; ReleaseIntrHandler
               ((= (aref *iop-intr-func* a0) 0) (iop-return (wrap 32 -105)))
               (t (setf (aref *iop-intr-func* a0) 0) (iop-return 0))))
      (6 (if (> (logand a0 #xFF) 31)                                             ; EnableIntr
             (iop-return (wrap 32 (iop-dma-intr-enable a0)))
             (progn (setq *iop-imask* (logior *iop-imask* (ash 1 (logand a0 #xFF)))) (iop-intc-update) (iop-return 0))))
      (7 (let ((line (logand a0 #xFF)))                                         ; DisableIntr(irq, res)
           (if (> line 31)
               (iop-dma-intr-disable line a1)
               (let ((was (logbitp line *iop-imask*)))
                 (setq *iop-imask* (logand *iop-imask* (lognot (ash 1 line))))
                 (iop-intc-update)
                 (unless (= a1 0) (iop-mem-write32 a1 (if was line (wrap 32 -103))))
                 (iop-return (if was 0 (wrap 32 -103)))))))
      ((8 17) (let ((old *iop-ictrl*))                                          ; CpuDisableIntr, CpuSuspendIntr(state)
                (setq *iop-ictrl* 0)
                (iop-intc-update)
                (when (and (= fn 17) (/= a0 0)) (iop-mem-write32 a0 old))
                (iop-return (if (= old 0) (wrap 32 +ke-cpudi+) 0))))
      (9 (setq *iop-ictrl* 1) (iop-intc-update) (iop-return 0))               ; CpuEnableIntr
      (18 (setq *iop-ictrl* (logand a0 1)) (iop-intc-update) (iop-return 0))  ; CpuResumeIntr(state)
      (23 (iop-return *iop-in-intr*))                                         ; QueryIntrContext
      (t (iop-not-there "intrman" fn))))
  nil)

(defun iop-sysmem (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)) (a2 (iop-gpr 6)))
    (declare (type (unsigned-byte 32) a0 a1 a2))
    (case fn
      (4 (iop-return (iop-alloc a0 a1 (logand a2 #x1FFFFF))))                 ; AllocSysMemory(mode, size, addr)
      (5 (iop-return (wrap 32 (iop-free (logand a0 #x1FFFFF)))))              ; FreeSysMemory
      (6 (iop-return +iop-size+))                                             ; QueryMemSize
      (7 (iop-return (iop-free-sizes 1)))                                     ; QueryMaxFreeMemSize
      (8 (iop-return (iop-free-sizes 0)))                                     ; QueryTotalFreeMemSize
      (14 (iop-printf 0 1) (iop-return 0))                                    ; Kprintf
      (t (iop-not-there "sysmem" fn))))
  nil)

(defun iop-stdio (fn)
  (declare (type (unsigned-byte 16) fn))
  (case fn
    (4 (iop-return (iop-printf 0 1)))                                         ; printf
    (6 (iop-tty-byte (logand (iop-gpr 4) #xFF)) (iop-return (logand (iop-gpr 4) #xFF)))   ; putchar
    (7 (let ((a (iop-gpr 4)))                                                 ; puts
         (dotimes (k (cstr-len (iop-cstr a) 4096)) (iop-tty-byte (iop-bus-read 8 (+ a k))))
         (iop-tty-byte 10)
         (iop-return 0)))
    (t (iop-not-there "stdio" fn)))
  nil)

;;; ---- printf: the format and its output --------------------------------------------------------

;; the IOP's console: a line kept (flat, +IOP-TTY-FLAT+) until its newline, then said (--log 1) as "iop tty:"
(defconstant +iop-tty-flat+ #x1C220000)
(declaim (type (unsigned-byte 32) *iop-tty-n* *iop-out* *iop-out-n* *iop-fmt-slot* *iop-fmt-va*)
         (type (unsigned-byte 8) *iop-out-mode*))
(defparameter *iop-tty-n* 0)
(defparameter *iop-out-mode* 0)           ; 0 the console, 1 memory at *IOP-OUT*
(defparameter *iop-out* 0)
(defparameter *iop-out-n* 0)              ; bytes put out by this format
(defparameter *iop-fmt-slot* 0)           ; the next argument: its o32 slot (registers a0-a3, then the stack)
(defparameter *iop-fmt-va* 0)             ; or, when not 0, its address in a va_list

(defun iop-tty-byte (b)
  (declare (type (unsigned-byte 8) b))
  (cond ((= b 10)
         (say 1 "iop tty: " (text +iop-tty-flat+ *iop-tty-n*))
         (setq *iop-tty-n* 0))
        ((= b 13))
        ((< *iop-tty-n* 255) (mem-write 8 (+ +iop-tty-flat+ *iop-tty-n*) b) (setq *iop-tty-n* (+ *iop-tty-n* 1))))
  nil)

(defun iop-out-byte (b)
  (declare (type (unsigned-byte 8) b))
  (if (= *iop-out-mode* 0)
      (iop-tty-byte b)
      (iop-bus-write 8 (+ *iop-out* *iop-out-n*) b))
  (setq *iop-out-n* (+ *iop-out-n* 1))
  nil)

(defun iop-next-arg ()
  "the format's next argument"
  (if (/= *iop-fmt-va* 0)
      (let ((v (iop-mem32 *iop-fmt-va*))) (setq *iop-fmt-va* (+ *iop-fmt-va* 4)) v)
      (let ((k *iop-fmt-slot*))
        (setq *iop-fmt-slot* (+ k 1))
        (if (< k 4) (iop-gpr (+ 4 k)) (iop-mem32 (+ (iop-gpr 29) (* 4 k)))))))

(declaim (type (simple-array (unsigned-byte 8) (16)) *iop-digits*))
(defparameter *iop-digits* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))

(defun iop-out-number (v base upper neg width zero left)
  "V in BASE (a minus first when NEG), padded to WIDTH with zeros or spaces, on the left or the right"
  (declare (type (unsigned-byte 32) v base upper neg width zero left))
  (let ((n 0) (x v))
    (declare (type (unsigned-byte 32) n x))
    (loop (let ((d (mod x base)))
            (setf (aref *iop-digits* n) (if (< d 10) (+ 48 d) (+ (if (= upper 1) 55 87) d)))
            (setq n (+ n 1) x (floor x base))
            (when (= x 0) (return))))
    (let ((len (+ n neg)))
      (declare (type (unsigned-byte 32) len))
      (when (and (= left 0) (= zero 0)) (loop while (< len width) do (iop-out-byte 32) (setq len (+ len 1))))
      (when (= neg 1) (iop-out-byte 45))
      (when (and (= left 0) (= zero 1)) (loop while (< len width) do (iop-out-byte 48) (setq len (+ len 1))))
      (loop while (> n 0) do (setq n (- n 1)) (iop-out-byte (aref *iop-digits* n)))
      (when (= left 1) (loop while (< len width) do (iop-out-byte 32) (setq len (+ len 1))))))
  nil)

(defun iop-format (fmt)
  "the printf format at the IOP's FMT with its arguments (IOP-NEXT-ARG) put out (IOP-OUT-BYTE): %d %i %u %x %X
   %o %c %s %p %%, flags - and 0, a width, a precision for %s; l and h taken as 32 bits"
  (declare (type (unsigned-byte 32) fmt))
  (let ((p fmt))
    (declare (type (unsigned-byte 32) p))
    (loop
      (let ((c (iop-bus-read 8 p)))
        (setq p (+ p 1))
        (cond ((= c 0) (return))
              ((/= c 37) (iop-out-byte c))
              (t (let ((left 0) (zero 0) (width 0) (prec #xFFFFFFFF) (f 0))
                   (declare (type (unsigned-byte 32) left zero width prec f))
                   (loop (let ((x (iop-bus-read 8 p)))
                           (cond ((= x 45) (setq left 1)) ((= x 48) (setq zero 1)) ((or (= x 32) (= x 43) (= x 35)))
                                 (t (return))))
                         (setq p (+ p 1)))
                   (if (= (iop-bus-read 8 p) 42)
                       (setq width (iop-next-arg) p (+ p 1))
                       (loop while (and (>= (iop-bus-read 8 p) 48) (<= (iop-bus-read 8 p) 57)) do
                         (setq width (+ (* width 10) (- (iop-bus-read 8 p) 48)) p (+ p 1))))
                   (when (= (iop-bus-read 8 p) 46)
                     (setq p (+ p 1) prec 0)
                     (loop while (and (>= (iop-bus-read 8 p) 48) (<= (iop-bus-read 8 p) 57)) do
                       (setq prec (+ (* prec 10) (- (iop-bus-read 8 p) 48)) p (+ p 1))))
                   (loop while (or (= (iop-bus-read 8 p) 108) (= (iop-bus-read 8 p) 104)) do (setq p (+ p 1)))
                   (setq f (iop-bus-read 8 p) p (+ p 1))
                   (case f
                     ((100 105) (let ((v (iop-next-arg)))
                                  (if (logbitp 31 v)
                                      (iop-out-number (wrap 32 (- 0 (sext 32 v))) 10 0 1 width zero left)
                                      (iop-out-number v 10 0 0 width zero left))))
                     (117 (iop-out-number (iop-next-arg) 10 0 0 width zero left))
                     (120 (iop-out-number (iop-next-arg) 16 0 0 width zero left))
                     (88 (iop-out-number (iop-next-arg) 16 1 0 width zero left))
                     (111 (iop-out-number (iop-next-arg) 8 0 0 width zero left))
                     (112 (iop-out-number (iop-next-arg) 16 0 0 8 1 0))
                     (99 (iop-out-byte (logand (iop-next-arg) #xFF)))
                     (115 (let* ((a (iop-next-arg)) (n (min prec (if (= a 0) 6 (cstr-len (iop-cstr a) 65536)))))
                            (declare (type (unsigned-byte 32) a n))
                            (when (= left 0) (loop for k from n below width do (iop-out-byte 32)))
                            (if (= a 0)
                                (progn (iop-out-byte 40) (iop-out-byte 110) (iop-out-byte 117) (iop-out-byte 108)
                                       (iop-out-byte 108) (iop-out-byte 41))
                                (dotimes (k n) (iop-out-byte (iop-bus-read 8 (+ a k)))))
                            (when (= left 1) (loop for k from n below width do (iop-out-byte 32)))))
                     (37 (iop-out-byte 37))
                     (t (iop-out-byte 37) (iop-out-byte f)))))))))
  nil)

(defun iop-printf (mode first-slot)
  "printf to the console (MODE 0) or sprintf to memory at a0 (MODE 1): the format in the slot before FIRST-SLOT
   -> the bytes put out"
  (declare (type (unsigned-byte 8) mode) (type (unsigned-byte 32) first-slot))
  (setq *iop-out-mode* mode *iop-out-n* 0 *iop-fmt-va* 0 *iop-fmt-slot* first-slot *iop-out* (iop-gpr 4))
  (iop-format (iop-gpr (+ 4 (- first-slot 1))))
  (when (= mode 1) (iop-bus-write 8 (+ *iop-out* *iop-out-n*) 0))
  *iop-out-n*)

(defun iop-ctype (c)
  "sysclib's look_ctype_table: the class bits of character C ([PS2SDK] sysclib's ctype.c): #x20 control,
   #x08 space, #x10 punctuation, #x04 digit, #x01 upper, #x02 lower, #x40 hex letter; past its 128 characters, 0"
  (declare (type (unsigned-byte 32) c))
  (cond ((or (< c 9) (and (>= c 14) (< c 32)) (= c 127)) #x20)
        ((< c 14) #x08)
        ((= c 32) #x18)
        ((and (>= c 48) (<= c 57)) #x04)
        ((and (>= c 65) (<= c 70)) #x41)
        ((and (>= c 71) (<= c 90)) #x01)
        ((and (>= c 97) (<= c 102)) #x42)
        ((and (>= c 103) (<= c 122)) #x02)
        ((< c 127) #x10)
        (t 0)))

(defun iop-strtol (s endp base)
  "sysclib's strtol as the module does it ([PS2SDK] sysclib's strtol.c): spaces skipped, each '-' turns the sign, a
   base outside 2-36 taken as 10; then, whatever the base, 0x gives 16, 0b gives 2, a leading o gives 8; digits
   while below the base, no overflow kept; *ENDP the first character not taken"
  (declare (type (unsigned-byte 32) s endp base))
  (if (= s 0)
      0
      (let ((p s) (neg 0) (b (if (or (< base 2) (> base 36)) 10 base)) (v 0))
        (declare (type (unsigned-byte 32) p neg b v))
        (loop while (= (logand (iop-ctype (iop-bus-read 8 p)) #x08) #x08) do (setq p (+ p 1)))
        (loop while (= (iop-bus-read 8 p) 45) do (setq p (+ p 1) neg (logxor neg 1)))
        (let ((c (iop-bus-read 8 p)))
          (if (= c 48)
              (let ((d (iop-bus-read 8 (+ p 1))))
                (setq p (+ p 1))
                (cond ((or (= d 88) (= d 120)) (setq p (+ p 1) b 16))
                      ((or (= d 66) (= d 98)) (setq p (+ p 1) b 2))))
              (when (or (= c 79) (= c 111)) (setq p (+ p 1) b 8))))
        (loop
          (let* ((c (iop-bus-read 8 p))
                 (d (cond ((and (>= c 48) (<= c 57)) (- c 48))
                          ((and (>= c 65) (<= c 90)) (- c 55))
                          ((and (>= c 97) (<= c 122)) (- c 87))
                          (t 9999999))))
            (when (>= d b) (return))
            (setq v (wrap 32 (+ (* v b) d)) p (+ p 1))))
        (unless (= endp 0) (iop-bus-write 32 endp p))
        (if (= neg 1) (wrap 32 (- 0 v)) v))))

(declaim (type (unsigned-byte 32) *iop-strtok*))
(defparameter *iop-strtok* 0)             ; where strtok's last token ended (the next call's string), 0 none

(defun iop-in-set (c set)
  "is byte C one of the string at SET's (SET 0: a string of none)"
  (declare (type (unsigned-byte 32) c set))
  (let ((k 0) (r nil))
    (declare (type (unsigned-byte 32) k))
    (unless (= set 0)
      (loop (let ((d (iop-bus-read 8 (+ set k))))
              (when (= d 0) (return))
              (when (= d c) (setq r t) (return))
              (setq k (+ k 1)))))
    r))

(defun iop-strtok (s delim)
  "strtok(s, delim): the next token of S, or with S 0 of the string the last call left (its end written 0, the
   rest kept for the next call) -> its address, or 0 when none is left. A DELIM of 0 holds no delimiter, as a
   console's strtok takes it ([PS2AUTOTESTS] kernel/iop/libc/strtok)"
  (declare (type (unsigned-byte 32) s delim))
  (let ((p (if (= s 0) *iop-strtok* s)) (tok 0))
    (declare (type (unsigned-byte 32) p tok))
    (unless (= p 0)
      (loop while (and (/= (iop-bus-read 8 p) 0) (iop-in-set (iop-bus-read 8 p) delim)) do (setq p (+ p 1)))
      (if (= (iop-bus-read 8 p) 0)
          (setq *iop-strtok* 0)
          (progn
            (setq tok p)
            (loop while (and (/= (iop-bus-read 8 p) 0) (not (iop-in-set (iop-bus-read 8 p) delim))) do
              (setq p (+ p 1)))
            (if (= (iop-bus-read 8 p) 0)
                (setq *iop-strtok* 0)
                (progn (iop-bus-write 8 p 0) (setq *iop-strtok* (+ p 1)))))))
    tok))

(defun iop-sysclib-more (fn a0 a1 a2)
  "sysclib's functions past the first few"
  (declare (type (unsigned-byte 16) fn) (type (unsigned-byte 32) a0 a1 a2))
  (case fn
    (6 (iop-return (if (and (>= (logand a0 #xFF) 97) (<= (logand a0 #xFF) 122)) (- (logand a0 #xFF) 32) (logand a0 #xFF))))
    (7 (iop-return (if (and (>= (logand a0 #xFF) 65) (<= (logand a0 #xFF) 90)) (+ (logand a0 #xFF) 32) (logand a0 #xFF))))
    (8 (iop-return (iop-ctype (logand a0 #xFF))))                             ; look_ctype_table
    (35 (iop-return (iop-strtok a0 a1)))                                      ; strtok(s, delim)
    (36 (iop-return (iop-strtol a0 a1 a2)))                                   ; strtol(s, endptr, base)
    (10 (let ((r 0))                                                          ; memchr
          (declare (type (unsigned-byte 32) r))
          (dotimes (k a2) (when (and (= r 0) (= (iop-bus-read 8 (+ a0 k)) (logand a1 #xFF))) (setq r (+ a0 k))))
          (iop-return r)))
    ((11 15) (let ((r 0))                                                     ; memcmp, bcmp
               (declare (type (signed-byte 32) r))
               (dotimes (k a2) (when (= r 0) (setq r (- (iop-bus-read 8 (+ a0 k)) (iop-bus-read 8 (+ a1 k))))))
               (iop-return (wrap 32 r))))
    (13 (let ((tmp +iop-sink-flat+))                                          ; memmove, through a copy
          (guest-move tmp (iop-cstr a1) (min a2 #x10000))
          (guest-move (iop-cstr a0) tmp (min a2 #x10000))
          (iop-return a0)))
    (16 (guest-move (iop-cstr a1) (iop-cstr a0) a2) (iop-return 0))          ; bcopy(src, dst, n)
    (17 (dotimes (k a1) (iop-bus-write 8 (+ a0 k) 0)) (iop-return 0))        ; bzero
    (19 (iop-return (iop-printf 1 2)))                                        ; sprintf(buf, fmt, ...)
    (20 (let ((n (cstr-len (iop-cstr a0) #x100000)) (m (cstr-len (iop-cstr a1) #x100000)))   ; strcat
          (guest-move (+ (iop-cstr a0) n) (iop-cstr a1) (+ m 1)) (iop-return a0)))
    ((21 25) (let ((r 0) (k 0))                                               ; strchr, index
               (declare (type (unsigned-byte 32) r k))
               (loop (let ((c (iop-bus-read 8 (+ a0 k))))
                       (when (= c (logand a1 #xFF)) (setq r (+ a0 k)) (return))
                       (when (= c 0) (return))
                       (setq k (+ k 1))))
               (iop-return r)))
    ((26 32) (let ((r 0) (k 0))                                               ; rindex, strrchr
               (declare (type (unsigned-byte 32) r k))
               (loop (let ((c (iop-bus-read 8 (+ a0 k))))
                       (when (= c (logand a1 #xFF)) (setq r (+ a0 k)))
                       (when (= c 0) (return))
                       (setq k (+ k 1))))
               (iop-return r)))
    (29 (let ((r 0) (k 0))                                                    ; strncmp
          (declare (type (signed-byte 32) r) (type (unsigned-byte 32) k))
          (loop while (< k a2) do
            (let ((x (iop-bus-read 8 (+ a0 k))) (y (iop-bus-read 8 (+ a1 k))))
              (when (/= x y) (setq r (- x y)) (return))
              (when (= x 0) (return))
              (setq k (+ k 1))))
          (iop-return (wrap 32 r))))
    (30 (let ((n (cstr-len (iop-cstr a1) a2)))                                ; strncpy: the rest 0s
          (guest-move (iop-cstr a0) (iop-cstr a1) n)
          (loop for k from n below a2 do (iop-bus-write 8 (+ a0 k) 0))
          (iop-return a0)))
    (42 (setq *iop-out-mode* 1 *iop-out-n* 0 *iop-out* a0 *iop-fmt-va* a2)    ; vsprintf(buf, fmt, ap)
        (iop-format a1)
        (iop-bus-write 8 (+ a0 *iop-out-n*) 0)
        (iop-return *iop-out-n*))
    (t (iop-not-there "sysclib" fn)))
  nil)

(defun iop-library-call (lib fn)
  "the kernel's function FN of HLE library LIB, called from its trap"
  (declare (type (unsigned-byte 16) lib fn))
  (when (and (/= *iop-cur* 0) (= *iop-in-intr* 0)) (setf (aref *ithr-lastcall* *iop-cur*) (logior (ash lib 8) fn)))
  (case lib
    (1 (iop-loadcore fn))
    (2 (iop-sysclib fn))
    (3 (iop-thbase fn))
    (4 (iop-thsemap fn))
    (5 (iop-thevent fn))
    (6 (iop-intrman fn))
    (7 (iop-sysmem fn))
    (8 (iop-stdio fn))
    (9 (iop-sifcmd fn))
    (10 (iop-sifman fn))
    (11 (iop-dmacman fn))
    (12 (iop-vblank fn))
    (13 (iop-thfpool fn))
    (14 (iop-modload fn))
    (15 (iop-secrman fn))
    (16 (iop-timrman fn))
    (17 (iop-cdvdman fn))
    (18 (iop-ioman fn))
    (19 (iop-thmsgbx fn))
    (t (say 0 "iop: a trap of library " (udec lib) ", which the kernel has not: it returns -1")
       (iop-return #xFFFFFFFF)))
  nil)
