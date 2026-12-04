;;;; iop.lisp - the IOP as HLE at the SIF level: the SIF command protocol, RPC servers of the IOP's modules (fileio, cdvd, loadfile, heap, pad, mc, sound).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No IOP code runs: the EE's SIF libraries (sifcmd, sifrpc, in the
;;;; game) talk to this description. What the EE sends with SifSetDma
;;;; (sys.lisp) arrives at SIF-DMA; what the IOP would send back is queued
;;;; and delivered one packet at a time into the EE's command buffer, with
;;;; DMA channel 5 (SIF0)'s interrupt, the EE's handler taking it and
;;;; calling isceSifSetDChain when done. As Play!'s SIF [PLAY]
;;;; (Source/ee/SIF.cpp, SifDefs.h; ps2sdk's sifcmd.c, sifrpc.c [PS2SDK]):
;;;;
;;;;   header (16 bytes): psize 0-7, dsize 8-31; dest; cid; opt
;;;;   #x80000002 INIT    opt 0: the EE's receive buffer at +16; opt 1:
;;;;                      answered by SET_SREG (#x80000001) index 0 value 1
;;;;   #x80000009 BIND    recordId packetAddr rpcId clientDataAddr serverId
;;;;   #x8000000A CALL    ... rpcNumber sendSize recv recvSize recvMode serverDataAddr
;;;;   #x8000000C RDATA   ... receiveDataAddr srcPtr dstPtr size (IOP -> EE)
;;;;   #x80000008 the answer (RPC_END): recordId packetAddr rpcId
;;;;                      clientDataAddr cid serverDataAddr buffer cbuffer
;;;;
;;;; Every bind succeeds (a server's data is its id xor #xACACACAC, its
;;;; receive buffer the token #xDEADBEF0: data sent there stays in EE
;;;; memory, where the call's server reads it). A call runs the server's
;;;; function at once and writes its answer into the EE's receive buffer;
;;;; a server that answers later (the cdvd callback server) does not
;;;; answer. SMFLG reads as initialised, SUBADDR is the IOP's command
;;;; buffer. The modules' interfaces follow Play!'s HLE modules (Iop_*.cpp)
;;;; and ps2sdk's headers, cited per server.

(in-package :sys.ps2)

(defconstant +sif-cmd-buf+ #x0001F000)    ; the IOP's command buffer (SUBADDR)
(defconstant +rpc-recv+ #xDEADBEF0)
(defconstant +rpc-xor+ #xACACACAC)

(declaim (type (unsigned-byte 32) *sif-ee-recv* *sif-data* *sif-data-size* *sif-mainaddr* *sifq-head*
               *sifq-tail* *sif-busy* *iop-modules* *iop-calls* *iop-unknown*)
         (type (simple-array (unsigned-byte 32) (1024)) *sifq*)
         (type (simple-array (unsigned-byte 32) (8)) *sif-sreg*))
(defparameter *sif-ee-recv* 0)            ; the EE's command buffer (physical)
(defparameter *sif-data* 0)               ; where the last RPC's data were sent from (physical)
(defparameter *sif-data-size* 0)
(defparameter *sif-mainaddr* 0)
(defparameter *sifq* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0)) ; 64 packets of 16 words
(defparameter *sifq-head* 0)
(defparameter *sifq-tail* 0)
(defparameter *sif-busy* 0)               ; 1: a packet delivered and not yet taken
(defparameter *sif-sreg* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iop-modules* 0)            ; modules "loaded"
(defparameter *iop-calls* 0)
(defparameter *iop-unknown* 0)
(declaim (type (unsigned-byte 32) *iop-bind-none* *iop-bind-none-sid*))
(defparameter *iop-bind-none* 0)          ; binds answered none, and the first such server
(defparameter *iop-bind-none-sid* 0)
(declaim (type (unsigned-byte 32) *iop-fileio-version* *fio-reply* *fio-said*))
(defparameter *iop-fileio-version* 1000)  ; FILEIO's version: the console's own modules' (Play!'s default),
                                          ; or the one in the image an IOP reset loaded
(declaim (type (unsigned-byte 32) *iop-last-module* *iop-last-module-len* *iop-last-sid* *iop-last-fn*))
(defparameter *iop-last-module* 0)        ; a copy of the last module path LOADFILE loaded (flat; 0: none yet)
(defparameter *iop-last-module-len* 0)
(defparameter *iop-last-sid* 0)           ; the last RPC call: its server and function, for the run's summary
(defparameter *iop-last-fn* 0)
(declaim (type (unsigned-byte 32) *iop-loadfile-version*))
(defparameter *iop-loadfile-version* 0)   ; LOADFILE's, from the image an IOP reset loaded; 0: the console's own
(defparameter *fio-reply* 0)              ; where FILEIO's newer protocol puts its answers (flat; 0: not given)
(defparameter *fio-said* 0)               ; the newer protocol's commands without HLE already said (a bit each)

(defun sif-get-reg (r)
  (declare (type (unsigned-byte 32) r))
  (case r
    (1 *sif-mainaddr*) (2 +sif-cmd-buf+) (3 0) (4 +sif-smflg+)
    (#x80000000 0) (#x80000002 1)
    (t 0)))

(defun sif-set-reg (r v)
  (declare (type (unsigned-byte 32) r v))
  (when (= r 1) (setq *sif-mainaddr* v))
  nil)

;;; ---- packets to the EE ----------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 32) (16)) *sifq-stage*))
(defparameter *sifq-stage* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))

(defun sifq-push (words)
  "queue a packet of WORDS words (in *SIFQ-STAGE*)"
  (declare (type (unsigned-byte 32) words))
  (let ((slot (* 16 (logand *sifq-tail* 63))))
    (dotimes (i 16) (setf (aref *sifq* (+ slot i)) (if (< i words) (aref *sifq-stage* i) 0)))
    (setq *sifq-tail* (wrap 32 (+ *sifq-tail* 1))))
  nil)


