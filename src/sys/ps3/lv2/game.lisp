;;;; game.lisp - cellGame (boot check, content paths, PARAM.SFO), the system cache.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The game's PARAM.SFO is the one the loader read from the disc (handed
;;;; over with HLE-SET-GAME-SFO) or else /dev_bdvd/PS3_GAME/PARAM.SFO through
;;;; the host. A boot from a disc is a disc game (category DG): content in
;;;; /dev_bdvd/PS3_GAME, game data in /dev_hdd0/game/<dir>.

(in-package :sys.ps3.lv2)

(defconstant cell_game_ret_ok 0)
(defconstant cell_game_ret_cancel 1)
(defconstant cell_game_ret_none 2)

(defconstant cell_game_error_notfound #x8002CB04)
(defconstant cell_game_error_broken #x8002CB05)
(defconstant cell_game_error_internal #x8002CB06)
(defconstant cell_game_error_param #x8002CB07)
(defconstant cell_game_error_noapp #x8002CB08)
(defconstant cell_game_error_access_error #x8002CB09)
(defconstant cell_game_error_nospace #x8002CB20)
(defconstant cell_game_error_notsupported #x8002CB21)
(defconstant cell_game_error_failure #x8002CB22)
(defconstant cell_game_error_busy #x8002CB23)
(defconstant cell_game_error_in_shutdown #x8002CB24)
(defconstant cell_game_error_invalid_id #x8002CB25)
(defconstant cell_game_error_exist #x8002CB26)
(defconstant cell_game_error_notpatch #x8002CB27)

(defconstant cell_game_gametype_disc 1)
(defconstant cell_game_gametype_hdd 2)
(defconstant cell_game_gametype_gamedata 3)
(defconstant cell_game_path_max 128)
(defconstant cell_game_dirname_size 32)
(defconstant cell_game_sizekb_notcalc -1)

;; the free space every size query reports: 40 GiB less 256 KiB, in KiB
(defconstant game-hdd-free-kb (- (* 40 1024 1024) 256))

(define-guest-struct cell-game-content-size
  (hdd-free-size-kb s32) (size-kb s32) (sys-size-kb s32))

;;; ---- PARAM.SFO ---------------------------------------------------------------------
;;;; Little-endian: a 20-byte header ("\0PSF", version, key table offset,
;;;; data table offset, entry count) and 16-byte entries (key offset u16,
;;;; format u16, length u32, maximum length u32, data offset u32).

(defconstant sfo-max-size #x10000)
(defconstant sfo-fmt-int #x0404)

(declaim (type (unsigned-byte 32) *game-sfo* *game-sfo-size*))
(defparameter *game-sfo* 0)        ; guest copy of the game's PARAM.SFO
(defparameter *game-sfo-size* 0)   ; 0: not read yet

(defun sfo-le16 (ea)
  (declare (type (unsigned-byte 32) ea))
  (logior (mem-read 8 ea) (ash (mem-read 8 (+ ea 1)) 8)))

(defun sfo-le32 (ea)
  (declare (type (unsigned-byte 32) ea))
  (logior (sfo-le16 ea) (ash (sfo-le16 (+ ea 2)) 16)))

(defun sfo-valid (sfo size)
  "T when the SIZE bytes at SFO hold a PSF whose tables fit"
  (declare (type (unsigned-byte 32) sfo size))
  (and (>= size 20)
       (= (sfo-le32 sfo) #x46535000)
       (<= (+ 20 (* 16 (sfo-le32 (+ sfo 16)))) size)
       (<= (sfo-le32 (+ sfo 8)) size)
       (<= (sfo-le32 (+ sfo 12)) size)))

(defun sfo-find-key (sfo size key klen)
  "the index of the entry of SFO whose key is the KLEN guest bytes at KEY, or -1"
  (declare (type (unsigned-byte 32) sfo size key klen))
  (if (not (sfo-valid sfo size))
      -1
      (let ((keys (+ sfo (sfo-le32 (+ sfo 8)))) (found -1))
        (declare (type (signed-byte 32) found))
        (dotimes (i (sfo-le32 (+ sfo 16)))
          (let ((k (+ keys (sfo-le16 (+ sfo 20 (* 16 i))))) (same 1))
            (declare (type (unsigned-byte 1) same))
            (when (< found 0)
              (when (> (+ k klen) (+ sfo size)) (setq same 0))
              (dotimes (j klen)
                (when (and (= same 1) (/= (mem-read 8 (+ k j)) (mem-read 8 (+ key j)))) (setq same 0)))
              (when (and (= same 1) (= (mem-read 8 (+ k klen)) 0)) (setq found i)))))
        found)))

;; (sfo-find sfo size "TITLE_ID") -> the entry's index or -1
(defmacro sfo-find (sfo size key)
  (let ((s (gensym "S")))
    `(let ((,s (fs-scratch)))
       (guest-write-literal ,s ,key)
       (sfo-find-key ,sfo ,size ,s ,(length key)))))

(defun sfo-entry (sfo i)
  (declare (type (unsigned-byte 32) sfo i))
  (+ sfo 20 (* 16 i)))

(defun sfo-int (sfo i)
  "the integer of entry I"
  (declare (type (unsigned-byte 32) sfo i))
  (sfo-le32 (+ sfo (sfo-le32 (+ sfo 12)) (sfo-le32 (+ (sfo-entry sfo i) 12)))))

(defun sfo-copy-string (sfo i dst max)
  "copy the string of entry I (or nothing when I < 0) to DST, NUL-terminated,
   truncated to MAX bytes in all"
  (declare (type (unsigned-byte 32) sfo dst max) (type (signed-byte 32) i))
  (when (> max 0)
    (let ((n 0))
      (declare (type (unsigned-byte 32) n))
      (when (>= i 0)
        (let ((src (+ sfo (sfo-le32 (+ sfo 12)) (sfo-le32 (+ (sfo-entry sfo i) 12))))
              (len (sfo-le32 (+ (sfo-entry sfo i) 4))))
          (loop while (and (< n len) (< (+ n 1) max) (/= (mem-read 8 (+ src n)) 0)) do
            (mem-write 8 (+ dst n) (mem-read 8 (+ src n)))
            (setq n (+ n 1)))))
      (mem-write 8 (+ dst n) 0))))

;;; ---- PARAM.SFO writer ------------------------------------------------------------------

(defun sfo-put16 (ea v)
  (declare (type (unsigned-byte 32) ea) (type (unsigned-byte 16) v))
  (mem-write 8 ea (ldb (byte 8 0) v))
  (mem-write 8 (+ ea 1) (ldb (byte 8 8) v)))

(defun sfo-put32 (ea v)
  (declare (type (unsigned-byte 32) ea v))
  (sfo-put16 ea (ldb (byte 16 0) v))
  (sfo-put16 (+ ea 2) (ldb (byte 16 16) v)))

;; (sfo-build dst ("KEY" :int form) ("KEY" :str ea-form max) ...) with the
;; keys in ascending order: write the PSF at DST -> its size (a constant)
(defmacro sfo-build (dst &rest entries)
  (let* ((n (length entries))
         (key-start (+ 20 (* 16 n)))
         (key-bytes (reduce #'+ (mapcar (lambda (e) (1+ (length (first e)))) entries)))
         (data-start (* 4 (ceiling (+ key-start key-bytes) 4)))
         (d (gensym "DST")) (forms nil) (koff 0) (doff 0))
    (loop for e in entries for i from 0 do
      (destructuring-bind (key kind form &optional (max 4)) e
        (let ((ent (+ 20 (* 16 i))) (s (gensym "SRC")) (len (gensym "LEN")))
          (push `(guest-write-literal (+ ,d ,(+ key-start koff)) ,key) forms)
          (push `(sfo-put16 (+ ,d ,ent) ,koff) forms)
          (push `(sfo-put16 (+ ,d ,(+ ent 2)) ,(if (eq kind :int) #x0404 #x0204)) forms)
          (push `(sfo-put32 (+ ,d ,(+ ent 8)) ,max) forms)
          (push `(sfo-put32 (+ ,d ,(+ ent 12)) ,doff) forms)
          (if (eq kind :int)
              (push `(progn (sfo-put32 (+ ,d ,(+ ent 4)) 4)
                            (sfo-put32 (+ ,d ,(+ data-start doff)) ,form))
                    forms)
              (push `(let* ((,s ,form) (,len (guest-strnlen ,s ,(- max 1))))
                       (sfo-put32 (+ ,d ,(+ ent 4)) (+ ,len 1))
                       (guest-fill (+ ,d ,(+ data-start doff)) ,max 0)
                       (guest-copy (+ ,d ,(+ data-start doff)) ,s ,len))
                    forms))
          (incf koff (1+ (length key)))
          (incf doff max))))
    `(let ((,d ,dst))
       (guest-fill ,d ,data-start 0)
       (sfo-put32 ,d #x46535000)
       (sfo-put32 (+ ,d 4) #x101)
       (sfo-put32 (+ ,d 8) ,key-start)
       (sfo-put32 (+ ,d 12) ,data-start)
       (sfo-put32 (+ ,d 16) ,n)
       ,@(reverse forms)
       ,(+ data-start doff))))

;; the platform's or the loader's way in: the game's PARAM.SFO, SIZE bytes
;; at guest EA (copied) -> 1, or 0 when it is not a PSF
(defun hle-set-game-sfo (ea size)
  (declare (type (unsigned-byte 32) ea size))
  (cond ((or (> size sfo-max-size) (not (sfo-valid ea size))) 0)
        (t (when (= *game-sfo* 0) (setq *game-sfo* (hle-alloc sfo-max-size 16)))
           (guest-copy *game-sfo* ea size)
           (setq *game-sfo-size* size)
           1)))

(defun game-read-file-sfo (path len dst max)
  "read the PARAM.SFO at the guest path PATH (LEN bytes) into the buffer DST
   (MAX bytes) -> its size, or 0 when there is no valid one"
  (declare (type (unsigned-byte 32) path len dst max))
  (let ((h (host-fs-open path len 0)))
    (if (< h 0)
        0
        (let* ((size (host-fs-size h))
               (n (if (and (> size 0) (<= size max)) (host-fs-read h dst size) 0)))
          (host-fs-close h)
          (if (and (> n 0) (sfo-valid dst n)) n 0)))))

(defun game-sfo-ready ()
  "T when the game's PARAM.SFO is known (read from the disc on first use)"
  (when (= *game-sfo-size* 0)
    (let ((s (+ (fs-scratch) #x400)))
      (when (= *game-sfo* 0) (setq *game-sfo* (hle-alloc sfo-max-size 16)))
      (setq *game-sfo-size*
            (game-read-file-sfo s (fs-put-literal s 0 "/dev_bdvd/PS3_GAME/PARAM.SFO") *game-sfo* sfo-max-size))))
  (/= *game-sfo-size* 0))

;;; ---- content permission -------------------------------------------------------------
;;;; BootCheck, DataCheck or PatchCheck opens a check (MODE); ContentPermit
;;;; ends it and hands out the paths. Parameters are read in between.

(defconstant game-mode-none 0)
(defconstant game-mode-disc 1)
(defconstant game-mode-data 2)

(declaim (type (unsigned-byte 32) *game-mode* *game-dir* *game-dir-len* *game-exists*
               *data-sfo* *cur-sfo* *cur-sfo-size* *syscache-mounted*
               *game-can-create* *game-temp* *game-temp-count* *game-init*))
(defparameter *data-sfo* 0)         ; guest buffer: the PARAM.SFO of game data
(defparameter *cur-sfo* 0)          ; the PARAM.SFO of the open check
(defparameter *cur-sfo-size* 0)
(defparameter *game-mode* 0)
(defparameter *syscache-mounted* 0) ; cellSysCacheMount was called
(defparameter *game-dir* 0)         ; guest buffer: the game data directory name
(defparameter *game-dir-len* 0)     ; 0: the disc
(defparameter *game-exists* 0)
(defparameter *game-can-create* 0)  ; the open check is of game data: it may be created
(defparameter *game-temp* 0)        ; cellGameCreateGameData made the temporary directory
(defparameter *game-temp-count* 0)  ; temporary directories made, which names the next
(defparameter *game-init* 0)        ; guest buffer: the CellGameSetInitParams it was given

(defun game-reset ()
  (setq *game-sfo* 0 *game-sfo-size* 0 *game-mode* game-mode-none
        *game-dir* 0 *game-dir-len* 0 *game-exists* 0
        *data-sfo* 0 *cur-sfo* 0 *cur-sfo-size* 0 *syscache-mounted* 0
        *game-can-create* 0 *game-temp* 0 *game-temp-count* 0 *game-init* 0))

(defun game-use-disc-sfo ()
  (setq *cur-sfo* *game-sfo* *cur-sfo-size* *game-sfo-size*
        *game-exists* (if (/= *game-sfo-size* 0) 1 0)))

(defun game-write-size (size kb)
  (declare (type (unsigned-byte 32) size) (type (signed-byte 32) kb))
  (when (/= size 0)
    (guest-set cell-game-content-size hdd-free-size-kb size game-hdd-free-kb)
    (guest-set cell-game-content-size size-kb size (wrap 32 kb))
    (guest-set cell-game-content-size sys-size-kb size 0)))

(defhle "cellGame" "cellGameBootCheck" ((type u32) (attributes u32) (size u32) (dir-name u32))
  (when (or (= type 0) (= attributes 0)) (return-from hle cell_game_error_param))
  (when (/= *game-mode* game-mode-none) (return-from hle cell_game_error_busy))
  ;; TODO: games booted from the HDD (category HG): type HDD and their directory
  (mem-write 32 type cell_game_gametype_disc)
  (mem-write 32 attributes 0)
  (when (/= size 0)
    (game-write-size size cell_game_sizekb_notcalc)
    (guest-set cell-game-content-size sys-size-kb size 4))
  (game-sfo-ready)
  (game-use-disc-sfo)
  ;; the disc is there even when its PARAM.SFO could not be read
  (setq *game-mode* game-mode-disc *game-dir-len* 0 *game-exists* 1)
  cell_ok)

(defhle "cellGame" "cellGamePatchCheck" ((size u32) (reserved u32))
  ;; a disc boot is never a patch
  cell_game_error_notpatch)

(defun game-data-path (dst)
  "write /dev_hdd0/game/<dir> at DST -> its length"
  (declare (type (unsigned-byte 32) dst))
  (let ((n (fs-put-literal dst 0 "/dev_hdd0/game/")))
    (guest-copy (+ dst n) *game-dir* *game-dir-len*)
    (+ n *game-dir-len*)))

(defhle "cellGame" "cellGameDataCheck" ((type u32) (dir-name u32) (size u32))
  (when (or (< type cell_game_gametype_disc) (> type cell_game_gametype_gamedata)
            (and (/= type cell_game_gametype_disc) (= dir-name 0)))
    (return-from hle cell_game_error_param))
  (when (/= *game-mode* game-mode-none) (return-from hle cell_game_error_busy))
  (cond
    ((= type cell_game_gametype_disc)
     (game-sfo-ready)
     (game-use-disc-sfo)
     (setq *game-dir-len* 0))
    (t
     (let ((n (guest-strnlen dir-name cell_game_dirname_size)))
       (when (= *game-dir* 0) (setq *game-dir* (hle-alloc cell_game_dirname_size 16)))
       (guest-copy *game-dir* dir-name n)
       (setq *game-dir-len* n)
       (when (= *data-sfo* 0) (setq *data-sfo* (hle-alloc sfo-max-size 16)))
       (let* ((s (+ (fs-scratch) #x400))
              (len (fs-put-literal s (game-data-path s) "/PARAM.SFO")))
         ;; the game data's own PARAM.SFO is the one the check reads
         (setq *cur-sfo* *data-sfo*
               *cur-sfo-size* (game-read-file-sfo s len *data-sfo* sfo-max-size)
               *game-exists* (if (/= *cur-sfo-size* 0) 1 0))))))
  (setq *game-mode* game-mode-data
        *game-can-create* (if (= type cell_game_gametype_gamedata) 1 0))
  (game-write-size size (if (= *game-exists* 0) 0 cell_game_sizekb_notcalc))
  (if (= *game-exists* 0) cell_game_ret_none cell_ok))

;;; ---- creating game data -------------------------------------------------------------
;;;; After a DataCheck of game data that is not there, cellGameCreateGameData
;;;; makes a temporary directory /dev_hdd0/game/_GDATA_<n> with its USRDIR
;;;; and hands out both paths; the game fills it; cellGameContentPermit
;;;; writes its PARAM.SFO (CATEGORY GD, the TITLE, TITLE_ID and VERSION of
;;;; the init parameters) and renames it to the data's directory, whose
;;;; paths it then hands out. As RPCS3's cellGame.cpp does [RPCS3] (facts
;;;; only); <n> is a count here, so runs stay the same.

(define-guest-struct cell-game-set-init-params
  (title u8 128) (title-id u8 10) (reserved0 u8 2) (version u8 6) (reserved1 u8 66))

(defun game-temp-path (dst)
  "write /dev_hdd0/game/_GDATA_<count, 8 hex digits> at DST -> its length"
  (declare (type (unsigned-byte 32) dst))
  (let ((n (fs-put-literal dst 0 "/dev_hdd0/game/_GDATA_")))
    (dotimes (i 8)
      (let ((d (ldb (byte 4 (* 4 (- 7 i))) *game-temp-count*)))
        (mem-write 8 (+ dst n i) (+ d (if (< d 10) 48 55)))))
    (+ n 8)))

(defun game-put-path (dst src len)
  "copy the LEN-byte path at SRC to DST (CELL_GAME_PATH_MAX bytes), NUL-terminated"
  (declare (type (unsigned-byte 32) dst src len))
  (let ((n (min len (- cell_game_path_max 1))))
    (guest-copy dst src n)
    (mem-write 8 (+ dst n) 0)))

(defhle "cellGame" "cellGameCreateGameData" ((init u32) (tmp-content-info-path u32) (tmp-usrdir-path u32))
  (when (= init 0) (return-from hle cell_game_error_param))
  (when (or (= *game-mode* game-mode-none) (= *game-dir-len* 0)) (return-from hle cell_game_error_failure))
  (when (= *game-can-create* 0) (return-from hle cell_game_error_notsupported))
  (when (or (= *game-exists* 1) (= *game-temp* 1)) (return-from hle cell_game_error_exist))
  (setq *game-temp-count* (+ *game-temp-count* 1))
  (let* ((s (+ (fs-scratch) #x800)) (len (game-temp-path s)))
    ;; /dev_hdd0/game, the first 14 bytes, is always there on the console
    (host-fs-mkdir s 14)
    (when (< (host-fs-mkdir s len) 0) (return-from hle cell_game_error_access_error))
    (when (/= tmp-content-info-path 0) (game-put-path tmp-content-info-path s len))
    (let ((m (fs-put-literal s len "/USRDIR")))
      (when (< (host-fs-mkdir s m) 0) (return-from hle cell_game_error_access_error))
      (when (/= tmp-usrdir-path 0) (game-put-path tmp-usrdir-path s m))))
  (when (= *game-init* 0) (setq *game-init* (hle-alloc (guest-sizeof cell-game-set-init-params) 16)))
  (guest-copy *game-init* init (guest-sizeof cell-game-set-init-params))
  (setq *game-temp* 1)
  cell_ok)

(defun game-commit-temp ()
  "write the temporary directory's PARAM.SFO and make it the game data's
   directory -> CELL_OK, or CELL_GAME_ERROR_ACCESS_ERROR (said) when the
   host refuses"
  (let* ((s (+ (fs-scratch) #x800))
         (len (game-temp-path s))
         (cat (+ (fs-scratch) #xC00))
         (size (progn
                 (guest-write-literal cat "GD")
                 (sfo-build *data-sfo*
                   ("CATEGORY" :str cat 4)
                   ("TITLE" :str (+ *game-init* (guest-offset cell-game-set-init-params title)) 128)
                   ("TITLE_ID" :str (+ *game-init* (guest-offset cell-game-set-init-params title-id)) 16)
                   ("VERSION" :str (+ *game-init* (guest-offset cell-game-set-init-params version)) 8))))
         (m (fs-put-literal s len "/PARAM.SFO"))
         (h (host-fs-open s m (logior cell_fs_o_wronly cell_fs_o_creat cell_fs_o_trunc))))
    (when (>= h 0)
      (host-fs-write h *data-sfo* size)
      (host-fs-close h))
    (let* ((d (+ (fs-scratch) #xC00))
           (dlen (game-data-path d))
           (r (host-fs-rename s len d dlen)))
      (cond ((and (>= h 0) (= r 0)) cell_ok)
            (t (lib:say 1 "cellGame: the temporary game data " (text s len) " did not become "
                        (text d dlen) " (host " (dec (if (< h 0) h r)) "): CELL_GAME_ERROR_ACCESS_ERROR")
               cell_game_error_access_error)))))

(defhle "cellGame" "cellGameContentPermit" ((content-info-path u32) (usrdir-path u32))
  (when (or (= content-info-path 0) (= usrdir-path 0)) (return-from hle cell_game_error_param))
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  (let ((exists *game-exists*) (temp *game-temp*))
    (setq *game-mode* game-mode-none *game-exists* 0 *game-temp* 0 *game-can-create* 0)
    (when (= temp 1)
      (let ((err (game-commit-temp)))
        (when (/= err cell_ok) (return-from hle err)))
      (setq exists 1))
    (cond
      ((= exists 0)
       (mem-write 8 content-info-path 0)
       (mem-write 8 usrdir-path 0))
      ((= *game-dir-len* 0)
       (guest-write-literal content-info-path "/dev_bdvd/PS3_GAME")
       (guest-write-literal usrdir-path "/dev_bdvd/PS3_GAME/USRDIR"))
      (t
       (let ((n (game-data-path content-info-path)))
         (mem-write 8 (+ content-info-path n) 0)
         (let ((m (game-data-path usrdir-path)))
           (mem-write 8 (+ usrdir-path (fs-put-literal usrdir-path m "/USRDIR")) 0)))))
    cell_ok))

(defhle "cellGame" "cellGameGetParamInt" ((id s32) (value u32))
  (when (= value 0) (return-from hle cell_game_error_param))
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  (let ((i (case id
             (102 (sfo-find *cur-sfo* *cur-sfo-size* "PARENTAL_LEVEL"))
             (103 (sfo-find *cur-sfo* *cur-sfo-size* "RESOLUTION"))
             (104 (sfo-find *cur-sfo* *cur-sfo-size* "SOUND_FORMAT"))
             (t -2))))
    (declare (type (signed-byte 32) i))
    (cond ((= i -2) cell_game_error_invalid_id)
          ((< i 0) (mem-write 32 value 0) cell_ok)
          (t (mem-write 32 value (sfo-int *cur-sfo* i)) cell_ok))))

(defun game-title-lang (n)
  "the index of the entry TITLE_<n> (two digits), or -1"
  (declare (type (unsigned-byte 32) n))
  (let* ((s (fs-scratch)) (k (fs-put-literal s 0 "TITLE_")))
    (mem-write 8 (+ s k) (+ 48 (floor n 10)))
    (mem-write 8 (+ s k 1) (+ 48 (mod n 10)))
    (sfo-find-key *cur-sfo* *cur-sfo-size* s (+ k 2))))

(defhle "cellGame" "cellGameGetParamString" ((id s32) (buf u32) (bufsize u32))
  (when (or (= buf 0) (= bufsize 0)) (return-from hle cell_game_error_param))
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  (let ((i (cond ((or (= id 0) (= id 1)) (sfo-find *cur-sfo* *cur-sfo-size* "TITLE"))
                 ((and (>= id 2) (<= id 21)) (game-title-lang (- id 2)))
                 ((= id 100) (sfo-find *cur-sfo* *cur-sfo-size* "TITLE_ID"))
                 ((= id 101) (sfo-find *cur-sfo* *cur-sfo-size* "VERSION"))
                 ((= id 105) (sfo-find *cur-sfo* *cur-sfo-size* "PS3_SYSTEM_VER"))
                 ((= id 106) (sfo-find *cur-sfo* *cur-sfo-size* "APP_VER"))
                 (t -2))))
    (declare (type (signed-byte 32) i))
    (cond ((= i -2) cell_game_error_invalid_id)
          (t (sfo-copy-string *cur-sfo* i buf bufsize) cell_ok))))

(defhle "cellGame" "cellGameGetSizeKB" ((size u32))
  (when (= size 0) (return-from hle cell_game_error_param))
  (mem-write 32 size 0)
  (when (= *game-mode* game-mode-none) (return-from hle cell_game_error_failure))
  ;; TODO: the size of the game data directory (the disc has none)
  cell_ok)

(defhle "cellGame" "cellGameGetDiscContentInfoUpdatePath" ((update-path u32))
  (if (= update-path 0) cell_game_error_param cell_ok))

(defhle-todo "cellGame"
  "cellGameDeleteGameData" "cellGameSetParamString"
  "cellGameContentErrorDialog" "cellGameGetLocalWebContentPath"
  "cellGameThemeInstall" "cellGameThemeInstallFromBuffer")

;;; ---- the system cache (cellSysutil) ----------------------------------------------------
;;;; /dev_hdd1 is the game's cache. The first mount of a process reports a
;;;; fresh cache (the game fills it again); later mounts with the same id
;;;; find it in place. TODO: clear the files of the host directory.

(defconstant cell_syscache_ret_ok_cleared 0)
(defconstant cell_syscache_ret_ok_relayed 1)
(defconstant cell_syscache_error_param #x8002BC03)
(defconstant cell_syscache_id_size 32)

(define-guest-struct cell-sys-cache-param
  (cache-id u8 32) (get-cache-path u8 1024) (reserved u32))

(defhle "cellSysutil" "cellSysCacheMount" ((param u32))
  (when (= param 0) (return-from hle cell_syscache_error_param))
  (guest-write-literal (+ param (guest-offset cell-sys-cache-param get-cache-path)) "/dev_hdd1")
  (let ((relayed (and (= *syscache-mounted* 1)
                      (/= (guest-ref cell-sys-cache-param cache-id param) 0))))
    (setq *syscache-mounted* 1)
    (if relayed cell_syscache_ret_ok_relayed cell_syscache_ret_ok_cleared)))

(defhle "cellSysutil" "cellSysCacheClear" ()
  (if (= *syscache-mounted* 0) #x8002BC04 cell_ok))   ; CELL_SYSCACHE_ERROR_NOTMOUNTED
