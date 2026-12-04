;;;; iop.lisp - tests of the IOP's HLE at the SIF level: FILEIO's answers, by its protocols.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RPC servers of src/sys/ps2/iop.lisp called as a SIF call would call
;;;; them, their arguments and answers in EE RAM, on a small ISO 9660 image
;;;; made here: FILEIO's initialisation answers its version as text (Play!'s
;;;; Iop_FileIo.cpp); the version picks the protocol: the old one, 2100's
;;;; open, and 2200's answers to a buffer of the EE's with a SIF command; an
;;;; IOP reset sets FILEIO's and LOADFILE's versions from the image it loads
;;;; (each module's ident, else the image's name), which their
;;;; initialisations answer; the run's summary keeps the last module loaded
;;;; and the last call.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun ram-text (a n)
  (coerce (loop for i below n collect (code-char (ram-read8 (+ a i)))) 'string))

(defun ram-fill (a n v) (dotimes (i n) (ram-write8 (+ a i) v)))

(defun ram-put-text (a s)
  "S at A, then a 0"
  (dotimes (i (length s)) (ram-write8 (+ a i) (char-code (char s i))))
  (ram-write8 (+ a (length s)) 0))

(defun ram-words (a n) (loop for i below n collect (ram-read32 (+ a (* 4 i)))))

;;; ---- a disc image: ISO 9660, 2048-byte sectors ------------------------------------------------

(defun file-byte (i) (logand (+ (* i 7) 3) 255))

(defun v-both32 (v at x)
  "X both-endian at AT: little-endian, then big-endian"
  (dotimes (i 4)
    (setf (aref v (+ at i)) (ldb (byte 8 (* 8 i)) x)
          (aref v (+ at 7 (- i))) (ldb (byte 8 (* 8 i)) x))))

(defun v-text (v at s) (dotimes (i (length s)) (setf (aref v (+ at i)) (char-code (char s i)))))

(defun v-dirent (v at lba size dirp name)
  "a directory record at AT -> its length"
  (let ((len (* 2 (ceiling (+ 33 (length name)) 2))))
    (setf (aref v at) len (aref v (+ at 25)) (if dirp 2 0) (aref v (+ at 32)) (length name))
    (v-both32 v (+ at 2) lba) (v-both32 v (+ at 10) size)
    (v-text v (+ at 33) name)
    len))

(defun v-dir (v lba parent entries)
  "the directory at sector LBA: . and .., then ENTRIES ((name lba size dirp) ...)"
  (let ((p (* lba 2048)))
    (incf p (v-dirent v p lba 2048 t (string (code-char 0))))
    (incf p (v-dirent v p parent 2048 t (string (code-char 1))))
    (loop for (name l size dirp) in entries do (incf p (v-dirent v p l size dirp name)))))

(defconstant +file-size+ 2100)          ; DATA/FILE.BIN, sectors 20 and 21

(defun make-disc ()
  (let ((v (make-array (* 29 2048) :element-type '(unsigned-byte 8) :initial-element 0)))
    (setf (aref v (* 16 2048)) 1 (aref v (+ (* 16 2048) 6)) 1)
    (v-text v (+ (* 16 2048) 1) "CD001")
    (v-dirent v (+ (* 16 2048) 156) 18 2048 t (string (code-char 0)))
    (setf (aref v (* 17 2048)) 255)
    (v-text v (+ (* 17 2048) 1) "CD001")
    (v-dir v 18 18 '(("DATA" 19 2048 t) ("IOP" 22 2048 t)))
    (v-dir v 19 18 `(("FILE.BIN;1" 20 ,+file-size+ nil)))
    (dotimes (i +file-size+) (setf (aref v (+ (* 20 2048) i)) (file-byte i)))
    ;; IOP images: the first with FILEIO's string across its two sectors (after one that is not a version),
    ;; the others none (one with a version too short), their names a version or not
    (v-dir v 22 18 '(("IOPRP280.IMG;1" 23 3000 nil) ("IOPRP255.IMG;1" 25 100 nil) ("IOPRP16.IMG;1" 26 100 nil)
                     ("DNAS300.IMG;1" 27 100 nil) ("OTHER.IMG;1" 28 100 nil)))
    (v-text v (+ (* 23 2048) 100) "PsIIfileio  2a00")
    (v-text v (+ (* 23 2048) 2040) "PsIIfileio  2810")
    (v-text v (+ (* 23 2048) 2500) "PsIIloadfile2820")
    (v-text v (* 28 2048) "PsIIfileio  12")
    (ref-host-file-put "/test/ps2.iso" v)))

(defun open-disc ()
  (make-disc)
  (setq *ldr-buf* (stage-alloc 4096))
  (ram-put-text #x7F000 "/test/ps2.iso")
  (check "the disc opens" (disc-open (host-file-open #x7F000 13)) 0))

;;; ---- calls ------------------------------------------------------------------------------------

(defconstant +args+ #x20000)            ; what the EE sent
(defconstant +ret+ #x10000)             ; the call's answer
(defconstant +buf+ #x30000)             ; a read's destination
(defconstant +reply+ #x31000)           ; 2200's answers
(defconstant +stat+ #x32000)
(defconstant +name+ "cdrom0:\\DATA\\FILE.BIN;1")

(defun fileio-init (size)
  "FILEIO's initialisation with a SIZE-byte answer, the answers' buffer +REPLY+ -> the answer's 8 bytes as
   text (the rest left #x2A)"
  (ram-fill +ret+ 8 42)
  (ram-fill +args+ 16 0)
  (ram-write32 +args+ +reply+)
  (check "the initialisation is answered" (iop-fileio #xFF +args+ +ret+ size) 1)
  (ram-text +ret+ 8))

(defun call (fn &rest words)
  "FILEIO's function FN with the argument WORDS (a string: its bytes and a 0) -> the call's first word"
  (ram-fill +args+ 512 0)
  (let ((at +args+))
    (dolist (w words)
      (if (stringp w)
          (progn (ram-put-text at w) (setq at (+ at (length w) 1)))
          (progn (ram-write32 at w) (setq at (+ at 4))))))
  (ram-write32 +ret+ #xEEEEEEEE)
  (unless (= (iop-fileio fn +args+ +ret+ 4) 1) (error "FAIL: FILEIO's function ~D not answered" fn))
  (ram-read32 +ret+))

(defun file-bytes-at (a off n) (loop for i below n collect (file-byte (+ off i))))
(defun ram-bytes (a n) (loop for i below n collect (ram-read8 (+ a i))))

(defun sif-last ()
  "the last packet queued to the EE: its first 4 words"
  (let ((slot (* 16 (logand (wrap 32 (- *sifq-tail* 1)) 63))))
    (loop for i below 4 collect (aref *sifq* (+ slot i)))))

(defun reply (n) (ram-words +reply+ n))

(defun old-protocol (version name-at)
  "open, read, lseek, read across a sector, getstat, close with the old protocol at VERSION, the name at
   NAME-AT in open's arguments"
  (setq *iop-fileio-version* version)
  (let* ((fd (if (= name-at 4) (call 0 1 +name+) (call 0 1 0 +name+))) (v (format nil "~D: " version)))
    (check (concatenate 'string v "open: a descriptor") (< 2 fd 32) t)
    (ram-fill +buf+ 32 0)
    (check (concatenate 'string v "read 16") (call 2 fd +buf+ 16) 16)
    (check (concatenate 'string v "the bytes read") (ram-bytes +buf+ 16) (file-bytes-at 0 0 16))
    (check (concatenate 'string v "lseek to 2040") (call 4 fd 2040 0) 2040)
    (check (concatenate 'string v "read 16 across the sector") (call 2 fd +buf+ 16) 16)
    (check (concatenate 'string v "the bytes across") (ram-bytes +buf+ 16) (file-bytes-at 0 2040 16))
    (check (concatenate 'string v "lseek 100 before the end") (call 4 fd (wrap 32 -100) 2) 2000)
    (check (concatenate 'string v "read past the end: what is left") (call 2 fd +buf+ 1000) 100)
    (ram-fill +stat+ 64 255)
    (check (concatenate 'string v "getstat") (call 12 +stat+ +name+) 0)
    (check (concatenate 'string v "the stat: mode, attribute, size") (ram-words +stat+ 3) (list #x2124 0 +file-size+))
    (check (concatenate 'string v "close") (call 1 fd) 0)
    (check (concatenate 'string v "read after close") (call 2 fd +buf+ 16) (wrap 32 -9))
    (check (concatenate 'string v "open a missing file") (if (= name-at 4) (call 0 1 "cdrom0:\\NOPE.BIN;1")
                                                              (call 0 1 0 "cdrom0:\\NOPE.BIN;1"))
           (wrap 32 -2))))

(defun cmd (fn sema &rest words)
  "2200's command FN, its header (semaphore SEMA, result pointer #x33000 and size 4) and WORDS -> the call's
   first word; the answers' buffer filled with #xAA first"
  (ram-fill +reply+ 64 #xAA)
  (apply #'call fn sema #x33000 4 words))

(defun new-protocol ()
  (setq *iop-fileio-version* 2800 *fio-reply* 0)
  (check "2800: init gives the answers' buffer" (fileio-init 8) "2800....")
  (check "2800: the buffer taken" *fio-reply* +reply+)
  (let* ((tail *sifq-tail*) (open (cmd 0 7 1 0 +name+)) (fd (nth 4 (reply 8))))
    (check "2800: open answers 1 at once" open 1)
    (check "2800: open's answer: semaphore, command, result pointer and size, descriptor, 3 zeros"
           (list (reply 4) (< 2 fd 32) (nthcdr 5 (reply 8))) (list (list 7 0 #x33000 4) t (list 0 0 0)))
    (check "2800: a SIF command #x80000011, a header alone" (list (- *sifq-tail* tail) (sif-last))
           (list 1 (list 16 0 #x80000011 0)))
    (ram-fill +buf+ 32 0)
    (check "2800: read answers 1" (cmd 2 8 fd +buf+ 16) 1)
    (check "2800: read's answer: 16 bytes" (reply 5) (list 8 2 #x33000 4 16))
    (check "2800: the bytes read" (ram-bytes +buf+ 16) (file-bytes-at 0 0 16))
    (cmd 4 9 fd 2040 0)
    (check "2800: lseek's answer: the position" (reply 5) (list 9 4 #x33000 4 2040))
    (cmd 2 8 fd +buf+ 16)
    (check "2800: the bytes across the sector" (ram-bytes +buf+ 16) (file-bytes-at 0 2040 16))
    (ram-fill +stat+ 64 #x55)
    (cmd 12 10 +stat+ +name+)
    (check "2800: getstat's answer: 0, the stat buffer, mode, attribute, size, then zeros"
           (list (reply 9) (ram-words (+ +reply+ 36) 7)) (list (list 10 12 #x33000 4 0 +stat+ #x2124 0 +file-size+)
                                                               (list 0 0 0 0 0 0 0)))
    (check "2800: the stat buffer itself untouched (the EE's library copies the answer)" (ram-words +stat+ 1)
           (list #x55555555))
    (cmd 12 10 +stat+ "cdrom0:\\NOPE.BIN;1")
    (check "2800: getstat of a missing file" (nth 4 (reply 5)) (wrap 32 -2))
    (cmd 1 11 fd)
    (check "2800: close's answer" (reply 8) (list 11 1 #x33000 4 0 0 0 0))
    (let ((unknown *iop-unknown*))
      (cmd 9 12 "cdrom0:\\DATA")
      (check "2800: dopen has no HLE: -1, counted" (list (nth 4 (reply 5)) (- *iop-unknown* unknown))
             (list (wrap 32 -1) 1))
      (cmd 9 12 "cdrom0:\\DATA")
      (check "2800: said once, counted again" (- *iop-unknown* unknown) 2))
    (check "2800: every command told the EE" (- *sifq-tail* tail) 9)))

(defun reset (arg &optional (cid #x80000003))
  "the IOP reset command with ARG as SifIopReset sends it, to the IOP's address 0 -> FILEIO's version after it"
  (ram-fill #x40000 128 0)
  (ram-write32 #x40000 (+ 24 (length arg) 1)) (ram-write32 #x40008 cid)
  (ram-write32 #x40010 (length arg))
  (ram-put-text #x40018 arg)
  (sif-dma #x40000 0 (+ 24 (length arg) 1) 0)
  *iop-fileio-version*)

(defun loadfile-init ()
  "LOADFILE's initialisation -> its 4-byte answer as text"
  (ram-fill +ret+ 4 42)
  (iop-rpc #x80000006 #xFF +args+ 0 +ret+ 4)
  (ram-text +ret+ 4))

(defun resets ()
  (check "before a reset, LOADFILE answers the console's own" (loadfile-init) "2710")
  (check "reset: FILEIO's string in the image, across a sector, over its name"
         (reset "rom0:UDNL cdrom0:\\IOP\\IOPRP280.IMG;1") 2810)
  (check "init answers the new version" (fileio-init 8) "2810....")
  (check "LOADFILE: its own ident in the image" (loadfile-init) "2820")
  (check "2810: the answers' buffer taken" *fio-reply* +reply+)
  (check "reset: no string, the name: 255 is 2550" (reset "rom0:UDNL cdrom0:\\IOP\\IOPRP255.IMG;1") 2550)
  (check "LOADFILE: no ident, the name" (loadfile-init) "2550")
  (check "a reset forgets the answers' buffer" *fio-reply* 0)
  (check "reset: the name, 16 is 1600" (reset "rom0:UDNL cdrom0:\\IOP\\IOPRP16.IMG;1") 1600)
  (check "reset: the name, DNAS300 is 3000" (reset "rom0:UDNL cdrom0:\\IOP\\DNAS300.IMG;1") 3000)
  (check "reset: an image not on the disc, its name" (reset "rom0:UDNL cdrom0:\\IOP\\IOPRP300.IMG;1") 3000)
  (check "another command to address 0: no reset" (reset "rom0:UDNL cdrom0:\\IOP\\OTHER.IMG;1" #x80000001) 3000)
  (check "reset: no version anywhere, the console's FILEIO" (reset "rom0:UDNL cdrom0:\\IOP\\OTHER.IMG;1") 1000)
  (check "LOADFILE: the console's own" (loadfile-init) "2710")
  (reset "rom0:UDNL cdrom0:\\IOP\\IOPRP16.IMG;1")
  (check "reset: no image, the console's FILEIO" (reset "rom0:UDNL") 1000))

(defun summary ()
  "what the run's summary names: the last module LOADFILE loaded, the last RPC call"
  (setq *iop-last-module* (stage-alloc 96) *iop-last-module-len* 0 *iop-modules* 0)
  (ram-fill +args+ 512 0)
  (ram-put-text (+ +args+ 8) "cdrom0:\\IOP\\SIO2MAN.IRX;1")
  (iop-rpc #x80000006 0 +args+ 512 +ret+ 8)
  (check "LOADFILE's load: counted, its path kept" (list *iop-modules* (ram-text *iop-last-module* *iop-last-module-len*))
         (list 1 "cdrom0:\\IOP\\SIO2MAN.IRX;1"))
  ;; a CALL packet (#x8000000A): function 12 of server #x80001300
  (ram-fill #x40000 64 0)
  (ram-write32 #x40000 56) (ram-write32 #x40008 #x8000000A) (ram-write32 #x40020 12)
  (ram-write32 #x40034 (logxor #x80001300 #xACACACAC))
  (sif-command #x40000)
  (check "a call: its server and function kept" (list *iop-last-sid* *iop-last-fn*) (list #x80001300 12)))

(defun iop-main ()
  (stage-reset)
  (setq *kern-log* 0)
  (open-disc)
  (setq *iop-fileio-version* 1000)
  (check "init, 8 bytes: the version and four dots" (fileio-init 8) "1000....")
  (check "1000: no answers' buffer" *fio-reply* 0)
  (check "init, 4 bytes: the version alone" (fileio-init 4) "1000****")
  (old-protocol 1000 4)
  (old-protocol 2100 8)
  (new-protocol)
  (resets)
  (summary)
  ;; SMFLAG: SIFINIT (the IOP's sifman), CMDINIT (its sifcmd, what sceSifInitCmd waits for), BOOTEND; the EE reads
  ;; it from its register and from SifGetReg
  (check "SMFLAG: SIFINIT, CMDINIT and BOOTEND, both ways" (list (io-read32 #x1000F230) (sif-get-reg 4))
         '(#x70000 #x70000))
  (sif-two-packets)
  (setq *iop-fileio-version* 1000 *fio-reply* 0)
  nil)

(defun sif-two-packets ()
  "two packets for the EE queued at once: the second lands only after the EE sets its DMA chain again (its
   handler clears the first's size before that, as the console's sifcmd does)"
  (setq *sifq-head* 0 *sifq-tail* 0 *sif-busy* 0 *sif-ee-recv* (ee-addr #x1F0000))
  (let ((s *sifq-stage*))
    (setf (aref s 0) 48 (aref s 1) 0 (aref s 2) #x80000008 (aref s 3) 0) (sifq-push 12)
    (setf (aref s 0) 24 (aref s 1) 0 (aref s 2) #x80000001 (aref s 3) 0) (sifq-push 6))
  (sif-deliver)
  (check "the first lands: RPC_END" (ram-read32 (+ *sif-ee-recv* 8)) #x80000008)
  (ram-write8 *sif-ee-recv* 0)
  (sif-deliver)
  (check "its size cleared by the handler, the chain not set again: the second waits" (list (ram-read32 (+ *sif-ee-recv* 8)) (- *sifq-tail* *sifq-head*))
         '(#x80000008 1))
  (sif-packet-processed)
  (sif-deliver)
  (check "after sceSifSetDChain: SET_SREG lands" (list (ram-read32 (+ *sif-ee-recv* 8)) (- *sifq-tail* *sifq-head*)) '(#x80000001 0))
  (setq *sifq-head* 0 *sifq-tail* 0 *sif-busy* 0 *sif-ee-recv* 0))

(iop-main)