(defun sif-rend (req cid server buffer)
  "queue the RPC_END answer to the request at flat REQ (of command CID)"
  (declare (type (unsigned-byte 32) req cid server buffer))
  (let ((s *sifq-stage*))
    (setf (aref s 0) 48 (aref s 1) (ram-read32 (+ req 4)) (aref s 2) #x80000008 (aref s 3) 0
          (aref s 4) (ram-read32 (+ req 16)) (aref s 5) (ram-read32 (+ req 20)) (aref s 6) (ram-read32 (+ req 24))
          (aref s 7) (ram-read32 (+ req 28)) (aref s 8) cid (aref s 9) server (aref s 10) buffer
          (aref s 11) (if (= cid #x80000009) #xDEADCAFE 0))
    (sifq-push 12))
  nil)

(defun sif-deliver ()
  "the next queued packet into the EE's command buffer, with SIF0's interrupt, once the EE set its SIF0 DMA chain
   again after the last one (sceSifSetDChain), as the IOP's DMA lands nothing before; a handler that only cleared
   the header's size has not taken it"
  (when (and (= *sif-busy* 0) (/= *sifq-head* *sifq-tail*) (/= *sif-ee-recv* 0))
    (let ((slot (* 16 (logand *sifq-head* 63))) (words (ceiling (logand (aref *sifq* (* 16 (logand *sifq-head* 63))) #xFF) 4)))
      (when (>= *kern-log* 2)
        (say 0 "sif: to the EE, command " (hex (aref *sifq* (+ slot 2)) 8) " (" (udec (* 4 words)) " bytes), "
             (udec (wrap 32 (- *sifq-tail* *sifq-head* 1))) " more waiting"))
      (dotimes (i words) (ram-write32 (+ *sif-ee-recv* (* 4 i)) (aref *sifq* (+ slot i))))
      (setq *sifq-head* (wrap 32 (+ *sifq-head* 1)) *sif-busy* 1)
      (setf (d-stat) (logior (d-stat) (ash 1 5)))))
  nil)

(defun sif-packet-processed ()
  (setq *sif-busy* 0)
  nil)

;;; ---- packets from the EE ---------------------------------------------------------------------

(defun sif-dma (src dst size attr)
  "one transfer of SifSetDma: SIZE bytes from the EE's SRC to the IOP's DST"
  (declare (type (unsigned-byte 32) src dst size attr) (ignore attr))
  (let ((s (ee-addr src)))
    (cond ((= dst +rpc-recv+) (setq *sif-data* s *sif-data-size* size))
          ((= dst +sif-cmd-buf+) (sif-command s))
          ;; an IOP reset: its command (#x80000003) sent to SUBADDR, which reads 0 (SIF-GET-REG)
          ((= dst 0)
           (when (>= *kern-log* 1) (say 0 "sif: IOP reset requested"))
           (when (= (ram-read32 (+ s 8)) #x80000003) (iop-reset s)))
          (t (guest-move (+ +iop-flat+ (logand dst (- +iop-size+ 1))) s (min size +iop-size+)))))
  nil)

(defun ident-version (a)
  "the version in a module's ident at flat A, the four digits after \"PsII\" and its 8-byte name
   (\"PsIIfileio  2800\") -> 0 when they are not four digits or say less than 1000"
  (declare (type (unsigned-byte 32) a))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (j 4)
      (let ((c (ram-read8 (+ a 12 j))))
        (if (and (>= c 48) (<= c 57))
            (setq n (+ (* n 10) (- c 48)))
            (return-from ident-version 0))))
    (if (>= n 1000) n 0)))

(defun image-name-version (path len)
  "the version an IOP image's name says (\"IOPRP280.IMG\", \"DNAS280.IMG\": n under 100 is n x 100, else
   n x 10, as Play!'s IopBios.cpp reads it) -> 0 when the name says none"
  (declare (type (unsigned-byte 32) path len))
  (dotimes (i len)
    (let ((k (cond ((and (<= (+ i 5) len) (= (ram-read8 (+ path i)) 73) (= (ram-read8 (+ path i 1)) 79)
                         (= (ram-read8 (+ path i 2)) 80) (= (ram-read8 (+ path i 3)) 82)
                         (= (ram-read8 (+ path i 4)) 80))
                    5)                                                                  ; IOPRP
                   ((and (<= (+ i 4) len) (= (ram-read8 (+ path i)) 68) (= (ram-read8 (+ path i 1)) 78)
                         (= (ram-read8 (+ path i 2)) 65) (= (ram-read8 (+ path i 3)) 83))
                    4)                                                                  ; DNAS
                   (t 0))))
      (unless (= k 0)
        (let ((n 0) (j (+ i k)))
          (declare (type (unsigned-byte 32) n j))
          (loop while (and (< j len) (>= (ram-read8 (+ path j)) 48) (<= (ram-read8 (+ path j)) 57)) do
            (setq n (+ (* n 10) (- (ram-read8 (+ path j)) 48)) j (+ j 1)))
          (when (> j (+ i k))
            (return-from image-name-version (if (< n 100) (* n 100) (* n 10))))))))
  0)

(declaim (type (unsigned-byte 32) *img-fileio* *img-loadfile* *img-cdvdman*))
(defparameter *img-fileio* 0)
(defparameter *img-loadfile* 0)
(defparameter *img-cdvdman* 0)            ; the version the image's CDVDMAN carries in its .iopmod, 0 none

(defun irx-iopmod-version (lba off)
  "the version in the .iopmod of the IRX at byte OFF of the disc file at sector LBA -> it, or 0 when it is no IRX"
  (declare (type (unsigned-byte 32) lba off))
  (let* ((mark *stage-top*) (h (stage-alloc 512)) (v 0))
    (declare (type (unsigned-byte 32) h v))
    (cd-read-bytes lba off 512 h)
    (when (= (ram-read32 h) #x464C457F)
      (let ((phoff (ram-read32 (+ h 28))) (phnum (logior (ram-read8 (+ h 44)) (ash (ram-read8 (+ h 45)) 8))))
        (dotimes (k (min phnum 8))
          (let ((ph (+ h (min 480 (+ phoff (* 32 k))))))
            (when (= (ram-read32 ph) #x70000080)
              (cd-read-bytes lba (+ off (ram-read32 (+ ph 4))) 32 h)
              (setq v (logior (ram-read8 (+ h 24)) (ash (ram-read8 (+ h 25)) 8)))
              (return))))))
    (setq *stage-top* mark)
    v))

(defun image-module-versions (path len)
  "the versions FILEIO's and LOADFILE's modules carry in the IOP image named at flat PATH (LEN bytes), in their
   idents (\"PsIIfileio  2800\", \"PsIIloadfile2800\"), read from the image on the disc: *IMG-FILEIO* and
   *IMG-LOADFILE*; and CDVDMAN's module version, *IMG-CDVDMAN*; 0 for one the image has not (or no image)"
  (declare (type (unsigned-byte 32) path len))
  (setq *img-fileio* 0 *img-loadfile* 0 *img-cdvdman* 0)
  (when (= (cd-lookup path len) 0)
    ;; the image's directory (ROMDIR: entries of 16 bytes, a name of 10, its extended information's size, the
    ;; file's size; the files one after the other at 16-byte steps): CDVDMAN's version, its .iopmod's
    (let* ((mark *stage-top*) (dir (stage-alloc 2048)) (lba *iso-file-lba*) (size *iso-file-size*) (off 0))
      (declare (type (unsigned-byte 32) dir lba size off))
      (cd-read-bytes lba 0 (min 2048 size) dir)
      (dotimes (k 128)
        (let ((e (+ dir (* 16 k))))
          (when (= (ram-read8 e) 0) (return))
          (when (and (bytes= e "CDVDMAN") (= (ram-read8 (+ e 7)) 0) (< off size))
            (setq *img-cdvdman* (irx-iopmod-version lba off)))
          (setq off (+ off (logand (+ (ram-read32 (+ e 12)) 15) (lognot 15))))))
      (setq *stage-top* mark))
    ;; sector by sector, the last 16 bytes of one kept in front of the next, for an ident across the two
    (let* ((mark *stage-top*) (buf (stage-alloc 2064)) (lba *iso-file-lba*) (size *iso-file-size*))
      (guest-zero buf 2064)
      (dotimes (k (ceiling size 2048))
        (guest-move buf (+ buf 2048) 16)
        (guest-zero (+ buf 16) 2048)
        (cd-read-bytes lba (* 2048 k) (min 2048 (- size (* 2048 k))) (+ buf 16))
        (dotimes (i 2048)
          (let ((a (+ buf i)))
            (when (and (= *img-fileio* 0) (bytes= a "PsIIfileio  ")) (setq *img-fileio* (ident-version a)))
            (when (and (= *img-loadfile* 0) (bytes= a "PsIIloadfile")) (setq *img-loadfile* (ident-version a))))))
      (setq *stage-top* mark)))
  nil)

(defun iop-reset (p)
  "the IOP reset command at flat P (ps2sdk's SifIopReset: the argument's length at +16, the argument at +24,
   \"rom0:UDNL\" then the image to load, such as \"cdrom0:\\IOP\\IOPRP280.IMG;1\"): the modules are the
   image's, FILEIO's and LOADFILE's versions with them: each module's own in the image, else the one the image's
   name says (as Play!'s IopBios.cpp); without an image, or one that says no version, the console's own (FILEIO
   1000, as Play!; LOADFILE's below). The IOP starts again: no module, thread, server or memory block of the
   ones before stays"
  (declare (type (unsigned-byte 32) p))
  (let* ((arg (+ p 24)) (len (cstr-len arg (min (ram-read32 (+ p 16)) 80))) (sp 0))
    (declare (type (unsigned-byte 32) arg len sp))
    (loop while (and (< sp len) (/= (ram-read8 (+ arg sp)) 32)) do (setq sp (+ sp 1)))
    (loop while (and (< sp len) (= (ram-read8 (+ arg sp)) 32)) do (setq sp (+ sp 1)))
    (setq *iop-fileio-version* 1000 *iop-loadfile-version* 0)
    (unless (>= sp len)
      (let* ((path (+ arg sp)) (plen (- len sp)) (named (image-name-version path plen)))
        (image-module-versions path plen)
        (setq *iop-fileio-version* (if (/= *img-fileio* 0) *img-fileio* (if (/= named 0) named 1000))
              *iop-loadfile-version* (if (/= *img-loadfile* 0) *img-loadfile* named))
        (when (and (= *img-fileio* 0) (= named 0))
          (say 0 "iop: reset with " (text path plen) ": no FILEIO version in the image or its name: "
               "FILEIO is the console's own, version 1000"))
        (when (>= *kern-log* 1)
          (say 0 "iop: reset with " (text path plen) ": FILEIO version " (udec *iop-fileio-version*)
               ", LOADFILE " (udec *iop-loadfile-version*))))))
  (setq *fio-reply* 0)
  (iop-cpu-reset)
  (iop-kernel-reset)
  nil)

(declaim (type (unsigned-byte 32) *sif-call-packet*))
(defparameter *sif-call-packet* 0)        ; the call being served (flat), for a server that answers later

(defun sif-call-hle (p cid)
  "the EE's call packet at flat P to a server of the HLE's (IOP-RPC)"
  (declare (type (unsigned-byte 32) p cid))
  (setq *sif-call-packet* p)
  (let* ((sid (logxor (ram-read32 (+ p 52)) +rpc-xor+)) (fn (ram-read32 (+ p 32)))
         (send (ram-read32 (+ p 36))) (recv (ram-read32 (+ p 40))) (recv-size (ram-read32 (+ p 44))))
    (setq *iop-calls* (+ *iop-calls* 1) *iop-last-sid* sid *iop-last-fn* fn)
    (when (>= *kern-log* 2)
      (say 0 "sif: call " (hex sid 8) " fn " (hex fn 4) " send " (udec send) " recv " (hex recv 8) " "
           (udec recv-size)))
    (when (= (iop-rpc sid fn *sif-data* send (if (= recv 0) 0 (ee-addr recv)) recv-size) 1)
      (sif-rend p cid 0 0)))
  nil)

(defun iop-bind-none (sid)
  "a bind of SID, a server no one stands for: counted, the first said"
  (declare (type (unsigned-byte 32) sid))
  (setq *iop-bind-none* (+ *iop-bind-none* 1))
  (when (= *iop-bind-none* 1)
    (setq *iop-bind-none-sid* sid)
    (say 0 "iop: a bind of server " (hex sid 8) ", which no module registered and the HLE does not stand for: "
         "none, and the EE binds again (said once, counted)"))
  nil)

(defun iop-hle-server-p (sid)
  "is SID one of the HLE's servers (IOP-RPC): fileio, the heap, loadfile, cdvdfsv's, mcserv, padman's"
  (declare (type (unsigned-byte 32) sid))
  (or (= sid #x80000001) (= sid #x80000003) (= sid #x80000006) (and (>= sid #x80000592) (<= sid #x8000059C))
      (= sid #x80000400) (= sid #x80000100) (= sid #x80000101) (= sid #x8000010F) (= sid #x8000011F)))

(defun sif-command (p)
  "a command packet at flat P: to the handler a module set for its command (iopsif.lisp), else the HLE's"
  (declare (type (unsigned-byte 32) p))
  (let ((cid (ram-read32 (+ p 8))))
    (if (/= (iop-sif-handler cid) 0)
        (iop-sif-to-module p)
        (sif-command-hle p cid)))
  nil)

(defun sif-command-hle (p cid)
  "a command packet at flat P that no module took: sifcmd's and sifrpc's own, and MSIFRPC's while no module serves it"
  (declare (type (unsigned-byte 32) p cid))
  (progn
    (case cid
      (#x80000002
       (if (= (ram-read32 (+ p 12)) 0)
           (setq *sif-ee-recv* (ee-addr (ram-read32 (+ p 16))))
           (let ((s *sifq-stage*))
             (setf (aref s 0) 24 (aref s 1) 0 (aref s 2) #x80000001 (aref s 3) 0 (aref s 4) 0 (aref s 5) 1)
             (sifq-push 6))))
      (#x80000009
       (let* ((sid (ram-read32 (+ p 32))) (srv (iop-server-of-sid sid)))
         (declare (type (signed-byte 32) srv))
         (when (>= *kern-log* 1) (say 0 "sif: bind " (hex sid 8)))
         (cond ((>= srv 0) (sif-rend p cid (aref *srv-sd* srv) (aref *srv-buf* srv)))  ; a module's (iopsif.lisp)
               ;; no module registered it and the HLE does not stand for it: none, and the EE's library binds
               ;; again later
               ((not (iop-hle-server-p sid)) (iop-bind-none sid) (sif-rend p cid 0 0))
               (t (sif-rend p cid (logxor sid +rpc-xor+) +rpc-recv+)))))
      (#x8000000A
       (let ((srv (iop-server-of-sd (ram-read32 (+ p 52)))))
         (declare (type (signed-byte 32) srv))
         (if (>= srv 0)
             (progn (setq *iop-calls* (+ *iop-calls* 1) *iop-last-sid* (aref *srv-sid* srv)
                          *iop-last-fn* (ram-read32 (+ p 32)))
                    (iop-call-lle p srv))
             (sif-call-hle p cid))))
      (#x8000000C
       (let ((dst (ee-addr (ram-read32 (+ p 36)))) (src (ram-read32 (+ p 32))) (size (ram-read32 (+ p 40))))
         (guest-move dst (+ +iop-flat+ (logand src (- +iop-size+ 1))) size)
         (let ((s *sifq-stage*))
           (setf (aref s 0) 48 (aref s 1) (ram-read32 (+ p 4)) (aref s 2) #x80000008 (aref s 3) 0
                 (aref s 4) (ram-read32 (+ p 16)) (aref s 5) (ram-read32 (+ p 20)) (aref s 6) (ram-read32 (+ p 24))
                 (aref s 7) (ram-read32 (+ p 28)) (aref s 8) cid (aref s 9) 0 (aref s 10) 0 (aref s 11) 0)
           (sifq-push 12))))
      ;; SET_SREG from the EE: the IOP's register; the EE waits for the same in its own
      ;; (a handshake of the msifrpc/network start-up: answered with SET_SREG back, TODO: the
      ;; module that really does)
      (#x80000001
       (let ((s *sifq-stage*))
         (setf (aref s 0) 24 (aref s 1) 0 (aref s 2) #x80000001 (aref s 3) 0
               (aref s 4) (ram-read32 (+ p 16)) (aref s 5) (ram-read32 (+ p 20)))
         (sifq-push 6)))
      ;; MSIFRPC (multi-threaded RPC, ps2sdk's iop/system/msifrpc [PS2SDK]) while its module does not run,
      ;; answered with #x80000018 packets as that module's server threads answer: a bind (#x80000019) with the
      ;; request's packet address and client, a server (its id xor #xACACACAC) and a receive
      ;; buffer, as if every server existed (the network modules' are not HLE: the games' network
      ;; libraries wait for them); a call (#x8000001A) at once, its answer's first word 0; an
      ;; unbind (#x8000001D)
      ((#x80000019 #x8000001A #x8000001D)
       (let ((s *sifq-stage*))
         (dotimes (i 16) (setf (aref s i) 0))
         (setf (aref s 0) 64 (aref s 2) #x80000018 (aref s 5) (ram-read32 (+ p 20)) (aref s 7) (ram-read32 (+ p 28))
               (aref s 8) cid)
         (when (= cid #x80000019)
           (setf (aref s 9) (logxor (ram-read32 (+ p 32)) +rpc-xor+) (aref s 10) +rpc-recv+)
           (when (>= *kern-log* 1) (say 0 "sif: mbind " (hex (ram-read32 (+ p 32)) 8))))
         (when (= cid #x8000001A)
           (setq *iop-calls* (+ *iop-calls* 1) *iop-unknown* (+ *iop-unknown* 1))
           (let ((recv (ram-read32 (+ p 40))))
             (unless (or (= recv 0) (< (ram-read32 (+ p 44)) 4)) (ram-write32 (ee-addr recv) 0))))
         (sifq-push 16)))
      ((#x80000000 #x80000003) nil)
      (otherwise
       (say 0 "sif: command " (hex cid 8) " not handled")
       (when (>= *kern-log* 2)
         (say 0 "sif: its packet " (hex (ram-read32 p) 8) " " (hex (ram-read32 (+ p 4)) 8) " " (hex (ram-read32 (+ p 12)) 8)
              " " (hex (ram-read32 (+ p 16)) 8) " " (hex (ram-read32 (+ p 20)) 8) " " (hex (ram-read32 (+ p 24)) 8))))))
  nil)

;;; ---- the RPC servers --------------------------------------------------------------------------

(defmacro a32 (i) `(ram-read32 (+ args (* 4 ,i))))
(defmacro r32 (i v) `(unless (or (= ret 0) (< ret-size (* 4 (+ ,i 1)))) (ram-write32 (+ ret (* 4 ,i)) (wrap 32 ,v))))

;; open files of fileio: their disc sector, size and position; *FD-USED* 1 a disc file, 2 the TTY (tty:)
(declaim (type (simple-array (unsigned-byte 32) (32)) *fd-lba* *fd-size* *fd-pos*)
         (type (simple-array (unsigned-byte 8) (32)) *fd-used*))
(defparameter *fd-lba* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fd-size* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fd-pos* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fd-used* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))

(defun version-word (v)
  "the four digits of version V as a little-endian word of text (2800: \"2800\")"
  (declare (type (unsigned-byte 32) v))
  (logior (+ 48 (mod (floor v 1000) 10)) (ash (+ 48 (mod (floor v 100) 10)) 8)
          (ash (+ 48 (mod (floor v 10) 10)) 16) (ash (+ 48 (mod v 10)) 24)))

(defun fileio-say-version (ret ret-size)
  "FILEIO's version as its initialisation answers it to flat RET (RET-SIZE bytes): the four digits, then
   \"....\" in an 8-byte answer (\"1000....\"; Play!'s Iop_FileIo.cpp)"
  (declare (type (unsigned-byte 32) ret ret-size))
  (let ((v *iop-fileio-version*))
    (dotimes (i (min ret-size 8))
      (ram-write8 (+ ret i) (if (< i 4)
                                (+ 48 (mod (floor v (case i (0 1000) (1 100) (2 10) (t 1))) 10))
                                46))))
  nil)

(defun fio-open (name)
  "open the cdrom0: file, or the TTY (tty:), named at flat NAME -> its descriptor, or -2 (not found) or -24 (no
   descriptor left)"
  (declare (type (unsigned-byte 32) name))
  (when (bytes= name "tty")                                                         ; tty:, tty0:
    (let ((fd 0))
      (declare (type (unsigned-byte 32) fd))
      (loop for i from 3 below 32 do (when (= (aref *fd-used* i) 0) (setq fd i) (return)))
      (return-from fio-open (if (= fd 0) -24 (progn (setf (aref *fd-used* fd) 2) fd)))))
  (if (and (= (ram-read8 name) 99) (= (cd-lookup name (cstr-len name 256)) 0))   ; "c"drom0:
      (let ((fd 0))
        (declare (type (unsigned-byte 32) fd))
        (loop for i from 3 below 32 do (when (= (aref *fd-used* i) 0) (setq fd i) (return)))
        (if (= fd 0)
            -24
            (progn (setf (aref *fd-used* fd) 1 (aref *fd-lba* fd) *iso-file-lba* (aref *fd-size* fd) *iso-file-size*
                         (aref *fd-pos* fd) 0)
                   (when (>= *kern-log* 1) (say 0 "fileio: open " (text name (cstr-len name 256)) " -> " (udec fd)))
                   fd)))
      (progn
        (when (>= *kern-log* 1) (say 0 "fileio: cannot open " (text name (cstr-len name 256))))
        -2)))

(defun fio-read (fd buf size)
  "SIZE bytes of open file FD to flat BUF -> the bytes read (none from the TTY), or -9 (FD not open)"
  (declare (type (unsigned-byte 32) fd buf size))
  (case (aref *fd-used* fd)
    (0 -9)
    (2 0)
    (t
      (let ((n (min size (- (aref *fd-size* fd) (min (aref *fd-pos* fd) (aref *fd-size* fd))))))
        (cd-read-bytes (aref *fd-lba* fd) (aref *fd-pos* fd) n buf)
        (setf (aref *fd-pos* fd) (+ (aref *fd-pos* fd) n))
        n))))

(defun fio-write (fd buf size)
  "SIZE bytes at flat BUF written to FD: descriptors 1 and 2, and those of tty:, are the TTY, whose bytes go to
   the console as they are, as the PS3's sys_tty_write does -> SIZE; a disc file takes none -> -5 (EIO, as [PS2SDK]
   cdvdman.c's cdrom device answers); -9 for a descriptor no file has"
  (declare (type (unsigned-byte 32) fd buf size))
  (cond ((or (= fd 1) (= fd 2) (= (aref *fd-used* fd) 2))
         (unless (or (= buf 0) (= size 0)) (host-write-bytes buf size))
         size)
        ((= (aref *fd-used* fd) 0) -9)
        (t -5)))

(defun fio-seek (fd off whence)
  "the position of open file FD set from OFF and WHENCE (0 the start, 1 here, 2 the end) -> the new position"
  (declare (type (unsigned-byte 32) fd whence) (type (signed-byte 64) off))
  (let ((base (case whence (0 0) (1 (aref *fd-pos* fd)) (t (aref *fd-size* fd)))))
    (setf (aref *fd-pos* fd) (wrap 32 (max 0 (+ base off))))
    (aref *fd-pos* fd)))

(defun fio-getstat (st clear name)
  "the stat of the file named at flat NAME to flat ST (0: nowhere), CLEAR bytes zeroed first (mode, attribute,
   size: Play!'s Ioman::STAT) -> 0, or -2 (not found)"
  (declare (type (unsigned-byte 32) st clear name))
  (if (= (cd-lookup name (cstr-len name 256)) 0)
      (progn (unless (= st 0)
               (guest-zero st clear)
               (ram-write32 st #x2124) (ram-write32 (+ st 4) 0) (ram-write32 (+ st 8) *iso-file-size*))
             0)
      -2))

(defun iop-fileio (fn args ret ret-size)
  "FILEIO (#x80000001). #xFF, its initialisation, answers the module's version as text, which the EE's library
   compares with its own; the version picks the protocol of the other functions (Play!'s Iop_FileIo.cpp): from
   2200 the newer one (IOP-FILEIO-2200), whose initialisation gives the buffer its answers go to; before, the old
   one (Play!'s FileIoHandler1000; 2100's open has a second word before the name, FileIoHandler2100): 0
   open(flags, name), 1 close(fd), 2 read(fd, ee buffer, size), 3 write(fd, ee buffer, size, FIO-WRITE), 4
   lseek(fd, offset, whence), 12 getstat(stat, name) -> 1 (answered)"
  (declare (type (unsigned-byte 32) fn args ret ret-size))
  (cond
    ((= fn #xFF)
     (unless (= ret 0) (fileio-say-version ret ret-size))
     (when (>= *iop-fileio-version* 2200) (setq *fio-reply* (ee-addr (a32 0)))))
    ((>= *iop-fileio-version* 2200) (iop-fileio-2200 fn args ret ret-size))
    (t
     (case fn
       (0 (r32 0 (fio-open (+ args (if (>= *iop-fileio-version* 2100) 8 4)))))
       (1 (let ((fd (logand (a32 0) 31))) (setf (aref *fd-used* fd) 0) (r32 0 0)))
       (2 (r32 0 (fio-read (logand (a32 0) 31) (ee-addr (a32 1)) (a32 2))))
       (3 (r32 0 (fio-write (logand (a32 0) 31) (ee-addr (a32 1)) (a32 2))))
       (4 (r32 0 (fio-seek (logand (a32 0) 31) (sext 32 (a32 1)) (a32 2))))
       (12 (r32 0 (fio-getstat (ee-addr (a32 0)) 64 (+ args 4))))
       (t (r32 0 0)))))
  1)

(defun iop-fileio-2200 (fn args ret ret-size)
  "FILEIO's newer protocol (from version 2200: Play!'s FileIoHandler2200). A command starts with three words of
   the EE's (a semaphore, a result pointer and size); the call answers 1 at once, and the command's answer, those
   three words with the command's number, its result and three more, goes to the buffer the initialisation gave,
   then a SIF command #x80000011 (a header alone) tells the EE's library, which signals the semaphore. 0
   open(flags, ., name), 1 close(fd), 2 read(fd, ee buffer, size), 3 write, 4 lseek(fd, offset, whence), 12
   getstat(stat, name): its answer carries the stat buffer's address and the stat, which the EE's library
   copies there. Another command answers -1, said once and counted as a call without HLE -> 1 (answered)"
  (declare (type (unsigned-byte 32) fn args ret ret-size))
  (let* ((reply *fio-reply*)
         (result
           (case fn
             (0 (fio-open (+ args 20)))
             (1 (let ((fd (logand (a32 3) 31))) (setf (aref *fd-used* fd) 0) 0))
             (2 (fio-read (logand (a32 3) 31) (ee-addr (a32 4)) (a32 5)))
             (3 (fio-write (logand (a32 3) 31) (ee-addr (a32 4)) (a32 5)))
             (4 (fio-seek (logand (a32 3) 31) (sext 32 (a32 4)) (a32 5)))
             (12 (fio-getstat (if (= reply 0) 0 (+ reply 24)) 40 (+ args 16)))
             (t (setq *iop-unknown* (+ *iop-unknown* 1))
                (unless (logbitp (logand fn 31) *fio-said*)
                  (setq *fio-said* (logior *fio-said* (ash 1 (logand fn 31))))
                  (say 0 "fileio: command " (udec fn) " has no HLE: it answers -1"))
                -1))))
    (unless (= reply 0)
      (ram-write32 reply (a32 0)) (ram-write32 (+ reply 4) fn) (ram-write32 (+ reply 8) (a32 1))
      (ram-write32 (+ reply 12) (a32 2)) (ram-write32 (+ reply 16) (wrap 32 result))
      (if (= fn 12)
          (ram-write32 (+ reply 20) (a32 3))
          (dotimes (i 3) (ram-write32 (+ reply 20 (* 4 i)) 0))))
    (let ((s *sifq-stage*))
      (setf (aref s 0) 16 (aref s 1) 0 (aref s 2) #x80000011 (aref s 3) 0)
      (sifq-push 4))
    (r32 0 1))
  1)

(defun iop-cdvd (sid fn args args-size ret ret-size)
  "CDVDFSV (Play!'s Iop_Cdvdfsv.cpp): #x592 init, #x593 S-commands, #x595 N-commands (1 read),
   #x596 callbacks (never answered), #x597 search file, #x59A/#x59C disk ready -> 1 to answer"
  (declare (type (unsigned-byte 32) sid fn args args-size ret ret-size))
  (case sid
    (#x80000592 (r32 3 #xFF) 1)
    (#x80000593
     (case fn
       (1 (r32 0 1) (r32 1 0) (r32 2 #x01010000))                      ; read the clock
       (3 (r32 0 *disc-type*))                                         ; disk type
       (4 (r32 0 0))                                                   ; error
       (5 (r32 0 1) (r32 1 0))                                         ; tray
       (#x0C (r32 0 10))                                               ; status: paused
       ((#x16 #x22) (r32 0 1))
       (#x27 (r32 0 1) (r32 1 0) (r32 2 0))
       (t (r32 0 0)))
     1)
    (#x80000595
     (case fn
       (1 (let ((lsn (a32 0)) (count (a32 1)) (dst (ee-addr (a32 2))))
            (when (>= *kern-log* 2) (say 0 "cdvd: read " (udec count) " from " (udec lsn) " to " (hex dst 8)))
            (cd-read lsn count dst)
            (r32 0 0)))
       (4 (r32 0 1))
       (#x0E (r32 0 2))
       (t (r32 0 1)))
     1)
    (#x80000596 0)
    (#x80000597
     (let* ((path (+ args (if (= args-size #x124) #x20 #x24))))
       (if (= (cd-lookup path (cstr-len path 256)) 0)
           (progn (ram-write32 args *iso-file-lba*) (ram-write32 (+ args 4) *iso-file-size*)
                  (when (>= *kern-log* 1) (say 0 "cdvd: search " (text path (cstr-len path 256)) " lsn " (udec *iso-file-lba*)))
                  (r32 0 1))
           (progn (when (>= *kern-log* 1) (say 0 "cdvd: search " (text path (cstr-len path 256)) " not found"))
                  (r32 0 0))))
     1)
    ((#x8000059A #x8000059C) (r32 0 2) 1)
    (t (r32 0 0) 1)))

;;; ---- MCSERV (#x80000400): a formatted, empty card in each port ------------------------------------
;;; Play!'s Iop_McServ.cpp [PLAY]: functions by id (the newer ids #x70-#x7C alike); answers at once.
;;; GetInfo: type 2 (PS2 card), #x2000 free clusters, formatted, -1 for a new card then 0 (the
;;; same card). Files: none (TODO: a card on the host, as the PS3's save data).

(declaim (type (unsigned-byte 8) *mc-known*))
(defparameter *mc-known* 0)               ; ports whose card was seen (bits)

(defun iop-mcserv (fn args ret ret-size)
  (declare (type (unsigned-byte 32) fn args ret ret-size))
  (case fn
    ((#xFE #x70) (r32 0 0) (r32 1 #x20A) (r32 2 #x20E))                  ; init: mcserv, mcman versions
    ((#x01 #x78)                                                          ; GetInfo(port, slot, format, free, type, -, buffer)
     (let ((port (logand (a32 1) 1)) (buf (ee-addr (a32 7))))
       (unless (= buf 0)
         (unless (= (a32 5) 0) (ram-write32 buf 2))
         (unless (= (a32 4) 0) (ram-write32 (+ buf 4) #x2000))
         (unless (= (a32 3) 0) (ram-write32 (+ buf #x90) 1)))
       (r32 0 (if (logbitp port *mc-known*) 0 -1))
       (setq *mc-known* (logior *mc-known* (ash 1 port)))))
    ((#x02 #x71 #x0F #x79) (r32 0 -4))                                    ; open, delete: no such file
    ((#x0D #x76) (r32 0 0))                                               ; getdir: no entries
    ((#x05 #x73 #x06 #x74) (r32 0 -5))                                    ; read, write: no file
    (#x15 (r32 0 1))                                                      ; slots
    (#x12 (r32 0 #x2000))                                                 ; free entries
    (t (r32 0 0)))
  1)

;;; ---- PADMAN (#x80000100 #x80000101 #x8000010F #x8000011F) -----------------------------------
;;; Play!'s Iop_PadMan.cpp [PLAY]: the call's first word is the command (#x80000100 or 1 open,
;;; #x80000105 set main mode, #x8000010D close, #x10 init, #x12 version, 8 actuator align); an
;;; open names the EE's pad area, two frames of PADDATA (64 bytes: frame, state, request state,
;;; ok, data[32] at 8, length at 40), PADDATA80 (the same, 128 bytes) or PADDATAEX (data at 0,
;;; mode table #x50, frame #x58, length #x60, modes #x64-#x69, state #x70, ok #x72), told apart
;;; by the #xFF its initial contents carry. At each vertical blank the open pads' frames get the
;;; state "stable" (6), DualShock mode (#x70), and the buttons (data 2-3, active low) and sticks
;;; (data 4-7, #x7F centred) of the platform's pad (HOST-PAD-STATE: the PS3's CELL_PAD digital
;;; bytes, which have the DualShock's bit order, active high).

(declaim (type (simple-array (unsigned-byte 32) (2)) *pad-addr*)
         (type (simple-array (unsigned-byte 8) (2)) *pad-type*))
(defparameter *pad-addr* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *pad-type* (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)) ; 0 STD 1 STD80 2 EX

(defun pad-frame-write (a type frame buttons axes)
  "write a frame of pad data at flat A"
  (declare (type (unsigned-byte 32) a frame buttons axes) (type (unsigned-byte 8) type))
  (let ((d (if (= type 2) a (+ a 8))))
    (if (= type 2)
        (progn (ram-write32 (+ a #x58) frame) (ram-write32 (+ a #x60) 32)
               (ram-write8 (+ a #x70) 6) (ram-write8 (+ a #x71) 0) (ram-write8 (+ a #x72) 1)
               (ram-write8 (+ a #x64) 1) (ram-write8 (+ a #x65) #x70) (ram-write8 (+ a #x68) 4)
               (ram-write8 (+ a #x69) 0) (ram-write16 (+ a #x50) 7))
        (progn (ram-write32 a frame) (ram-write8 (+ a 4) 6) (ram-write8 (+ a 5) 0) (ram-write8 (+ a 6) 1)
               (ram-write32 (+ a 40) 32)))
    (ram-write8 d 0) (ram-write8 (+ d 1) #x70)
    (ram-write8 (+ d 2) (logand (lognot (ldb (byte 8 0) buttons)) #xFF))
    (ram-write8 (+ d 3) (logand (lognot (ldb (byte 8 8) buttons)) #xFF))
    ;; the sticks: right x, right y, left x, left y (host: the same order from the top byte)
    (ram-write8 (+ d 4) (ldb (byte 8 24) axes)) (ram-write8 (+ d 5) (ldb (byte 8 16) axes))
    (ram-write8 (+ d 6) (ldb (byte 8 8) axes)) (ram-write8 (+ d 7) (ldb (byte 8 0) axes)))
  nil)

(defun pad-update (frame)
  "the open pads' areas, at a vertical blank"
  (declare (type (unsigned-byte 32) frame))
  (dotimes (port 2)
    (let ((a (aref *pad-addr* port)))
      (unless (= a 0)
        (let* ((st (host-pad-state port)) (buttons (if (logbitp 32 st) (ldb (byte 16 0) st) 0))
               (axes (if (logbitp 32 st) (host-pad-axes port) #x80808080))
               (type (aref *pad-type* port)) (size (if (= type 0) 64 128)))
          (pad-frame-write a type frame buttons axes)
          (pad-frame-write (+ a size) type (+ frame 1) buttons axes)))))
  nil)

(defun iop-padman (args ret ret-size)
  (declare (type (unsigned-byte 32) args ret ret-size))
  (let ((cmd (a32 0)) (port (logand (a32 1) 1)))
    (case cmd
      ((1 #x80000100)
       (let ((a (ee-addr (a32 4))))
         (setf (aref *pad-addr* port) a
               (aref *pad-type* port) (cond ((and (= (ram-read8 a) #xFF) (= (ram-read8 (+ a #x80)) #xFF)) 2)
                                            ((and (= (ram-read8 (+ a 8)) #xFF) (= (ram-read8 (+ a #x88)) #xFF)) 1)
                                            (t 0)))
         (when (>= *kern-log* 1) (say 0 "pad: open port " (udec port) " area " (hex a 8) " type " (udec (aref *pad-type* port))))
         (pad-update 0)
         (r32 3 1)))
      (#x8000010D (setf (aref *pad-addr* port) 0) (r32 3 1))
      (#x12 (r32 3 #x400))
      (8 (r32 5 1))
      (t (r32 3 1))))
  1)

(defun iop-rpc (sid fn args args-size ret ret-size)
  "server SID's function FN, its data at flat ARGS, its answer to flat RET -> 1 to answer now"
  (declare (type (unsigned-byte 32) sid fn args args-size ret ret-size))
  (cond
    ((= sid #x80000001) (iop-fileio fn args ret ret-size))
    ((= sid #x80000003)                                    ; the IOP heap: 1 alloc(size), 2 free(address),
     (case fn                                              ; sysmem's blocks (iopk.lisp)
       (1 (r32 0 (iop-alloc 0 (a32 0) 0)))
       (2 (r32 0 (iop-free (a32 0))))
       (t (r32 0 0)))
     1)
    ((= sid #x80000006)                                    ; LOADFILE: 0 load module (Play!'s Loadcore)
     (if (= fn #xFF)
         ;; its initialisation answers the module's version, four digits, which the EE's library
         ;; compares with its own: the version of the image an IOP reset loaded; before one, the
         ;; console's own, here "2710", the release of Vib-Ripple's libraries (TODO: the console's;
         ;; Play!'s CLoadcore::Initialize answers "2020" or "2000" by game, else "....")
         (r32 0 (if (= *iop-loadfile-version* 0) #x30313732 (version-word *iop-loadfile-version*)))
         (progn
           (when (= fn 6)                                  ; a module in IOP memory (SifExecModuleBuffer)
             (setq *iop-modules* (+ *iop-modules* 1))
             (let ((r (iop-loadfile-buffer args ret ret-size)))
               (declare (type (signed-byte 32) r))
               (cond ((= r 0) (return-from iop-rpc 0))
                     ((< r 0) (r32 0 r) (r32 1 0) (return-from iop-rpc 1)))))
           (when (= fn 0)
             (setq *iop-modules* (+ *iop-modules* 1))
             (unless (= *iop-last-module* 0)
               (setq *iop-last-module-len* (cstr-len (+ args 8) 96))
               (guest-move *iop-last-module* (+ args 8) *iop-last-module-len*))
             (when (>= *kern-log* 1) (say 0 "iop: load module " (text (+ args 8) (cstr-len (+ args 8) 252))))
             ;; a module of the game's own runs on the IOP; LOADFILE answers when its start returns
             (let ((r (iop-loadfile-lle args ret ret-size)))
               (declare (type (signed-byte 32) r))
               (cond ((= r 0) (return-from iop-rpc 0))
                     ((< r 0) (r32 0 r) (r32 1 0) (return-from iop-rpc 1)))))
           (r32 0 (+ 1 *iop-modules*)) (r32 1 0)))
     1)
    ((and (>= sid #x80000592) (<= sid #x8000059C)) (iop-cdvd sid fn args args-size ret ret-size))
    ((= sid #x80000400) (iop-mcserv fn args ret ret-size))
    ((or (= sid #x80000100) (= sid #x80000101) (= sid #x8000010F) (= sid #x8000011F)) (iop-padman args ret ret-size))
    ;; a server without HLE (a game's own module: Vib-Ripple's ISND.IRX is #x8027): its answer's
    ;; first word 0, what such modules return for done, idle, no error (TODO: their protocols)
    (t (setq *iop-unknown* (+ *iop-unknown* 1))
       (when (>= *kern-log* 2) (say 0 "iop: server " (hex sid 8) " fn " (hex fn 4) " has no HLE"))
       (r32 0 0)
       1)))
