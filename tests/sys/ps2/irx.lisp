;;;; irx.lisp - for the IOP's tests: IRX files made in Lisp, and a small assembler for their code with relocations.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; MAKE-IRX builds an IRX file (ELF32 MIPS of type #xFF80: a .iopmod
;;;; section and program, one PT_LOAD, a .rel.text). IRX-ASSEMBLE takes a
;;;; program for the r3000a model whose items may also be
;;;;   (:la reg label)      the address of LABEL: lui + addiu, HI16/LO16 relocations
;;;;   (:call label)        jal LABEL; nop, an R_MIPS_26 relocation
;;;;   (:li reg value)      lui + ori of a 32-bit VALUE
;;;;   (:store reg label)   la t9, LABEL; sw reg, 0(t9)
;;;;   (:load reg label)    la t9, LABEL; lw reg, 0(t9); nop
;;;;   (:ptr label)         a word holding LABEL's address, an R_MIPS_32 relocation
;;;;   (:import "name" version (function label) ...)  an import table, a stub labelled for each function
;;;;   (:asciz "text")      the bytes and a 0, to a word
;;;; and returns the words and the relocations ((offset . type) ...), the image's base being 0.

(in-package :sys.ps2)

;;; ---- an IRX file -----------------------------------------------------------------------------

(defun v32 (v at x) (dotimes (i 4) (setf (aref v (+ at i)) (ldb (byte 8 (* 8 i)) x))))
(defun v16 (v at x) (dotimes (i 2) (setf (aref v (+ at i)) (ldb (byte 8 (* 8 i)) x))))

