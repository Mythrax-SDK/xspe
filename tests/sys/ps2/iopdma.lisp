;;;; iopdma.lisp - tests of intrman's DMA channel interrupts, sifcmd's command handlers and sifman's SetDmaIntr, run by an IRX.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An IRX made here (irx.lisp) whose start:
;;;;  - registers a handler for SIO2in's channel (code #x2C) and enables it;
;;;;    the codes sifman, sifcmd and intrman hold (#x2A, #x2B, line 3) are
;;;;    refused as taken, #x2E as no code; DisableIntr of SIO2out's before and
;;;;    after enabling it with option #x200;
;;;;  - sets a table of 4 user command handlers, a handler for user command
;;;;    2 and one for system command #x80000019 (MSIFRPC's bind);
;;;;  - sends 16 bytes to the EE with sceSifSetDmaIntr and a function, then
;;;;    with sceSifSetDma: the function runs once, in SIF0's interrupt.
;;;; The test then ends SIO2in's transfer twice: its handler runs in the DMA
;;;; line's interrupt and returns 0, which turns the channel's interrupt off,
;;;; so the second end raises nothing. It sends commands as the EE: two to
;;;; user command 2 and one to #x80000019 reach the module's handlers in
;;;; order, with their hargs; #x8000001A, which no module took, is the HLE's
;;;; answer; command 2 after RemoveCmdHandler is no one's. Last, an IOP image
;;;; on a disc made here: sceCdSC(-9) gives the version its CDVDMAN carries,
;;;; and with an image that has none, -1, said.

(in-package :sys.ps2)

(defun check (label got want)
  (if (equal got want)
      (format t "ok ~A~%" label)
      (error "FAIL ~A: got ~S, want ~S" label got want)))

(defun iop-ram (a) (ram-read32 (+ +iop-flat+ a)))

(defparameter *dma-items*
  `(;; ---- the start
    start
    (addiu 29 29 -32) (sw 31 28 29)
    (addiu 4 0 #x2C) (addiu 5 0 1) (:la 6 dh) (addiu 7 0 #x77) (:call RegisterIntrHandler) (:store 2 r-reg)
    (addiu 4 0 #x2C) (:call EnableIntr) (:store 2 r-en)
    (addiu 4 0 #x2A) (addiu 5 0 1) (:la 6 dh) (addiu 7 0 0) (:call RegisterIntrHandler) (:store 2 r-reg-sif0)
    (addiu 4 0 #x2B) (addiu 5 0 1) (:la 6 dh) (addiu 7 0 0) (:call RegisterIntrHandler) (:store 2 r-reg-sif1)
    (addiu 4 0 3) (addiu 5 0 1) (:la 6 dh) (addiu 7 0 0) (:call RegisterIntrHandler) (:store 2 r-reg-dma)
    (addiu 4 0 #x2E) (addiu 5 0 1) (:la 6 dh) (addiu 7 0 0) (:call RegisterIntrHandler) (:store 2 r-reg-bad)
    (addiu 4 0 #x2D) (:la 5 res1) (:call DisableIntr) (:store 2 r-dis1)
    (addiu 4 0 #x22D) (:call EnableIntr)
    (:call dicr2) (:store 2 dicr2-on)
    (addiu 4 0 #x2D) (:la 5 res2) (:call DisableIntr) (:store 2 r-dis2)
    (:call dicr2) (:store 2 dicr2-off)
    (:la 4 utab) (addiu 5 0 4) (:call SetCmdBuffer)
    (addiu 4 0 2) (:la 5 uh) (addiu 6 0 #x55) (:call AddCmdHandler)
    (:li 4 #x80000019) (:la 5 sh) (addiu 6 0 #x66) (:call AddCmdHandler)
    (:la 4 xfer) (addiu 5 0 1) (:la 6 cb) (addiu 7 0 #x88) (:call SetDmaIntr) (:store 2 r-dmai)
    (:la 4 xfer) (addiu 5 0 1) (:call SetDma)
    (lw 31 28 29) (addiu 29 29 32) (jr 31) (addiu 2 0 2)
    ;; ---- dicr2(): DICR2 as read
    dicr2 (:li 8 #x1F801574) (lw 2 0 8) (jr 31) (sll 0 0 0)
    ;; ---- SIO2in's handler: its argument and context kept, counted; 0 turns its interrupt off
    dh (addiu 29 29 -24) (sw 31 20 29)
    (:store 4 d-arg) (:call QueryIntrContext) (:store 2 d-intr)
    (:load 8 d-count) (addiu 8 8 1) (:store 8 d-count)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (addiu 2 0 0)
    ;; ---- user command 2's handler (packet, harg): the packet's address, harg and payloads (word 4) kept
    uh (:store 4 u-pkt) (:store 5 u-harg) (lw 8 16 4) (sll 0 0 0)
    (:load 9 u-count) (sll 10 9 2) (:la 11 u-pay) (addu 11 11 10) (sw 8 0 11) (addiu 9 9 1) (:store 9 u-count)
    (jr 31) (sll 0 0 0)
    ;; ---- system command #x80000019's
    sh (:store 4 s-pkt) (:store 5 s-harg) (lw 8 16 4) (sll 0 0 0) (:store 8 s-pay) (jr 31) (sll 0 0 0)
    ;; ---- SetDmaIntr's function: its argument and context kept, counted
    cb (addiu 29 29 -24) (sw 31 20 29)
    (:store 4 c-arg) (:call QueryIntrContext) (:store 2 c-intr)
    (:load 8 c-count) (addiu 8 8 1) (:store 8 c-count)
    (lw 31 20 29) (addiu 29 29 24) (jr 31) (sll 0 0 0)
    ;; ---- imports
    (:import "intrman" #x0102 (4 RegisterIntrHandler) (6 EnableIntr) (7 DisableIntr) (23 QueryIntrContext))
    (:import "sifcmd" #x0101 (8 SetCmdBuffer) (10 AddCmdHandler))
    (:import "sifman" #x0101 (7 SetDma) (32 SetDmaIntr))
    ;; ---- data
    utab 0 0 0 0 0 0 0 0
    xfer (:ptr sdata) #x150000 16 0
    sdata (:asciz "to the EE, once!")
    r-reg 0 r-en 0 r-reg-sif0 0 r-reg-sif1 0 r-reg-dma 0 r-reg-bad 0 r-dis1 0 res1 0 r-dis2 0 res2 0
    dicr2-on 0 dicr2-off 0 r-dmai 0
    d-arg 0 d-intr 0 d-count 0
    u-pkt 0 u-harg 0 u-count 0 u-pay 0 0 0 0
    s-pkt 0 s-harg 0 s-pay 0
    c-arg 0 c-intr 0 c-count 0))

(defun send-packet (words)
  "a command packet from the EE (flat #x40000)"
  (dotimes (i 16) (ram-write32 (+ #x40000 (* 4 i)) 0))
  (loop for w in words for i from 0 do (ram-write32 (+ #x40000 (* 4 i)) w))
  (sif-command #x40000))

(defun kcall (lib fn &rest args)
  "library LIB's function FN with ARGS, as a thread's import calls it -> v0"
  (loop for a in args for r from 4 below 8 do (iop-set-gpr r (ldb (byte 32 0) a)))
  (iop-set-gpr 31 #x6FF00)
  (iop-library-call lib fn)
  (iop-gpr 2))

(defun romdir-image (files)
  "an IOP image: RESET, ROMDIR and EXTINFO, then FILES ((name . bytes) ...), each at the next 16-byte step after the
   last, as a ROMDIR lays them"
  (let* ((names (append (list "RESET" "ROMDIR" "EXTINFO") (mapcar #'car files)))
         (dsize (* 16 (+ 1 (length names))))
         (bodies (append (list (make-array 0 :element-type '(unsigned-byte 8)) nil
                               (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
                         (mapcar #'cdr files)))
         (sizes (mapcar (lambda (b) (if b (length b) dsize)) bodies))
         (offs '()) (o 0))
    (dolist (s sizes) (push o offs) (setq o (+ o (* 16 (ceiling s 16)))))
    (setq offs (reverse offs))
    (let ((v (make-array (+ o 16) :element-type '(unsigned-byte 8) :initial-element 0)))
      (loop for name in names for s in sizes for k from 0
            do (dotimes (i (length name)) (setf (aref v (+ (* 16 k) i)) (char-code (char name i))))
               (v32 v (+ (* 16 k) 12) s))
      (loop for b in bodies for at in offs when b do (dotimes (i (length b)) (setf (aref v (+ at i)) (aref b i))))
      v)))

(defun iopdma-main ()
  (stage-reset)
  (iop-cpu-reset)
  (iop-kernel-reset)
  (setq *kern-log* 0 *sifq-head* 0 *sifq-tail* 0)
  (multiple-value-bind (words relocs labels) (irx-assemble *dma-items*)
    (let* ((v (make-irx words #() (* 4 (length words)) relocs "testD" #x0101))
           (id (iop-load-module #x100000 (put-file v #x100000)))
           (base (aref *iop-mod-base* 0)))
      (flet ((adr (l) (+ base (irx-label labels l)))
             (at (l) (iop-ram (+ base (irx-label labels l)))))
        (check "the module loads" id 1)
        (check "at the kernel's start, SIF0's and SIF1's channels enabled in DICR2, DICR's master, the DMA line"
               (list (logand (aref *iop-dma* 61) #xC0400) (logbitp 23 (aref *iop-dma* 29)) (logbitp 3 *iop-imask*))
               (list #xC0400 t t))
        (mem-write 8 #x180010 109) (mem-write 8 #x180011 0)
        (iop-start-module 1 #x180010 1 0 0)
        (iop-run 50000)
        (check "SIO2in's code registered and enabled: 0, 0; its enable in DICR2"
               (list (at 'r-reg) (at 'r-en) (logbitp 20 (aref *iop-dma* 61))) '(0 0 t))
        (check "sifman's, sifcmd's and intrman's taken (KE_FOUND_HANDLER), #x2E no code (KE_ILLEGAL_INTRCODE)"
               (list (at 'r-reg-sif0) (at 'r-reg-sif1) (at 'r-reg-dma) (at 'r-reg-bad))
               (list (wrap 32 -104) (wrap 32 -104) (wrap 32 -104) (wrap 32 -101)))
        (check "DisableIntr of SIO2out's: KE_INTRDISABLE; enabled with #x200 (bits 21 and 12), then 0 and #x22D"
               (list (at 'r-dis1) (at 'res1) (logand (at 'dicr2-on) #x201000) (at 'r-dis2) (at 'res2)
                     (logand (at 'dicr2-off) #x200000))
               (list (wrap 32 -103) (wrap 32 -103) #x201000 0 #x22D 0))
        (check "SetDmaIntr: 1; the bytes at the EE's"
               (list (at 'r-dmai) (coerce (loop for i below 16 collect (code-char (ram-read8 (+ #x150000 i)))) 'string))
               (list 1 "to the EE, once!"))
        (check "its function ran once, in SIF0's interrupt, with its argument; SetDma's had none"
               (list (at 'c-count) (at 'c-arg) (at 'c-intr)) (list 1 #x88 1))
        (check "the module waits for nothing: the IOP idles" *iop-idle* 1)
        ;; SIO2in's transfer ends
        (iop-dma-done 11)
        (check "SIO2in's flag up in DICR2, DICR's master flag" (list (logbitp 28 (aref *iop-dma* 61)) (logbitp 31 (aref *iop-dma* 29)))
               '(t t))
        (iop-run 50000)
        (check "its handler ran in the interrupt with its argument; the flag cleared, its 0 turned the channel off"
               (list (at 'd-count) (at 'd-arg) (at 'd-intr) (logbitp 28 (aref *iop-dma* 61)) (logbitp 20 (aref *iop-dma* 61)))
               (list 1 #x77 1 nil nil))
        (iop-dma-done 11)
        (iop-run 50000)
        (check "a second end raises nothing: the handler not called again" (list (at 'd-count) (logbitp 28 (aref *iop-dma* 61)))
               '(1 nil))
        ;; commands from the EE: (header with the packet's size, its data's address, cid, opt, payload...)
        (let ((tail *sifq-tail*))
          (send-packet (list 20 0 2 0 #xABCD))
          (send-packet (list 20 0 2 0 #xBEEF))
          (send-packet (list 64 0 #x80000019 0 #x1234 #x40000 0 0 #x77))
          (check "packets for modules: nothing to the EE yet, SIF1's flag up" (list (- *sifq-tail* tail) (logbitp 27 (aref *iop-dma* 61)))
                 '(0 t))
          (send-packet (list 64 0 #x8000001A 0 #x1234 #x40000 0 0 #x77))
          (check "#x8000001A, no module's: the HLE's answer" (- *sifq-tail* tail) 1)
          (iop-run 50000)
          (check "user command 2's handler: both packets in order, its harg, the second in sifcmd's next slot"
                 (list (at 'u-count) (at 'u-pay) (iop-ram (+ (adr 'u-pay) 4)) (at 'u-harg) (at 'u-pkt))
                 (list 2 #xABCD #xBEEF #x55 #xA080))
          (check "system command #x80000019's: its payload and harg; no answer from the HLE"
                 (list (at 's-pay) (at 's-harg) (at 's-pkt) (- *sifq-tail* tail)) (list #x1234 #x66 #xA100 1))
          (check "sifcmd's table of user commands in the module: command 2's handler and harg"
                 (list (iop-ram (+ (adr 'utab) 16)) (iop-ram (+ (adr 'utab) 20))) (list (adr 'uh) #x55))
          (setq *iop-in-intr* 0)
          (check "sceSifSetCmdBuffer gives back the table it replaces: the module's, then the new one"
                 (list (kcall 9 8 #x61000 16) (kcall 9 8 (adr 'utab) 4)) (list (adr 'utab) #x61000))
          (kcall 9 11 2)
          (send-packet (list 20 0 2 0 #xCAFE))
          (iop-run 50000)
          (check "after RemoveCmdHandler(2): no one's, the handler not called" (at 'u-count) 2)))))
  ;; sceCdSC(-9): the version of the IOP image's CDVDMAN
  (multiple-value-bind (words relocs) (irx-assemble '(start (jr 31) (addiu 2 0 1)))
    (let ((cdvd (make-irx words #() 8 relocs "cdvd_driver" #x0226))
          (junk (make-array 37 :element-type '(unsigned-byte 8) :initial-element #x5A)))
      (make-iop-disc "/test/dma.iso" (list (cons "IOPRP.IMG" (romdir-image (list (cons "SYSMEM" junk) (cons "CDVDMAN" cdvd))))
                                           (cons "NOCD.IMG" (romdir-image (list (cons "SYSMEM" junk))))))))
  (setq *ldr-buf* (stage-alloc 4096))
  (dotimes (i 13) (ram-write8 (+ #x7F000 i) (char-code (char "/test/dma.iso" i))))
  (check "the disc opens" (disc-open (host-file-open #x7F000 13)) 0)
  (flet ((image (name)
           (dotimes (i (length name)) (ram-write8 (+ #x7F100 i) (char-code (char name i))))
           (image-module-versions #x7F100 (length name))
           *img-cdvdman*))
    (check "an image with CDVDMAN: its .iopmod's version" (image "cdrom0:\\IOP\\IOPRP.IMG;1") #x0226)
    (setq *iop-in-intr* 0)
    (check "sceCdSC(-9): that version" (kcall 17 50 #xFFFFFFF7 #x60000) #x0226)
    (check "an image without: none" (image "cdrom0:\\IOP\\NOCD.IMG;1") 0)
    (check "sceCdSC(-9) then: -1, said" (kcall 17 50 #xFFFFFFF7 #x60000) #xFFFFFFFF))
  nil)

(iopdma-main)
