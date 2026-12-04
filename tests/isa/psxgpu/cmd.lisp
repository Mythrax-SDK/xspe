;;;; cmd.lisp - the PS1 GPU's commands on hand-made cases: transfers, fills, copies, GPUSTAT, GP1.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each case states what [PSXSPX] says the GPU does ("GPU Memory Transfer
;;;; Commands": masking and rounding of fills and copies, wrapping; "GPU
;;;; Status Register"; "GPU Display Control Commands (GP1)") and prints what
;;;; the description did. The texture page's bit 11 and GP1(09h) have the
;;;; values of a console: each case of the gpu/gp0-e1 program of [PS1TESTS],
;;;; whose log has "pass" for it. The golden file (tests/golden/psxgpu_cmd.out) is
;;;; checked against those statements by eye once and by the test since.

(in-package :isa.psxgpu)

(declaim (type gpu *cg*))
(defvar *cg* (make-gpu))

(defun cmds (&rest words)
  (dolist (w words) (gp0-write *cg* w)))

(defun show (what v)
  "WHAT and V (a number or a list of them) in hexadecimal"
  (format t "~A:~{ ~X~}~%" what (if (listp v) v (list v))))

(defun run-cmd ()
  (let ((g *cg*))
    (gpu-reset g)
    (show "reset GPUSTAT (14802000h, plus the ready bits 26 and 28)" (gpu-status g))
    ;; CPU to VRAM: 3 x 2 pixels at (1022, 511): wraps to x 0 and y 0
    (cmds #xA0000000 (logior (ash 511 16) 1022) (logior (ash 2 16) 3)
          #x00020001 #x00040003 #x00060005)
    (show "upload (1022,511) (1023,511) (0,511)" (list (vram-ref g 1022 511) (vram-ref g 1023 511) (vram-ref g 0 511)))
    (show "upload (1022,0) (1023,0) (0,0)" (list (vram-ref g 1022 0) (vram-ref g 1023 0) (vram-ref g 0 0)))
    ;; VRAM to CPU: the same 3 x 2 back, an odd count padded
    (cmds #xC0000000 (logior (ash 511 16) 1022) (logior (ash 2 16) 3))
    (show "GPUSTAT.27 during a download" (bit-at (gpu-status g) 27))
    (show "download" (list (gpu-read g) (gpu-read g) (gpu-read g)))
    (show "GPUSTAT.27 after" (bit-at (gpu-status g) 27))
    ;; fill: x AND 3F0h, width rounded up to 16, height AND 1FFh; colour 24 to 15 bits
    (cmds #x02FF8040 (logior (ash 10 16) 37) (logior (ash 2 16) 17))
    (show "fill (32,10) (63,11) (64,10) colour" (list (vram-ref g 32 10) (vram-ref g 63 11) (vram-ref g 64 10)))
    (show "fill (31,10) (32,12)" (list (vram-ref g 31 10) (vram-ref g 32 12)))
    ;; copy with the mask bits: set (E6h bit 0) forces bit 15, check (bit 1) keeps masked pixels
    (cmds #xE6000001 #x80000000 (logior (ash 10 16) 32) (logior (ash 20 16) 100) (logior (ash 1 16) 2))
    (show "copy with mask set (100,20) (101,20)" (list (vram-ref g 100 20) (vram-ref g 101 20)))
    (cmds #xE6000002 #x02000000 (logior (ash 10 16) 32) (logior (ash 1 16) 16)
          #x80000000 (logior (ash 10 16) 32) (logior (ash 20 16) 100) (logior (ash 1 16) 2))
    (show "copy with mask check onto masked pixels: unchanged" (list (vram-ref g 100 20) (vram-ref g 101 20)))
    (cmds #xE6000000)
    (show "GPUSTAT mask bits (11, 12) after E6h 0" (bit-field (gpu-status g) 11 2))
    ;; environment: E1h to GPUSTAT 0-10, E2h-E5h read back through GP1(10h)
    (cmds #xE10006FF #xE20ABCDE #xE3012345 #xE4067890 #xE5123456)
    (show "GPUSTAT 0-10 after E1h 6FFh" (logand (gpu-status g) #x7FF))
    (gp1-write g #x10000002) (show "GP1(10h) 2 texture window" (gpu-read g))
    (gp1-write g #x10000003) (show "GP1(10h) 3 area top left" (gpu-read g))
    (gp1-write g #x10000004) (show "GP1(10h) 4 area bottom right" (gpu-read g))
    (gp1-write g #x10000005) (show "GP1(10h) 5 offset" (gpu-read g))
    (gp1-write g #x10000007) (show "GP1(10h) 7 version" (gpu-read g))
    ;; display: GP1(08h) mode bits to GPUSTAT 16-22 and 14; GP1(03h); GP1(04h)
    (gp1-write g #x08000037)
    (show "GPUSTAT 14-22 after GP1(08h) 37h" (bit-field (gpu-status g) 14 9))
    (show "display 640x480 PAL 24-bit" (list (gpu-display-width g) (gpu-display-height g)
                                             (if (gpu-pal-p g) 1 0) (if (gpu-24bit-p g) 1 0)))
    (gp1-write g #x03000000) (show "display on (GPUSTAT.23 0)" (bit-at (gpu-status g) 23))
    (gp1-write g #x04000002) (show "DMA direction 2: GPUSTAT 29-30, 25 = 28" (list (bit-field (gpu-status g) 29 2) (bit-at (gpu-status g) 25)))
    (gp1-write g #x05000000) (gp1-write g #x05040064)
    (show "display start (100, 256), flips" (list (gpu-disp-x g) (gpu-disp-y g) (gpu-flips g)))
    ;; IRQ1
    (cmds #x1F000000) (show "GPUSTAT.24 after GP0(1Fh)" (bit-at (gpu-status g) 24))
    (gp1-write g #x02000000) (show "after GP1(02h)" (bit-at (gpu-status g) 24))
    ;; the words each command takes
    (show "words of 20h 24h 28h 2Ch 30h 34h 38h 3Ch" (mapcar #'gp0-words '(#x20000000 #x24000000 #x28000000 #x2C000000
                                                                            #x30000000 #x34000000 #x38000000 #x3C000000)))
    (show "words of 40h 48h 50h 58h 60h 64h 68h 70h 7Ch" (mapcar #'gp0-words '(#x40000000 #x48000000 #x50000000 #x58000000
                                                                               #x60000000 #x64000000 #x68000000 #x70000000
                                                                               #x7C000000)))
    ;; a texture page's bit 11 and GP1(09h): GPUSTAT's bits 0-10 and 15 (mask 87FFh) after each
    ;; case of the console's program; a textured quad's page writes bits 0-8 and 15, not 9-10
    (flet ((e1 (v) (cmds (logior #xE1000000 v)))
           (allow (v) (gp1-write g (logior #x09000000 v)))
           (quad (page) (cmds #x2C808080 0 0 (ash 32 16) (logior 255 (ash page 16)) 32 (ash 255 8)
                              (logior 32 (ash 32 16)) (logior 255 (ash 255 8))))
           (e1-bits () (logand (gpu-status g) #x87FF)))
      (allow 0) (e1 0) (show "not allowed, E1h 000h (0)" (e1-bits))
      (allow 0) (e1 #xFFF) (show "not allowed, E1h FFFh (7FF)" (e1-bits))
      (allow 1) (e1 #xFFF) (show "allowed, E1h FFFh (87FF)" (e1-bits))
      (allow 0) (e1 0) (quad #xFFFF) (show "not allowed, E1h 000h, a quad's page FFFFh (1FF)" (e1-bits))
      (allow 1) (e1 0) (quad #xFFFF) (show "allowed, E1h 000h, a quad's page FFFFh (81FF)" (e1-bits))
      (allow 1) (e1 #xFFF) (quad 0) (show "allowed, E1h FFFh, a quad's page 0000h (600)" (e1-bits))
      (allow 0) (e1 #x800) (show "not allowed, E1h 800h: bit 15 (0)" (bit-at (gpu-status g) 15))
      (allow 1) (e1 #x800) (show "allowed, E1h 800h: bit 15 (1)" (bit-at (gpu-status g) 15))
      (allow 0) (show "then not allowed: bit 15 stays (1)" (bit-at (gpu-status g) 15))
      (e1 0) (show "then E1h 000h: bit 15 (0)" (bit-at (gpu-status g) 15))
      (allow 1) (gp1-write g 0) (e1 #x800) (show "allowed, GP1(00h), E1h 800h: still allowed, bit 15 (1)" (bit-at (gpu-status g) 15))
      (allow 0) (e1 0))
    (show "words of 00h 01h 02h 1Fh 80h A0h C0h E1h E7h" (mapcar #'gp0-words '(0 #x01000000 #x02000000 #x1F000000 #x80000000
                                                                               #xA0000000 #xC0000000 #xE1000000 #xE7000000)))
    nil))

(run-cmd)