(defun make-irx (words data memsz relocs name version)
  "an IRX: the image WORDS then the bytes DATA (filesz), MEMSZ in memory, RELOCS ((offset . type) ...)"
  (let* ((filesz (+ (* 4 (length words)) (length data)))
         (iopmod 116) (iopmod-size (+ 26 (length name) 1))
         (image #x100) (rel (+ image (* 4 (ceiling filesz 4)))) (rel-size (* 8 (length relocs)))
         (strtab (+ rel rel-size)) (names (format nil "~C.iopmod~C.text~C.rel.text~C.shstrtab~C"
                                                 (code-char 0) (code-char 0) (code-char 0) (code-char 0) (code-char 0)))
         (shoff (* 4 (ceiling (+ strtab (length names)) 4)))
         (v (make-array (+ shoff (* 40 5)) :element-type '(unsigned-byte 8) :initial-element 0)))
    ;; the ELF header: class 32, little-endian, type #xFF80, MIPS
    (v32 v 0 #x464C457F) (setf (aref v 4) 1 (aref v 5) 1 (aref v 6) 1)
    (v16 v 16 #xFF80) (v16 v 18 8) (v32 v 20 1) (v32 v 24 0) (v32 v 28 52) (v32 v 32 shoff)
    (v16 v 40 52) (v16 v 42 32) (v16 v 44 2) (v16 v 46 40) (v16 v 48 5) (v16 v 50 4)
    ;; programs: the .iopmod, the image
    (v32 v 52 #x70000080) (v32 v 56 iopmod) (v32 v 68 iopmod-size) (v32 v 72 iopmod-size) (v32 v 80 4)
    (v32 v 84 1) (v32 v 88 image) (v32 v 100 filesz) (v32 v 104 memsz) (v32 v 108 7) (v32 v 112 16)
    ;; .iopmod: module info none, entry 0, gp, text, data and bss sizes, version, name
    (v32 v iopmod #xFFFFFFFF) (v32 v (+ iopmod 4) 0) (v32 v (+ iopmod 8) #x8000)
    (v32 v (+ iopmod 12) (* 4 (length words))) (v32 v (+ iopmod 16) (length data))
    (v32 v (+ iopmod 20) (- memsz filesz)) (v16 v (+ iopmod 24) version)
    (dotimes (i (length name)) (setf (aref v (+ iopmod 26 i)) (char-code (char name i))))
    (loop for w in words for at from image by 4 do (v32 v at w))
    (dotimes (i (length data)) (setf (aref v (+ image (* 4 (length words)) i)) (aref data i)))
    (loop for (off . type) in relocs for at from rel by 8 do (v32 v at off) (v32 v (+ at 4) type))
    (dotimes (i (length names)) (setf (aref v (+ strtab i)) (char-code (char names i))))
    ;; sections: null, .iopmod, .text, .rel.text, .shstrtab
    (flet ((sec (k nm type off size link info)
             (let ((at (+ shoff (* 40 k))))
               (v32 v at nm) (v32 v (+ at 4) type) (v32 v (+ at 16) off) (v32 v (+ at 20) size)
               (v32 v (+ at 24) link) (v32 v (+ at 28) info) (v32 v (+ at 32) 4) (v32 v (+ at 36) (if (= type 9) 8 0)))))
      (sec 1 1 #x70000080 iopmod iopmod-size 0 0)
      (sec 2 9 1 image filesz 0 0)
      (sec 3 15 9 rel rel-size 0 2)
      (sec 4 25 3 strtab (length names) 0 0))
    v))

(defun put-file (v at)
  "the file V at flat AT -> its size"
  (dotimes (i (length v)) (mem-write 8 (+ at i) (aref v i)))
  (length v))

(defun bytes-of (s) (map 'vector #'char-code s))

;;; ---- the assembler ------------------------------------------------------------------------------

(defun irx-item-size (x)
  (cond ((symbolp x) 0)
        ((integerp x) 4)
        ((member (car x) '(:la :call :li)) 8)
        ((eq (car x) :store) 12)
        ((eq (car x) :load) 16)
        ((eq (car x) :ptr) 4)
        ((eq (car x) :import) (+ 20 (* 8 (length (cdddr x))) 8))
        ((eq (car x) :asciz) (* 4 (ceiling (1+ (length (second x))) 4)))
        (t 4)))

(defun irx-name-words (name)
  (let ((b (make-array 8 :initial-element 0)))
    (dotimes (i (length name)) (setf (aref b i) (char-code (char name i))))
    (list (logior (aref b 0) (ash (aref b 1) 8) (ash (aref b 2) 16) (ash (aref b 3) 24))
          (logior (aref b 4) (ash (aref b 5) 8) (ash (aref b 6) 16) (ash (aref b 7) 24)))))

(defun irx-assemble (items)
  "the words and relocations of ITEMS (header)"
  (let ((labels nil) (pc 0))
    (dolist (x items)
      (when (symbolp x) (push (cons x pc) labels))
      (when (and (consp x) (eq (car x) :import))
        (let ((at (+ pc 20)))
          (dolist (f (cdddr x)) (push (cons (second f) at) labels) (incf at 8))))
      (incf pc (irx-item-size x)))
    (flet ((addr (l) (or (cdr (assoc l labels)) (error "irx-assemble: no label ~S" l)))
           (hi (v) (ldb (byte 16 0) (ash (+ v #x8000) -16)))
           (lo (v) (let ((l (ldb (byte 16 0) v))) (if (>= l #x8000) (- l #x10000) l))))
      (let ((prog nil) (relocs nil) (pc 0))
        (dolist (x items)
          (cond ((symbolp x) (push x prog))
                ((integerp x) (push x prog))
                ((eq (car x) :la)
                 (let ((v (addr (third x))))
                   (push (list 'lui (second x) (hi v)) prog) (push (list 'addiu (second x) (second x) (lo v)) prog)
                   (push (cons pc 5) relocs) (push (cons (+ pc 4) 6) relocs)))
                ((eq (car x) :call)
                 (push (list 'jal (second x)) prog) (push '(sll 0 0 0) prog) (push (cons pc 4) relocs))
                ((eq (car x) :li)
                 (let ((v (ldb (byte 32 0) (third x))))
                   (push (list 'lui (second x) (ldb (byte 16 16) v)) prog)
                   (push (list 'ori (second x) (second x) (ldb (byte 16 0) v)) prog)))
                ((member (car x) '(:store :load))
                 (let ((v (addr (third x))))
                   (push (list 'lui 25 (hi v)) prog) (push (list 'addiu 25 25 (lo v)) prog)
                   (push (cons pc 5) relocs) (push (cons (+ pc 4) 6) relocs)
                   (if (eq (car x) :store)
                       (push (list 'sw (second x) 0 25) prog)
                       (progn (push (list 'lw (second x) 0 25) prog) (push '(sll 0 0 0) prog)))))
                ((eq (car x) :ptr) (push (addr (second x)) prog) (push (cons pc 2) relocs))
                ((eq (car x) :import)
                 (push #x41E00000 prog) (push 0 prog) (push (third x) prog)
                 (dolist (w (irx-name-words (second x))) (push w prog))
                 (dolist (f (cdddr x))
                   (push (second f) prog) (push #x03E00008 prog) (push (logior #x24000000 (first f)) prog))
                 (push 0 prog) (push 0 prog))
                ((eq (car x) :asciz)
                 (let* ((s (second x)) (n (* 4 (ceiling (1+ (length s)) 4))) (b (make-array n :initial-element 0)))
                   (dotimes (i (length s)) (setf (aref b i) (char-code (char s i))))
                   (loop for i from 0 below n by 4
                         do (push (logior (aref b i) (ash (aref b (+ i 1)) 8) (ash (aref b (+ i 2)) 16)
                                          (ash (aref b (+ i 3)) 24))
                                  prog))))
                (t (push x prog)))
          (incf pc (irx-item-size x)))
        (values (isa.mips:mips-assemble :r3000a (nreverse prog) 0) (nreverse relocs) labels)))))

(defun irx-label (labels l) (cdr (assoc l labels)))

;;; ---- a disc with IRX files -------------------------------------------------------------------

(defun iso-dirent (v at lba size dirp name)
  "an ISO 9660 directory record at AT of the vector V -> its length"
  (let ((len (* 2 (ceiling (+ 33 (length name)) 2))))
    (setf (aref v at) len (aref v (+ at 25)) (if dirp 2 0) (aref v (+ at 32)) (length name))
    (dotimes (i 4)
      (setf (aref v (+ at 2 i)) (ldb (byte 8 (* 8 i)) lba) (aref v (+ at 9 (- i))) (ldb (byte 8 (* 8 i)) lba)
            (aref v (+ at 10 i)) (ldb (byte 8 (* 8 i)) size) (aref v (+ at 17 (- i))) (ldb (byte 8 (* 8 i)) size)))
    (dotimes (i (length name)) (setf (aref v (+ at 33 i)) (char-code (char name i))))
    len))

(defun make-iop-disc (path files)
  "a disc image at host PATH (the evaluator's files): a directory IOP holding FILES ((name . bytes) ...)"
  (let* ((lba 20) (places (loop for (name . b) in files
                                collect (prog1 (list name lba b) (incf lba (max 1 (ceiling (length b) 2048))))))
         (v (make-array (* lba 2048) :element-type '(unsigned-byte 8) :initial-element 0)))
    (setf (aref v (* 16 2048)) 1 (aref v (+ (* 16 2048) 6)) 1)
    (dotimes (i 5) (setf (aref v (+ (* 16 2048) 1 i)) (char-code (char "CD001" i))))
    (iso-dirent v (+ (* 16 2048) 156) 18 2048 t (string (code-char 0)))
    (setf (aref v (* 17 2048)) 255)
    (dotimes (i 5) (setf (aref v (+ (* 17 2048) 1 i)) (char-code (char "CD001" i))))
    (let ((p (* 18 2048)))
      (incf p (iso-dirent v p 18 2048 t (string (code-char 0))))
      (incf p (iso-dirent v p 18 2048 t (string (code-char 1))))
      (iso-dirent v p 19 2048 t "IOP"))
    (let ((p (* 19 2048)))
      (incf p (iso-dirent v p 19 2048 t (string (code-char 0))))
      (incf p (iso-dirent v p 18 2048 t (string (code-char 1))))
      (loop for (name l b) in places
            do (incf p (iso-dirent v p l (length b) nil (concatenate 'string name ";1")))
               (dotimes (i (length b)) (setf (aref v (+ (* l 2048) i)) (aref b i)))))
    (ref-host-file-put path v)))
