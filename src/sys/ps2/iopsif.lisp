;;;; iopsif.lisp - the IOP kernel's sifman and sifcmd as HLE: SIF DMA to the EE, commands to it, and RPC servers run by IOP modules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A module serves RPC as ps2sdk's sifcmd describes it [PS2SDK]
;;;; sifrpc-common.h, iop/system/sifcmd: sceSifSetRpcQueue(qd, thread),
;;;; sceSifRegisterRpc(sd, sid, func, buf, cfunc, cbuf, qd), then
;;;; sceSifRpcLoop(qd), or its own loop of sceSifGetNextRequest and
;;;; sceSifExecRequest. The EE's side (iop.lisp's SIF-COMMAND) then binds such
;;;; a server: the answer gives sd and its buffer (IOP addresses), where the
;;;; EE's library sends a call's data with SIF DMA; a call is queued for its
;;;; server and wakes the queue's thread, which runs func(number, buffer,
;;;; size) as a guest function; func's result points at the answer, whose
;;;; receive size goes to the EE's receive buffer, then the call's RPC_END.
;;;; A bind of a server no module has registered yet is answered with no
;;;; server (0), as the IOP answers it, so the EE's library tries again, once
;;;; modules run here (*IOP-LLE-ON*); before, every bind succeeds (iop.lisp).
;;;;
;;;; sifman's sceSifSetDma copies each transfer {src, dest, size, attr} from
;;;; the IOP's memory to the EE's at once (TODO: its timing); sceSifDmaStat
;;;; then says done (-1); the transfer's end is SIF0's channel interrupt,
;;;; whose handler, sifman's, calls the functions sceSifSetDmaIntr gave.
;;;; sifcmd's sceSifSendCmd queues the packet for the EE (its data first, to
;;;; the EE's address). A command the EE sends goes to the handler a module
;;;; set for it (sceSifAddCmdHandler: a system command's, #x80000000 + 0-31,
;;;; in sifcmd's table; a user command's in the module's table that
;;;; sceSifSetCmdBuffer gave, as sifcmd.c keeps them; it returns the table it
;;;; replaces, which a disc's network module copies over its own, though
;;;; ps2sdk's sifcmd.c returns nothing): the packet lands in
;;;; sifcmd's buffer with SIF1's channel interrupt, whose handler, sifcmd's,
;;;; calls the module's with the packet and its harg, one packet an
;;;; interrupt. A command no module took is the HLE's (iop.lisp's
;;;; SIF-COMMAND): sifcmd's and sifrpc's own, and MSIFRPC's while its module
;;;; does not run.

(in-package :sys.ps2)

