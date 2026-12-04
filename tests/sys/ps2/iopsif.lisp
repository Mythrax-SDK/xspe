;;;; iopsif.lisp - tests of the IOP kernel's sifcmd and sifman: an RPC server run by an IRX, called from the EE's side.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An IRX made here (irx.lisp) starts a thread (priority 30) that sets an
;;;; RPC queue, registers server #x12345 (func, its buffer) and loops in
;;;; sceSifRpcLoop; func adds the call's number to each byte of the buffer,
;;;; keeps the size, and returns the buffer. Before the loop it sends 16 bytes
;;;; to the EE with sceSifSetDma and a command #x80000020 with sceSifSendCmd.
;;;; The test is the EE's side, through the packets of iop.lisp's
;;;; SIF-COMMAND:
;;;;  - before and after modules run here, a bind of a server no one registered is
;;;;    answered with none, a bind of #x12345 with its sd and buffer, a bind
;;;;    of FILEIO still by the HLE;
;;;;  - calls sent before the IOP runs (one, then three) are answered in order: each one's
;;;;    data, sent to the buffer as the EE's library does, comes back changed
;;;;    in the EE's receive buffer, with an RPC_END each;
;;;;  - an IOP reset leaves no module, server or thread, and sysmem as it was
;;;;    before the module; a bind of the module's server is then none.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun iop-ram (a) (ram-read32 (+ +iop-flat+ a)))

