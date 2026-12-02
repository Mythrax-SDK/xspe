;;;; disc.lisp - PS3 disc images: the region table, disc sector decryption, /dev_bdvd.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A PS3 disc is ISO 9660 (src/lib/iso.lisp). Sectors 0 and 1 hold the
;;;; region table: a big-endian count N of plain regions, then from byte 8
;;;; the boundaries of the 2N-1 regions, which alternate plain, encrypted,
;;;; plain...: region i ends at the sector (u32 at 12 + 4i) - (i mod 2).
;;;; An encrypted sector is AES-128-CBC with the disc key and an IV of the
;;;; sector number (big-endian, in the last four bytes). A Redump image is
;;;; still encrypted (the key comes with it, as a .dkey); a decrypted image
;;;; keeps its region table but carries the encrypted regions in the clear.
;;;; As RPCS3 does, the two are told apart by the leading bytes of
;;;; PS3_GAME/LICDIR/LIC.DAT ("PS3LICDA") and PS3_GAME/USRDIR/EBOOT.BIN
;;;; ("SCE"), which lie in an encrypted region. Facts from RPCS3's
;;;; Loader/ISO.cpp; no code is taken from it.
;;;;
;;;; (iso-open h) reads the image open as host file H; ISO-READ is defined
;;;; again here to decrypt the encrypted sectors.

(in-package :sys.ps3.loader)

(defconstant iso-max-regions 255)

(declaim (type u32 *iso-regions* *iso-key*)
         (type (unsigned-byte 1) *iso-crypt*)
         (type (simple-array u32 (255)) *iso-region-end*))
(defparameter *iso-regions* 0)         ; regions in the table (0: not a PS3 table)
(defparameter *iso-region-end* (make-array 255 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *iso-crypt* 0)           ; 1: encrypted sectors are decrypted on reading
(defparameter *iso-key* 0)             ; the guest address of the disc key

(defun iso-sector-encrypted (s)
  "T when sector S lies in an encrypted region"
  (declare (type u32 s))
  (let ((region 0))
    (declare (type u32 region))
    (loop while (and (< region *iso-regions*) (> s (aref *iso-region-end* region))) do
      (setq region (+ region 1)))
    (and (< region *iso-regions*) (logbitp 0 region))))

(defun iso-read (lba n ea)
  "read N bytes from sector LBA on to EA, decrypting encrypted sectors"
  (declare (type u32 lba n ea))
  (let ((sectors (ceiling n iso-sector)))
    (let ((r (iso-read-raw lba (* sectors iso-sector) ea)))
      (when (< r 0) (return-from iso-read r)))
    (when (= *iso-crypt* 1)
      (aes-set-key *iso-key* 128)
      (dotimes (i sectors)
        (when (iso-sector-encrypted (+ lba i))
          ;; CBC decrypts from the start: only the blocks up to byte N
          (aes-set-iv-sector (+ lba i))
          (aes-cbc-decrypt (+ ea (* i iso-sector))
                           (* 16 (ceiling (min iso-sector (- n (* i iso-sector))) 16))))))
    0))

;;; ---- opening ---------------------------------------------------------------------------------

;; T when the file PATH exists and starts in an encrypted region without
;; the MAGIC bytes in the clear: the image is still encrypted
(defmacro iso-magic-hidden (path magic)
  `(and (= (iso-lookup-literal ,path) 0)
        (iso-sector-encrypted *iso-file-lba*)
        (= (iso-read-raw *iso-file-lba* iso-sector *iso-buf*) 0)
        (not (bytes= *iso-buf* ,magic))))

;; T when the key decrypts PATH's first sector to MAGIC (or PATH is absent)
(defmacro iso-magic-decrypts (path magic)
  `(or (/= (iso-lookup-literal ,path) 0)
       (and (= (iso-read *iso-file-lba* 16 *iso-buf*) 0)
            (bytes= *iso-buf* ,magic))))

(defun iso-read-regions ()
  (let ((n (mem-read 32 *iso-buf*)))
    (setq *iso-regions* 0)
    (when (and (>= n 1) (<= n 127))
      (setq *iso-regions* (- (* 2 n) 1))
      (dotimes (i *iso-regions*)
        (setf (aref *iso-region-end* i)
              (wrap 32 (- (mem-read 32 (+ *iso-buf* 12 (* 4 i))) (mod i 2))))))))

(defun iso-open (h)
  "read the disc image open as host file H -> 0 or an error (LDR-E-NOKEY:
   the image is encrypted and the user gave no disc key)"
  (declare (type s32 h))
  (setq *iso-crypt* 0)
  (iso-attach h)
  (setq *iso-key* (stage-alloc 16))
  (when (< *iso-sectors* 18) (return-from iso-open ldr-e-format))
  (when (< (iso-read-raw 0 4096 *iso-buf*) 0) (return-from iso-open ldr-e-io))
  (iso-read-regions)
  ;; PS3 games open names only the disc's Joliet tree holds
  (setq *iso-joliet-wanted* 1)
  (let ((r (iso-read-volume)))
    (when (< r 0) (return-from iso-open r)))
  (say 1 "iso: " (udec *iso-sectors*) " sectors, " (dec *iso-regions*) " regions, volume "
       (text (+ *iso-buf* 40) (iso-volume-name-length)))
  (when (> *iso-regions* 1)
    (if (or (iso-magic-hidden "PS3_GAME/LICDIR/LIC.DAT" "PS3LICDA")
            (iso-magic-hidden "PS3_GAME/USRDIR/EBOOT.BIN" "SCE"))
        (progn
          (say 1 "iso: the image is encrypted")
          (when (/= (host-disc-key *iso-key*) 0)
            (say 1 "iso: no disc key given (a .dkey for this image is needed)")
            (return-from iso-open ldr-e-nokey))
          (setq *iso-crypt* 1)
          (unless (and (iso-magic-decrypts "PS3_GAME/LICDIR/LIC.DAT" "PS3LICDA")
                       (iso-magic-decrypts "PS3_GAME/USRDIR/EBOOT.BIN" "SCE"))
            (say 1 "iso: the disc key does not decrypt this image")
            (return-from iso-open ldr-e-decrypt))
          (say 1 "iso: decrypting with the disc key"))
        (say 1 "iso: the image is decrypted already")))
  0)