(defconstant +iop-trap-rpc-return+ #x1010)  ; a server's func returned (IOP-RPC-DONE)
(defconstant +iop-trap-exec-return+ #x1014) ; func of sceSifExecRequest returned
(defconstant +tsw-rpc+ 8)

(declaim (type (unsigned-byte 8) *iop-lle-on*))
(defparameter *iop-lle-on* 0)             ; 1: IOP modules run here

;; servers: sd (IOP), sid, func, buf, the queue's index
(declaim (type (simple-array (unsigned-byte 32) (64)) *srv-sd* *srv-sid* *srv-func* *srv-buf* *srv-q*)
         (type (simple-array (unsigned-byte 32) (32)) *rq-qd* *rq-thread*)
         (type (unsigned-byte 32) *srvs* *rqs*))
(defmacro defsrv (name n) `(defparameter ,name (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)))
(defsrv *srv-sd* 64) (defsrv *srv-sid* 64) (defsrv *srv-func* 64) (defsrv *srv-buf* 64) (defsrv *srv-q* 64)
(defsrv *rq-qd* 32) (defsrv *rq-thread* 32)
(defparameter *srvs* 0)
(defparameter *rqs* 0)

;; calls waiting for their server: the server, the number, the size sent, the EE's receive buffer (flat) and
;; size, and the words of the call packet its RPC_END repeats (+4, +16 ... +28); 0 in *CALL-USED*: free
(declaim (type (simple-array (unsigned-byte 32) (32)) *call-used* *call-srv* *call-fn* *call-size* *call-recv*
               *call-rsize* *call-w1* *call-w4* *call-w5* *call-w6* *call-w7* *call-seq*)
         (type (unsigned-byte 32) *call-seq-next* *iop-cmd-lost*))
(defsrv *call-used* 32) (defsrv *call-srv* 32) (defsrv *call-fn* 32) (defsrv *call-size* 32) (defsrv *call-recv* 32)
(defsrv *call-rsize* 32) (defsrv *call-w1* 32) (defsrv *call-w4* 32) (defsrv *call-w5* 32) (defsrv *call-w6* 32)
(defsrv *call-w7* 32) (defsrv *call-seq* 32)
(defparameter *call-seq-next* 1)
(defparameter *iop-cmd-lost* 0)           ; commands from the EE for a module's handler, not delivered: the buffer full

;; the command handlers modules set: system commands #x80000000 + 0-31 here; user ones in the module's table
(defconstant +iop-sifc-buf+ #xA000)       ; sifcmd's buffer of packets for modules' handlers: 32 of 128 bytes
(declaim (type (simple-array (unsigned-byte 32) (32)) *sif-sys-func* *sif-sys-harg*)
         (type (simple-array (unsigned-byte 32) (16)) *sifd-func* *sifd-data*)
         (type (unsigned-byte 32) *sif-usr-table* *sif-usr-n* *sifc-head* *sifc-tail* *sifd-n* *sifd-i*
               *sif-said*))
(defsrv *sif-sys-func* 32) (defsrv *sif-sys-harg* 32)
(defparameter *sif-usr-table* 0)          ; sceSifSetCmdBuffer's table of {handler, harg} (IOP), *SIF-USR-N* of them
(defparameter *sif-usr-n* 0)
(defparameter *sifc-head* 0)              ; the packets waiting in +IOP-SIFC-BUF+, by count
(defparameter *sifc-tail* 0)
;; the functions sceSifSetDmaIntr gave, for the end of their transfers (SIF0's interrupt)
(defsrv *sifd-func* 16) (defsrv *sifd-data* 16)
(defparameter *sifd-n* 0)
(defparameter *sifd-i* 0)                 ; the next one sifman's handler calls
(defparameter *sif-said* 0)               ; what was said once: 1 a full buffer, 2 a system table moved, 4 a system
                                          ; command past 31, 8 a user table not set, 16 too many SetDmaIntr

(defun iop-sif-reset ()
  (setq *srvs* 0 *rqs* 0 *call-seq-next* 1 *iop-lle-on* 0 *iop-cmd-lost* 0
        *sif-usr-table* 0 *sif-usr-n* 0 *sifc-head* 0 *sifc-tail* 0 *sifd-n* 0 *sifd-i* 0)
  (dotimes (i 32) (setf (aref *call-used* i) 0 (aref *sif-sys-func* i) 0 (aref *sif-sys-harg* i) 0))
  nil)

(defun iop-server-of-sid (sid)
  "the server registered for SID -> its index, or -1"
  (declare (type (unsigned-byte 32) sid))
  (dotimes (i *srvs* -1) (when (= (aref *srv-sid* i) sid) (return i))))

(defun iop-server-of-sd (sd)
  (declare (type (unsigned-byte 32) sd))
  (dotimes (i *srvs* -1) (when (= (aref *srv-sd* i) sd) (return i))))

;;; ---- the EE's side ---------------------------------------------------------------------------

(defun iop-call-lle (p srv)
  "the EE's call packet at flat P for server SRV: queued, the queue's thread woken"
  (declare (type (unsigned-byte 32) p srv))
  (let ((k 0) (free 32))
    (declare (type (unsigned-byte 32) k free))
    (loop while (< k 32) do (when (= (aref *call-used* k) 0) (setq free k) (return)) (setq k (+ k 1)))
    (if (= free 32)
        (say 0 "iop: more than 32 calls wait for their servers: the call to " (hex (aref *srv-sid* srv) 8)
             " is lost")
        (let ((recv (ram-read32 (+ p 40))))
          (when (>= *kern-log* 2)
            (let ((th (aref *rq-thread* (aref *srv-q* srv))))
              (say 0 "sif: call " (hex (aref *srv-sid* srv) 8) " fn " (hex (ram-read32 (+ p 32)) 4) " to a module's server: "
                   "queue " (udec (aref *srv-q* srv)) ", its thread " (udec th) " status "
                   (udec (if (< th +iop-thr-max+) (aref *ithr-status* th) 0)) " wait "
                   (udec (if (< th +iop-thr-max+) (aref *ithr-wtype* th) 0)))))
          (setf (aref *call-used* free) 1 (aref *call-srv* free) srv (aref *call-fn* free) (ram-read32 (+ p 32))
                (aref *call-size* free) (ram-read32 (+ p 36)) (aref *call-recv* free) (if (= recv 0) 0 (ee-addr recv))
                (aref *call-rsize* free) (ram-read32 (+ p 44)) (aref *call-w1* free) (ram-read32 (+ p 4))
                (aref *call-w4* free) (ram-read32 (+ p 16)) (aref *call-w5* free) (ram-read32 (+ p 20))
                (aref *call-w6* free) (ram-read32 (+ p 24)) (aref *call-w7* free) (ram-read32 (+ p 28))
                (aref *call-seq* free) *call-seq-next*)
          (setq *call-seq-next* (+ *call-seq-next* 1))
          (iop-rpc-wake (aref *srv-q* srv)))))
  nil)

(defun iop-call-next (q)
  "the oldest call waiting for a server of queue Q -> its index, or 32"
  (declare (type (unsigned-byte 32) q))
  (let ((best 32))
    (declare (type (unsigned-byte 32) best))
    (dotimes (k 32)
      (when (and (= (aref *call-used* k) 1) (= (aref *srv-q* (aref *call-srv* k)) q)
                 (or (= best 32) (< (aref *call-seq* k) (aref *call-seq* best))))
        (setq best k)))
    best))

(defun iop-rpc-wake (q)
  "a call for queue Q: its thread, waiting in sceSifRpcLoop, runs the server's func"
  (declare (type (unsigned-byte 32) q))
  (let ((th (aref *rq-thread* q)))
    (when (and (> th 0) (< th +iop-thr-max+) (= (aref *ithr-status* th) +ths-wait+)
               (= (aref *ithr-wtype* th) +tsw-rpc+) (= (aref *ithr-wid* th) q))
      (iop-rpc-start-func th (iop-call-next q) +iop-trap-rpc-return+)
      (iop-ready th 0)
      (setf (aref *ithr-wtype* th) 0)))
  nil)

(defun iop-rpc-start-func (th k ra)
  "thread TH's context set to call call K's func(number, buffer, size), returning to RA; the call is now its"
  (declare (type (unsigned-byte 32) th k ra))
  (let ((b (* th 40)) (srv (aref *call-srv* k)))
    (setf (aref *iop-ctx* (+ b 4)) (aref *call-fn* k) (aref *iop-ctx* (+ b 5)) (aref *srv-buf* srv)
          (aref *iop-ctx* (+ b 6)) (aref *call-size* k) (aref *iop-ctx* (+ b 31)) ra
          (aref *iop-ctx* (+ b 34)) (aref *srv-func* srv)
          (aref *call-used* k) 2 (aref *ithr-evbits* th) k))
  nil)

(defun iop-rpc-answer (k reply)
  "call K answered: the receive size from the IOP's REPLY to the EE's buffer, then its RPC_END; K free"
  (declare (type (unsigned-byte 32) k reply))
  (unless (or (= (aref *call-recv* k) 0) (= (aref *call-rsize* k) 0) (= reply 0))
    (guest-move (aref *call-recv* k) (iop-cstr reply) (aref *call-rsize* k)))
  (let ((s *sifq-stage*))
    (setf (aref s 0) 48 (aref s 1) (aref *call-w1* k) (aref s 2) #x80000008 (aref s 3) 0
          (aref s 4) (aref *call-w4* k) (aref s 5) (aref *call-w5* k) (aref s 6) (aref *call-w6* k)
          (aref s 7) (aref *call-w7* k) (aref s 8) #x8000000A (aref s 9) 0 (aref s 10) 0 (aref s 11) 0)
    (sifq-push 12))
  (setf (aref *call-used* k) 0)
  nil)

(defun iop-rpc-done ()
  "the trap after a server's func in sceSifRpcLoop: answer the call, then the next one, or wait for one"
  (let* ((th *iop-cur*) (k (aref *ithr-evbits* th)) (q (aref *srv-q* (aref *call-srv* k))))
    (declare (type (unsigned-byte 32) th k q))
    (iop-rpc-answer k (iop-gpr 2))
    (iop-rpc-loop q (aref *iop-ctx* (+ (* th 40) 29))))
  nil)

(defun iop-rpc-loop (q sp)
  "the current thread in sceSifRpcLoop on queue Q, its stack SP: the next call's func, or it waits"
  (declare (type (unsigned-byte 32) q sp))
  (let ((th *iop-cur*) (k (iop-call-next q)))
    (declare (type (unsigned-byte 32) th k))
    (iop-set-gpr 29 sp)
    (if (= k 32)
        (progn (iop-thr-save th)
               (setf (aref *iop-ctx* (+ (* th 40) 29)) sp (aref *ithr-status* th) +ths-wait+
                     (aref *ithr-wtype* th) +tsw-rpc+ (aref *ithr-wid* th) q)
               (iop-schedule))
        (progn (iop-thr-save th)
               (setf (aref *iop-ctx* (+ (* th 40) 29)) sp)
               (iop-rpc-start-func th k +iop-trap-rpc-return+)
               (iop-thr-load th))))
  nil)

;;; ---- LOADFILE's loads ------------------------------------------------------------------------

(declaim (type (unsigned-byte 32) *iop-nofile*))
(defparameter *iop-nofile* 0)              ; LOADFILE's loads of a path no device has

(defun iop-loadfile-lle (args ret ret-size)
  "LOADFILE's load (function 0, its arguments at flat ARGS: the path at +8, the arguments' size at +0 and
   them at +260) of a module of the game's: loaded and started on the IOP -> 0, the call answered when its start
   returns (IOP-LOADFILE-DONE); a kernel error, the module not loaded (KE_NOFILE, -203, for a path no device
   has: [PS2SDK] modload.c's open_loadfile); 1, a module the HLE stands for (the console's own, rom0:)"
  (declare (type (unsigned-byte 32) args ret ret-size))
  (let ((path (+ args 8)))
    (declare (type (unsigned-byte 32) path))
    (when (bytes= path "rom0:")
      (return-from iop-loadfile-lle 1))
    (unless (= (cd-lookup path (cstr-len path 252)) 0)
      (setq *iop-nofile* (+ *iop-nofile* 1))
      (when (= *iop-nofile* 1)
        (say 0 "iop: LOADFILE's load of " (text path (cstr-len path 252)) ": the disc has no such file and no other "
             "device is here: KE_NOFILE (-203) (said once, counted)"))
      (return-from iop-loadfile-lle -203))
    (let* ((mark *stage-top*) (size *iso-file-size*) (elf (stage-alloc size)) (r 0))
      (declare (type (signed-byte 32) r) (type (unsigned-byte 32) size elf))
      (cd-read-bytes *iso-file-lba* 0 size elf)
      (setq r (iop-loadfile-start elf size path (cstr-len path 252) (+ args 260) (min (ram-read32 args) 252)
                                  ret ret-size))
      (setq *stage-top* mark)
      r)))

(defun iop-loadfile-buffer (args ret ret-size)
  "LOADFILE's load of a module in IOP memory (function 6: its address at +0, the arguments' size at +4 and them
   at +260), started with argv[0] \"LBbyEE\" as [PS2SDK] loadfile.c starts it -> as IOP-LOADFILE-LLE"
  (declare (type (unsigned-byte 32) args ret ret-size))
  (let* ((at (logand (ram-read32 args) #x1FFFFF)) (elf (iop-flat at)) (mark *stage-top*) (name (stage-alloc 8))
         (r 0))
    (declare (type (signed-byte 32) r) (type (unsigned-byte 32) at elf name))
    (ram-write8 name #x4C) (ram-write8 (+ name 1) #x42) (ram-write8 (+ name 2) #x62)     ; "LBbyEE"
    (ram-write8 (+ name 3) #x79) (ram-write8 (+ name 4) #x45) (ram-write8 (+ name 5) #x45) (ram-write8 (+ name 6) 0)
    (setq r (iop-loadfile-start elf (- #x200000 at) name 6 (+ args 260) (min (ram-read32 (+ args 4)) 252)
                                ret ret-size))
    (setq *stage-top* mark)
    r))

(defun iop-loadfile-start (elf size path path-len argp arg-len ret ret-size)
  "the IRX at flat ELF (SIZE bytes at most) loaded and started on the IOP with argv[0] PATH and the arguments at
   ARGP; LOADFILE's call kept to answer when its start returns -> 0, or a kernel error"
  (declare (type (unsigned-byte 32) elf size path path-len argp arg-len ret ret-size))
  (let ((id 0) (k 32))
    (declare (type (signed-byte 32) id) (type (unsigned-byte 32) k))
    (setq id (iop-load-module elf size))
    (when (< id 0) (return-from iop-loadfile-start id))
    (setq *iop-lle-on* 1)
    (dotimes (j 32) (when (and (= k 32) (= (aref *call-used* j) 0)) (setq k j)))
    (if (or (= k 32) (= *sif-call-packet* 0))
        (say 0 "iop: no room to keep LOADFILE's call for module " (udec id) ": the EE gets no answer")
        (let ((p *sif-call-packet*))
          (setf (aref *call-used* k) 4 (aref *call-srv* k) 0 (aref *call-fn* k) id (aref *call-recv* k) ret
                (aref *call-rsize* k) ret-size (aref *call-w1* k) (ram-read32 (+ p 4))
                (aref *call-w4* k) (ram-read32 (+ p 16)) (aref *call-w5* k) (ram-read32 (+ p 20))
                (aref *call-w6* k) (ram-read32 (+ p 24)) (aref *call-w7* k) (ram-read32 (+ p 28)))))
    (iop-start-module id path path-len argp arg-len)
    0))

(defun iop-loadfile-done (id v)
  "module ID's start returned V: LOADFILE's call that loaded it answered, the id and V"
  (declare (type (unsigned-byte 32) id v))
  (dotimes (k 32)
    (when (and (= (aref *call-used* k) 4) (= (aref *call-fn* k) id))
      (let ((r (aref *call-recv* k)))
        (when (and (/= r 0) (>= (aref *call-rsize* k) 8)) (ram-write32 r id) (ram-write32 (+ r 4) v)))
      (setf (aref *call-rsize* k) 0)
      (iop-rpc-answer k 0)))
  nil)

;;; ---- sifcmd and sifman -----------------------------------------------------------------------

(defun iop-queue-index (qd)
  "the queue at IOP address QD -> its index, or -1"
  (declare (type (unsigned-byte 32) qd))
  (dotimes (i *rqs* -1) (when (= (aref *rq-qd* i) qd) (return i))))

(defmacro iop-sif-say-once (bit &rest items)
  `(when (= (logand *sif-said* ,bit) 0)
     (setq *sif-said* (logior *sif-said* ,bit))
     (say 0 ,@items " (said once)")))

(defun iop-sif-set-handler (cid func harg)
  "sceSifAddCmdHandler: FUNC and HARG for command CID, a system one in sifcmd's table, a user one in the module's"
  (declare (type (unsigned-byte 32) cid func harg))
  (if (= func 0)
      (say 1 "iop: SIF command " (hex cid 8) " has no module's handler now")
      (say 1 "iop: SIF command " (hex cid 8) " goes to a module's handler at " (hex func 8)))
  (cond ((logbitp 31 cid)
         (let ((i (logand cid #x7FFFFFFF)))
           (if (< i 32)
               (setf (aref *sif-sys-func* i) func (aref *sif-sys-harg* i) harg)
               (iop-sif-say-once 4 "iop: a handler for SIF command " (hex cid 8)
                                 ", past sifcmd's 32 system commands: kept nowhere"))))
        ((= *sif-usr-table* 0)
         (iop-sif-say-once 8 "iop: a handler for user SIF command " (hex cid 8)
                           " with no table from sceSifSetCmdBuffer: kept nowhere, as sifcmd never calls it"))
        (t (iop-mem-write32 (+ *sif-usr-table* (* 8 cid)) func) (iop-mem-write32 (+ *sif-usr-table* (* 8 cid) 4) harg)))
  nil)

(defun iop-sif-handler (cid)
  "the handler a module set for SIF command CID -> its address, or 0 (the HLE's)"
  (declare (type (unsigned-byte 32) cid))
  (cond ((logbitp 31 cid) (let ((i (logand cid #x7FFFFFFF))) (if (< i 32) (aref *sif-sys-func* i) 0)))
        ((< cid *sif-usr-n*) (iop-mem32 (+ *sif-usr-table* (* 8 cid))))
        (t 0)))

(defun iop-sif-harg (cid)
  (declare (type (unsigned-byte 32) cid))
  (if (logbitp 31 cid) (aref *sif-sys-harg* (logand cid 31)) (iop-mem32 (+ *sif-usr-table* (* 8 cid) 4))))

(defun iop-sif-to-module (p)
  "the EE's command packet at flat P, for a module's handler: into sifcmd's buffer, with SIF1's transfer done"
  (declare (type (unsigned-byte 32) p))
  (when (>= *kern-log* 2)
    (say 0 "sif: command " (hex (ram-read32 (+ p 8)) 8) " to a module's handler, payload " (hex (ram-read32 (+ p 16)) 8)
         " " (hex (ram-read32 (+ p 20)) 8)))
  (if (>= (wrap 32 (- *sifc-tail* *sifc-head*)) 32)
      (progn (setq *iop-cmd-lost* (+ *iop-cmd-lost* 1))
             (iop-sif-say-once 1 "iop: sifcmd's buffer holds 32 packets the modules' handlers have not taken: SIF "
                               "command packets are lost, counted"))
      (let ((dst (iop-flat (+ +iop-sifc-buf+ (* 128 (logand *sifc-tail* 31)))))
            (n (min 128 (logand (ram-read32 p) #xFF))))
        (guest-move dst p (logand (+ n 3) (lognot 3)))
        (setq *sifc-tail* (wrap 32 (+ *sifc-tail* 1)))
        (iop-dma-done 10)))
  nil)

(defun iop-sifcmd-intr ()
  "sifcmd's handler of SIF1's channel, at its trap ([PS2SDK] sifcmd.c's _sceSifCmdIntrHdlr): the oldest packet for
   a module's handler, which is called with it (in sifcmd's buffer) and its harg; one packet a transfer, so with
   more waiting the channel's flag comes up again. It returns 1"
  (if (= *sifc-head* *sifc-tail*)
      (iop-sifcmd-intr-end)
      (let* ((pkt (+ +iop-sifc-buf+ (* 128 (logand *sifc-head* 31)))) (cid (iop-mem32 (+ pkt 8)))
             (f (iop-sif-handler cid)))
        (declare (type (unsigned-byte 32) pkt cid f))
        (setq *sifc-head* (wrap 32 (+ *sifc-head* 1)))
        (if (= f 0)
            (iop-sifcmd-intr-end)
            (iop-call-guest f pkt (iop-sif-harg cid) 0 +iop-cont-sifcmd+))))
  nil)

(defun iop-sifcmd-intr-end ()
  "sifcmd's handler returns 1, the next packet's transfer done when one waits"
  (unless (= *sifc-head* *sifc-tail*) (iop-dma-done 10))
  (iop-set-gpr 2 1)
  (mips-reset *iop* +iop-trap-return+)
  nil)

(defun iop-sifman-intr ()
  "sifman's handler of SIF0's channel, at its trap ([PS2SDK] sifman.c's sifman_interrupt_handler): the functions
   sceSifSetDmaIntr gave, each called with its data in turn; then it returns 1"
  (if (< *sifd-i* *sifd-n*)
      (let ((k *sifd-i*))
        (setq *sifd-i* (+ k 1))
        (iop-call-guest (aref *sifd-func* k) (aref *sifd-data* k) 0 0 +iop-cont-sifdma+))
      (progn (setq *sifd-n* 0 *sifd-i* 0)
             (iop-set-gpr 2 1)
             (mips-reset *iop* +iop-trap-return+)))
  nil)

(defun iop-sifcmd (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)) (a2 (iop-gpr 6)) (a3 (iop-gpr 7)))
    (declare (type (unsigned-byte 32) a0 a1 a2 a3))
    (case fn
      ((4 5 14) (iop-return 0))                                             ; InitCmd, ExitCmd, InitRpc
      (6 (iop-return (aref *sif-sreg* (logand a0 7))))                      ; GetSreg
      (7 (setf (aref *sif-sreg* (logand a0 7)) a1) (iop-return 0))          ; SetSreg
      ;; SetCmdBuffer(table, size) -> the table it replaces, which a module that sets its own copies over so the
      ;; commands of the modules before it still come
      (8 (say 1 "iop: sifcmd's table of user commands now at " (hex a0 8) ", " (udec a1) " of them")
         (let ((old *sif-usr-table*))
           (setq *sif-usr-table* a0 *sif-usr-n* a1)
           (iop-return old)))
      (9 (iop-sif-say-once 2 "iop: a module moves sifcmd's table of system commands to its own (SetSysCmdBuffer): "
                           "the kit keeps its own")
         (iop-return 0))
      (10 (iop-sif-set-handler a0 a1 a2) (iop-return 0))                    ; AddCmdHandler(cid, func, harg)
      (11 (iop-sif-set-handler a0 0 0) (iop-return 0))                      ; RemoveCmdHandler(cid)
      ((12 13) (let ((size (iop-mem32 (+ (iop-gpr 29) 20))) (dst (iop-mem32 (+ (iop-gpr 29) 16))))   ; SendCmd(cid, pkt,
                 ;; psize, src, dest, size): the data first, then the packet with its cid
                 (unless (or (= size 0) (= dst 0) (= (ee-addr dst) 0))
                   (guest-move (ee-addr dst) (iop-cstr a3) size))
                 (let ((s *sifq-stage*) (n (min 16 (ash (+ (logand a2 #xFF) 3) -2))))
                   (dotimes (w n) (setf (aref s w) (iop-mem32 (+ a1 (* 4 w)))))
                   (setf (aref s 0) (logior (logand a2 #xFF) (ash size 8)) (aref s 1) dst (aref s 2) a0)
                   (sifq-push n))
                 (iop-return 1)))
      (17 (let ((qi (iop-queue-index (iop-mem32 (+ (iop-gpr 29) 24)))) (sd a0))   ; RegisterRpc(sd, sid, func,
            (declare (type (signed-byte 32) qi))                                   ; buf, cfunc, cbuf, qd)
            (cond ((< qi 0)
                   (say 0 "iop: sceSifRegisterRpc of " (hex a1 8) " with a queue never set: no server")
                   (iop-return 0))
                  ((>= *srvs* 64) (say 0 "iop: more than 64 RPC servers: " (hex a1 8) " is not one") (iop-return 0))
                  (t (let ((i *srvs*))
                       (setf (aref *srv-sd* i) sd (aref *srv-sid* i) a1 (aref *srv-func* i) a2 (aref *srv-buf* i) a3
                             (aref *srv-q* i) qi)
                       (setq *srvs* (+ i 1))
                       ;; sd's fields: sid, func, buf, cfunc, cbuf, base (the queue)
                       (iop-mem-write32 sd a1) (iop-mem-write32 (+ sd 4) a2) (iop-mem-write32 (+ sd 8) a3)
                       (iop-mem-write32 (+ sd 16) (iop-mem32 (+ (iop-gpr 29) 16)))
                       (iop-mem-write32 (+ sd 20) (iop-mem32 (+ (iop-gpr 29) 20)))
                       (iop-mem-write32 (+ sd 64) (iop-mem32 (+ (iop-gpr 29) 24)))
                       (when (>= *kern-log* 1) (say 0 "iop: RPC server " (hex a1 8) " registered"))
                       (iop-return 0))))))
      (18 (iop-return 0))                                                   ; CheckStatRpc: nothing pending
      (19 (if (>= (iop-queue-index a0) 0)                                   ; SetRpcQueue(qd, thread)
              (progn (setf (aref *rq-thread* (iop-queue-index a0)) a1) (iop-return 0))
              (if (>= *rqs* 32)
                  (progn (say 0 "iop: more than 32 RPC queues") (iop-return 0))
                  (progn (setf (aref *rq-qd* *rqs*) a0 (aref *rq-thread* *rqs*) a1)
                         (iop-mem-write32 a0 a1) (iop-mem-write32 (+ a0 4) 0)
                         (setq *rqs* (+ *rqs* 1)) (iop-return 0)))))
      (20 (let ((qi (iop-queue-index a0)))                                  ; GetNextRequest(qd) -> sd or 0
            (declare (type (signed-byte 32) qi))
            (if (< qi 0)
                (iop-return 0)
                (let ((k (iop-call-next qi)))
                  (if (= k 32)
                      (iop-return 0)
                      (progn (setf (aref *call-used* k) 3)                  ; taken, kept for ExecRequest
                             (iop-mem-write32 (+ (aref *srv-sd* (aref *call-srv* k)) 36) (aref *call-fn* k))
                             (iop-return (aref *srv-sd* (aref *call-srv* k)))))))))
      (21 (let ((srv (iop-server-of-sd a0)) (k 32))                         ; ExecRequest(sd)
            (declare (type (signed-byte 32) srv) (type (unsigned-byte 32) k))
            (dotimes (j 32) (when (and (= (aref *call-used* j) 3) (= (aref *call-srv* j) srv)) (setq k j)))
            (if (or (< srv 0) (= k 32))
                (iop-return 0)
                (let ((th *iop-cur*))
                  ;; func runs in the caller's thread; its return comes to the trap, which answers and
                  ;; returns to the caller (kept in the thread's evmode)
                  (iop-return 0)
                  (iop-thr-save th)
                  (setf (aref *ithr-evmode* th) (iop-gpr 31))
                  (iop-rpc-start-func th k +iop-trap-exec-return+)
                  (iop-thr-load th)))))
      (22 (let ((qi (iop-queue-index a0)))                                  ; RpcLoop(qd): never returns
            (declare (type (signed-byte 32) qi))
            (if (< qi 0)
                (progn (say 0 "iop: sceSifRpcLoop on a queue never set: the thread waits for nothing")
                       (iop-wait +tsw-rpc+ 31 0))
                (iop-rpc-loop qi (iop-gpr 29)))))
      ((24 25) (iop-return 0))                                              ; RemoveRpc, RemoveRpcQueue
      (t (iop-not-there "sifcmd" fn))))
  nil)

(defun iop-exec-returned ()
  "func of sceSifExecRequest returned: the call answered, back to ExecRequest's caller"
  (let* ((th *iop-cur*) (k (aref *ithr-evbits* th)))
    (iop-rpc-answer k (iop-gpr 2))
    (iop-set-gpr 2 0)
    (mips-reset *iop* (aref *ithr-evmode* th)))
  nil)

(defun iop-sifman (fn)
  (declare (type (unsigned-byte 16) fn))
  (let ((a0 (iop-gpr 4)) (a1 (iop-gpr 5)))
    (declare (type (unsigned-byte 32) a0 a1))
    (case fn
      ((4 5) (iop-return 0))                                                ; Dma2Init, Init
      ((7 9 32) (let ((n (if (= fn 9) 1 a1)) (f (iop-gpr 6)))                ; SetDma(dmat, count), SetOneDma,
               (dotimes (i n)                                                ; SetDmaIntr(dmat, count, func, data)
                 (let* ((d (+ a0 (* 16 i))) (src (iop-mem32 d)) (dst (iop-mem32 (+ d 4))) (size (iop-mem32 (+ d 8))))
                   (unless (= (ee-addr dst) 0)
                     (guest-move (ee-addr dst) (iop-cstr src) (min size #x400000)))))
               (when (and (= fn 32) (/= f 0))
                 (if (>= *sifd-n* 16)
                     (iop-sif-say-once 16 "iop: sceSifSetDmaIntr with 16 functions waiting for their transfers' end: "
                                       "the 17th is not called")
                     (setf (aref *sifd-func* *sifd-n*) f (aref *sifd-data* *sifd-n*) (iop-gpr 7)
                           *sifd-n* (+ *sifd-n* 1))))
               ;; the transfers end at once: SIF0's channel interrupt
               (iop-dma-done 9)
               (iop-return 1)))
      (8 (iop-return #xFFFFFFFF))                                           ; DmaStat: done
      ((10 11) (iop-return 0))                                              ; SendSync, IsSending
      (21 (iop-return (aref *sif-sreg* 0)))                                 ; GetMSFlag
      (23 (iop-return +sif-smflg+))                                         ; GetSMFlag
      ((22 24) (iop-return 0))
      (25 (iop-return *sif-mainaddr*))                                      ; GetMainAddr
      (26 (iop-return +sif-cmd-buf+))                                       ; GetSubAddr
      (29 (iop-return 1))                                                   ; CheckInit
      (t (iop-not-there "sifman" fn))))
  nil)