(defparameter *sif-items*
  `(start
    (addiu 29 29 -24) (sw 31 20 29)
    (:la 4 thS) (:call CreateThread) (addu 4 2 0) (addiu 5 0 0) (:call StartThread)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    ;; the server's thread
    srvmain (addiu 29 29 -40) (sw 31 36 29)
    (:la 4 dmat) (addiu 5 0 1) (:call sceSifSetDma)
    (addiu 4 0 #x20) (lui 8 #x8000) (or 4 4 8) (:la 5 pkt) (addiu 6 0 16) (addiu 7 0 0)
    (sw 0 16 29) (sw 0 20 29) (:call sceSifSendCmd)
    (:call GetThreadId) (:la 4 qd) (addu 5 2 0) (:call sceSifSetRpcQueue)
    (sw 0 16 29) (sw 0 20 29) (:la 8 qd) (sw 8 24 29)
    (:la 4 sd) (:li 5 #x12345) (:la 6 func) (:la 7 rbuf) (:call sceSifRegisterRpc)
    (:la 4 qd) (:call sceSifRpcLoop)
    (lw 31 36 29) (addiu 29 29 40) (jr 31) (sll 0 0 0)
    ;; func(number, buffer, size)
    func (:store 6 lastsize) (addiu 8 0 0)
    floop (beq 8 6 fdone) (sll 0 0 0)
    (addu 9 5 8) (lbu 10 0 9) (sll 0 0 0) (addu 10 10 4) (sb 10 0 9) (addiu 8 8 1) (beq 0 0 floop) (sll 0 0 0)
    fdone (jr 31) (addu 2 5 0)
    (:import "thbase" #x0101 (4 CreateThread) (6 StartThread) (20 GetThreadId))
    (:import "sifman" #x0101 (7 sceSifSetDma))
    (:import "sifcmd" #x0101 (12 sceSifSendCmd) (17 sceSifRegisterRpc) (19 sceSifSetRpcQueue) (22 sceSifRpcLoop))
    thS #x02000000 0 (:ptr srvmain) #x800 30
    dmat (:ptr msg) #x00150000 16 0
    msg (:asciz "sent by sifman!")
    pkt 0 0 0 0
    lastsize 0
    qd 0 0 0 0 0 0
    sd 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0
    rbuf 0 0 0 0 0 0 0 0))

(defun sif-packet (n)
  "the Nth packet queued for the EE from the last (0 the last): its first 12 words"
  (let ((slot (* 16 (logand (wrap 32 (- *sifq-tail* 1 n)) 63))))
    (loop for i below 12 collect (aref *sifq* (+ slot i)))))

(defun ee-bytes (a n) (loop for i below n collect (ram-read8 (+ a i))))

(defun send-packet (words)
  "a command packet from the EE (flat #x40000)"
  (dotimes (i 16) (ram-write32 (+ #x40000 (* 4 i)) 0))
  (loop for w in words for i from 0 do (ram-write32 (+ #x40000 (* 4 i)) w))
  (sif-command #x40000))

(defparameter *free0* 0)                 ; sysmem's free room before the module

(defun iopsif-main ()
  (stage-reset)
  (iop-cpu-reset)
  (iop-kernel-reset)
  (setq *kern-log* 0 *sifq-head* 0 *sifq-tail* 0 *iop-bind-none* 0)
  (setq *free0* (iop-free-sizes 0))
  (multiple-value-bind (words relocs labels) (irx-assemble *sif-items*)
    (let* ((v (make-irx words #() (* 4 (length words)) relocs "testS" #x0101))
           (id (iop-load-module #x100000 (put-file v #x100000)))
           (base (aref *iop-mod-base* 0)))
      (flet ((lab (l) (+ base (irx-label labels l))))
        (check "the module loads" id 1)
        (mem-write 8 #x180010 109) (mem-write 8 #x180011 0)
        (iop-start-module 1 #x180010 1 0 0)
        (iop-run 100000)
        (check "sifman's DMA reached the EE" (coerce (loop for i below 15 collect (code-char (ram-read8 (+ #x150000 i)))) 'string)
               "sent by sifman!")
        (check "sifcmd's command queued: 16 bytes, its cid" (subseq (sif-packet 0) 0 3) '(16 0 #x80000020))
        (check "the server waits in its loop" (list (iop-server-of-sid #x12345) *iop-idle*) '(0 1))
        ;; binds: (header, packet address, rpc id, client, sid)
        (send-packet (list 36 0 #x80000009 0 #x11 #x40000 #x22 #x33 #x998))
        (check "before LOADFILE ran a module, a bind of no one's server: none" (subseq (sif-packet 0) 8 11)
               '(#x80000009 0 0))
        (setq *iop-lle-on* 1)
        (send-packet (list 36 0 #x80000009 0 #x11 #x40000 #x22 #x33 #x999))
        (check "a bind of no one's server: none" (subseq (sif-packet 0) 8 11) '(#x80000009 0 0))
        (check "counted, the first's server kept for the summary" (list *iop-bind-none* *iop-bind-none-sid*) '(2 #x998))
        (send-packet (list 36 0 #x80000009 0 #x11 #x40000 #x22 #x33 #x12345))
        (check "a bind of the module's: its sd and buffer" (subseq (sif-packet 0) 8 11)
               (list #x80000009 (lab 'sd) (lab 'rbuf)))
        (send-packet (list 36 0 #x80000009 0 #x11 #x40000 #x22 #x33 #x80000001))
        (check "a bind of FILEIO: the HLE's" (nth 9 (sif-packet 0)) (logxor #x80000001 #xACACACAC))
        ;; two calls: their data to the buffer (SifSetDma), then the packet (number, size, receive, its size, sd)
        (let ((tail *sifq-tail*))
          (dotimes (i 8) (ram-write8 (+ #x170000 i) (+ i 1)))
          (sif-dma #x170000 (lab 'rbuf) 8 0)
          (send-packet (list 56 0 #x8000000A 0 #x41 #x40000 #x42 #x43 3 8 #x160000 8 0 (lab 'sd)))
          (check "a call to a module's server waits for the IOP" *sifq-tail* tail)
          (iop-run 100000)
          (check "its answer: each byte + 3, size 8" (list (ee-bytes #x160000 8) (iop-ram (lab 'lastsize)))
                 '((4 5 6 7 8 9 10 11) 8))
          (check "its RPC_END: the call's words, cid #x8000000A" (sif-packet 0)
                 (list 48 0 #x80000008 0 #x41 #x40000 #x42 #x43 #x8000000A 0 0 0))
          ;; three at once: the first wakes the server, the other two wait for it
          (dotimes (i 4) (ram-write8 (+ #x170000 i) 10))
          (sif-dma #x170000 (lab 'rbuf) 4 0)
          (send-packet (list 56 0 #x8000000A 0 #x51 #x40000 #x52 #x53 1 4 #x161000 4 0 (lab 'sd)))
          (send-packet (list 56 0 #x8000000A 0 #x61 #x40000 #x62 #x63 2 4 #x162000 4 0 (lab 'sd)))
          (send-packet (list 56 0 #x8000000A 0 #x71 #x40000 #x72 #x73 4 4 #x163000 4 0 (lab 'sd)))
          (iop-run 100000)
          (check "three calls answered in order" (list (ee-bytes #x161000 4) (ee-bytes #x162000 4) (ee-bytes #x163000 4)
                                                       (nth 4 (sif-packet 2)) (nth 4 (sif-packet 1)) (nth 4 (sif-packet 0)))
                 '((11 11 11 11) (13 13 13 13) (17 17 17 17) #x51 #x61 #x71))
          (check "the server waits again" (list *iop-idle* (- *sifq-tail* tail)) '(1 4)))
        ;; an IOP reset (SifIopReset's command, no image): the IOP starts again, empty
        (dotimes (i 16) (ram-write32 (+ #x41000 (* 4 i)) 0))
        (ram-write32 #x41008 #x80000003)
        (iop-reset #x41000)
        (check "after an IOP reset: no module, no server, no thread, sysmem as at the start"
               (list *iop-mods* (iop-server-of-sid #x12345) (aref *ithr-status* 1) (iop-free-sizes 0))
               (list 0 -1 0 *free0*))
        (send-packet (list 36 0 #x80000009 0 #x11 #x40000 #x22 #x33 #x12345))
        (check "and a bind of the module's server: none" (subseq (sif-packet 0) 8 11) '(#x80000009 0 0)))))
  nil)

(iopsif-main)