;;; ---- /dev_bdvd ------------------------------------------------------------------------------
;;; The HLE's disc interface (src/sys/ps3/lv2/fs.lisp), over the image the game
;;; booted from, which stays open. Directory reads use staging above its
;;; current top, given back after each lookup.

(defun disc-lookup (path len)
  (declare (type u32 path len))
  (if (< *iso-handle* 0)
      disc-none
      (let ((mark *stage-top*))
        (let ((r (iso-lookup path len)))
          (setq *stage-top* mark)
          (if (< r 0)
              disc-not-found
              (progn (setq *disc-lba* *iso-file-lba* *disc-size* *iso-file-size* *disc-dir* *iso-file-dir*)
                     0))))))

(defun disc-read (lba off n ea)
  "N bytes at byte OFF of the file at sector LBA to EA: partial sectors
   through *ISO-BUF*, whole ones straight to EA"
  (declare (type u32 lba ea) (type u64 off n))
  (let ((done 0))
    (declare (type u64 done))
    (loop while (< done n) do
      (let* ((at (+ off done))
             (sector (+ lba (floor at iso-sector)))
             (in (mod at iso-sector))
             (left (- n done)))
        (if (and (= in 0) (>= left iso-sector))
            (let ((whole (* iso-sector (floor (min left #x100000) iso-sector))))
              (when (< (iso-read sector whole (+ ea done)) 0) (return-from disc-read -1))
              (setq done (+ done whole)))
            (let ((k (min left (- iso-sector in))))
              (when (< (iso-read sector iso-sector *iso-buf*) 0) (return-from disc-read -1))
              (guest-move (+ ea done) (+ *iso-buf* in) k)
              (setq done (+ done k))))))
    done))
