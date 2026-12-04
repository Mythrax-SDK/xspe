;;;; ioplf.lisp - tests of LOADFILE's loads on the IOP: a module of the disc loaded, started, and the call answered then.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A disc made here (irx.lisp) holds three IRX files in IOP: GOOD.IRX, whose
;;;; start keeps argc, argv[1] and argv[0] and returns 2 (it stays, removable);
;;;; BAD.IRX, which imports a library no one has; MCMAN.IRX, named "mcman"
;;;; and importing that library too. The EE's calls of LOADFILE's load (function 0)
;;;; go through iop.lisp's SIF-CALL-HLE, the IOP running beside the EE's
;;;; clock (IOP-CATCH-UP):
;;;;  - GOOD.IRX: no answer while its start has not returned; then the answer
;;;;    (its id and 2) in the EE's receive buffer and an RPC_END; modules now
;;;;    run on the IOP;
;;;;  - BAD.IRX: answered at once, -200;
;;;;  - MCMAN.IRX: loaded as any module, so its missing import answers -200
;;;;    (a disc's card modules run on the IOP, over the SIO2's cards);
;;;;  - a path the disc has not, and one of a device that is not here:
;;;;    KE_NOFILE (-203) at once;
;;;;  - GOOD.IRX's bytes in a block of the IOP heap (sysmem's), loaded from
;;;;    there (function 6, SifExecModuleBuffer's) with "a", "bc", "def":
;;;;    answered when its start returns, argv[0] "LBbyEE"; a buffer of 64
;;;;    'x': KE_ILLEGAL_OBJECT (-201) at once; the heap block freed;
;;;;  - TRUNC.IRX, GOOD.IRX's ELF header alone: KE_ILLEGAL_OBJECT, its
;;;;    program headers past its end.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun irx-bytes (items name)
  (multiple-value-bind (words relocs) (irx-assemble items)
    (make-irx words #() (* 4 (length words)) relocs name #x0101)))

(defparameter *good*
  '(start (:store 4 argc) (lw 8 4 5) (sll 0 0 0) (:store 8 argv1) (lw 8 0 5) (sll 0 0 0) (:store 8 argv0)
    (jr 31) (addiu 2 0 2)
    argc 0 argv1 0 argv0 0))

(defparameter *bad*
  '(start (jr 31) (addiu 2 0 0)
    (:import "nolib" #x0101 (4 nothing))))

(defun rpc-call (sid fn tag)
  "the EE's call of server SID's function FN, its data at flat #x50000, its answer to flat #x160000"
  (setq *sif-data* #x50000 *sif-data-size* 512)
  (dotimes (i 16) (ram-write32 (+ #x40000 (* 4 i)) 0))
  (ram-write32 #x160000 #xEEEEEEEE) (ram-write32 #x160004 #xEEEEEEEE)
  (loop for w in (list 56 0 #x8000000A 0 tag #x40000 #x42 #x43 fn 512 #x160000 8 0 (logxor sid #xACACACAC))
        for i from 0 do (ram-write32 (+ #x40000 (* 4 i)) w))
  (sif-command #x40000))

(defun lf-call (path tag)
  "the EE's call of LOADFILE's function 0 for PATH, its arguments \"x\", its answer to flat #x160000"
  (dotimes (i 128) (ram-write32 (+ #x50000 (* 4 i)) 0))
  (ram-write32 #x50000 2)                                   ; the arguments' size
  (dotimes (i (length path)) (ram-write8 (+ #x50008 i) (char-code (char path i))))
  (ram-write8 (+ #x50000 260) 120)
  (rpc-call #x80000006 0 tag))

(defun lf-buffer-call (at args tag)
  "the EE's call of LOADFILE's function 6 for the module at IOP address AT, with ARGS (bytes)"
  (dotimes (i 128) (ram-write32 (+ #x50000 (* 4 i)) 0))
  (ram-write32 #x50000 at) (ram-write32 #x50004 (length args))
  (loop for b in args for i from 0 do (ram-write8 (+ #x50000 260 i) b))
  (rpc-call #x80000006 6 tag))

(defun iop-cstring (a)
  (coerce (loop for i from 0 for c = (ram-read8 (+ +iop-flat+ (logand a #x1FFFFF) i)) until (= c 0) collect (code-char c))
          'string))

(defun lf-last () (let ((slot (* 16 (logand (wrap 32 (- *sifq-tail* 1)) 63)))) (aref *sifq* (+ slot 4))))

(defun ioplf-main ()
  (stage-reset)
  (setq *kern-log* 0 *sifq-head* 0 *sifq-tail* 0)
  (iop-cpu-reset)
  (iop-kernel-reset)
  (make-iop-disc "/test/lf.iso" (list (cons "GOOD.IRX" (irx-bytes *good* "good"))
                                       (cons "BAD.IRX" (irx-bytes *bad* "bad"))
                                       (cons "MCMAN.IRX" (irx-bytes *bad* "mcman"))
                                       ;; its ELF header alone: the program headers it names are past its end
                                       (cons "TRUNC.IRX" (subseq (irx-bytes *good* "good") 0 52))))
  (setq *ldr-buf* (stage-alloc 4096))
  (dotimes (i 12) (ram-write8 (+ #x7F000 i) (char-code (char "/test/lf.iso" i))))
  (check "the disc opens" (disc-open (host-file-open #x7F000 12)) 0)
  (setq *ee-cycles* 0 *iop-ee-mark* 0)
  (let ((tail *sifq-tail*))
    (lf-call "cdrom0:\\IOP\\GOOD.IRX;1" #x71)
    (check "GOOD.IRX: no answer yet, modules on the IOP" (list (- *sifq-tail* tail) *iop-lle-on*) '(0 1))
    ;; the EE's clock goes on; the IOP catches up at an eighth of it
    (setq *ee-cycles* 800000)
    (iop-catch-up)
    (check "the IOP ran a hundred thousand cycles" (list *iop-ee-mark* (>= *iop-cycles* 100000)) '(800000 t))
    (check "then its answer: the id, the start's 2; an RPC_END"
           (list (ram-read32 #x160000) (ram-read32 #x160004) (- *sifq-tail* tail) (lf-last)) (list 1 2 1 #x71))
    (let ((base (aref *iop-mod-base* 0)))
      (check "its start saw argc 2 and argv[1] \"x\"" (list (ram-read32 (+ +iop-flat+ base 60))
                                                             (ram-read8 (+ +iop-flat+ (logand (ram-read32 (+ +iop-flat+ base 64)) #x1FFFFF))))
             '(2 120))))
  (let ((tail *sifq-tail*))
    (lf-call "cdrom0:\\IOP\\BAD.IRX;1" #x72)
    (check "BAD.IRX: answered at once, -200" (list (- *sifq-tail* tail) (ram-read32 #x160000)) (list 1 (wrap 32 -200))))
  (let ((tail *sifq-tail*) (mods *iop-mods*))
    (lf-call "cdrom0:\\IOP\\MCMAN.IRX;1" #x73)
    (check "MCMAN.IRX: a module as any other, its missing import -200, no module on the IOP"
           (list (- *sifq-tail* tail) (ram-read32 #x160000) (- *iop-mods* mods)) (list 1 (wrap 32 -200) 0)))
  (let ((tail *sifq-tail*))
    (lf-call "cdrom0:\\IOP\\TRUNC.IRX;1" #x7C)
    (check "an IRX cut after its header: KE_ILLEGAL_OBJECT at once" (list (- *sifq-tail* tail) (ram-read32 #x160000))
           (list 1 (wrap 32 -201))))
  ;; paths no device has
  (let ((tail *sifq-tail*))
    (lf-call "cdrom0:\\IOP\\NONE.IRX;1" #x74)
    (check "a path the disc has not: KE_NOFILE at once" (list (- *sifq-tail* tail) (ram-read32 #x160000)) (list 1 (wrap 32 -203)))
    (lf-call "host:none.irx" #x75)
    (check "a device that is not here: KE_NOFILE" (ram-read32 #x160000) (wrap 32 -203)))
  ;; a module in IOP memory: a heap block (function 1, its size), the module's bytes put there (the EE's DMA), then
  ;; LOADFILE's function 6
  (let* ((v (irx-bytes *good* "good")) (n (length v)) (tail *sifq-tail*) (heap 0) (mods *iop-mods*))
    (ram-write32 #x50000 n)
    (rpc-call #x80000003 1 #x76)
    (setq heap (ram-read32 #x160000))
    (check "the IOP heap: a block of sysmem's" (list (> heap 0) (< heap #x200000) (= (iop-free heap) 0)) '(t t t))
    (ram-write32 #x50000 n)
    (rpc-call #x80000003 1 #x77)
    (setq heap (ram-read32 #x160000))
    (dotimes (i n) (ram-write8 (+ +iop-flat+ heap i) (aref v i)))
    (setq tail *sifq-tail*)
    (lf-buffer-call heap (list 97 0 98 99 0 100 101 102 0) #x78)
    (check "the buffer's module: no answer yet" (- *sifq-tail* tail) 0)
    (setq *ee-cycles* (+ *ee-cycles* 800000))
    (iop-catch-up)
    (check "then its answer: the next id, the start's 2"
           (list (ram-read32 #x160000) (ram-read32 #x160004) (- *sifq-tail* tail) (lf-last)) (list (+ mods 1) 2 1 #x78))
    (let ((base (aref *iop-mod-base* mods)))
      (check "its start saw argc 4, argv[0] \"LBbyEE\", argv[1] \"a\""
             (list (ram-read32 (+ +iop-flat+ base 60)) (iop-cstring (ram-read32 (+ +iop-flat+ base 68)))
                   (iop-cstring (ram-read32 (+ +iop-flat+ base 64))))
             '(4 "LBbyEE" "a"))
      (check "the module in a block of its own, not the heap's" (/= base heap) t))
    (ram-write32 #x50000 heap)
    (rpc-call #x80000003 2 #x79)
    (check "the heap block freed: 0" (ram-read32 #x160000) 0))
  (let ((heap 0))
    (ram-write32 #x50000 64)
    (rpc-call #x80000003 1 #x7A)
    (setq heap (ram-read32 #x160000))
    (dotimes (i 64) (ram-write8 (+ +iop-flat+ heap i) 120))
    (lf-buffer-call heap nil #x7B)
    (check "a buffer of 64 'x': KE_ILLEGAL_OBJECT at once" (ram-read32 #x160000) (wrap 32 -201)))
  nil)

(ioplf-main)
