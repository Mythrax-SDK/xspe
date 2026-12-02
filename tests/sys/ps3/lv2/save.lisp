;; cellSaveData over the reference file system and sceNpTrophy: the guest
;; callbacks are played by the test. An HLE function "calls" a callback by
;; leaving the PPU at its entry with LR = its own thunk; the test then does
;; what the callback would and calls the function again (the thunk's trap).

(in-package :sys.ps3.lv2)

(hle-reset)
(ref-fs-reset)
(defparameter *m* #x00500000)
(defparameter *lr* #x6000)

;; callback descriptors: entries #x7100.. (TOC #x9000)
(defparameter *f-list* (+ *m* #x10))
(defparameter *f-stat* (+ *m* #x18))
(defparameter *f-file* (+ *m* #x20))
(defparameter *f-done* (+ *m* #x28))
(loop for opd in (list *f-list* *f-stat* *f-file* *f-done*) for k from 0 do
  (mem-write 32 opd (+ #x7100 (* #x100 k)))
  (mem-write 32 (+ opd 4) #x9000))

(defparameter *set-buf* (+ *m* #x100))
(defparameter *set-list* (+ *m* #x140))
(defparameter *buf* (+ *m* #x1000))        ; the game's list/file buffer
(defparameter *dirname* (+ *m* #x200))
(defparameter *prefix* (+ *m* #x240))
(defparameter *param* (+ *m* #x2000))      ; CellSaveDataSystemFileParam
(defparameter *data* (+ *m* #x3000))
(defparameter *fname* (+ *m* #x300))
(defparameter *fixed* (+ *m* #x4000))      ; a fixed list

(mem-write 32 *set-buf* 4)                 ; dirListMax
(mem-write 32 (+ *set-buf* 4) 8)           ; fileListMax
(mem-write 32 (+ *set-buf* 32) #x800)      ; bufSize
(mem-write 32 (+ *set-buf* 36) *buf*)
(poke-string *dirname* "GTASA0001")
(poke-string *prefix* "GTASA|OTHER")
(mem-write 32 *set-list* 0) (mem-write 32 (+ *set-list* 4) 0) (mem-write 32 (+ *set-list* 8) *prefix*)

(defun in-callback (cpu opd)
  "T when the PPU sits at the entry of the callback OPD"
  (= (ppu-npc cpu) (mem-read 32 opd)))

(defun cb-result (cpu) (aref (ppu-gpr cpu) 3))   ; the CellSaveDataCBResult a callback got
(defun cb-get (cpu) (aref (ppu-gpr cpu) 4))
(defun cb-set (cpu) (aref (ppu-gpr cpu) 5))

(defun cb-return (cpu result &optional (rp (cb-result cpu)))
  "the callback stores RESULT in its CellSaveDataCBResult (at RP) and returns"
  (mem-write 32 rp (ldb (byte 32 0) result))
  (hle-call cpu (hle-module "cellSysutil") (nid-of-thunk cpu)))

(defun nid-of-thunk (cpu)
  "the NID of the cellSysutil function whose thunk LR is"
  (let ((k (floor (- (ppu-lr cpu) *hle-thunk-base*) 8)))
    (hfn-nid (find k (hle-fn-list) :key #'hfn-index))))

(defun start (cpu name &rest args)
  (setf (ppu-lr cpu) *lr*)
  (apply #'call cpu (hle-module "cellSysutil") (compute-nid name) args))

(defconstant savedir "/dev_hdd0/home/00000001/savedata/GTASA0001")

;;; auto load of a save that does not exist: the game says "no data"
(let ((cpu (make-cpu)))
  (start cpu "cellSaveDataAutoLoad2" 0 *dirname* 0 *set-buf* *f-stat* *f-file* 0 #x1234)
  (check "auto load: stat callback" (list (in-callback cpu *f-stat*) (ppu-lr cpu) (aref (ppu-gpr cpu) 2))
         (list t (hle-thunk-address (hle-index "cellSysutil" "cellSaveDataAutoLoad2")) #x9000))
  (check "auto load: new data, userdata"
         (list (mem-read 32 (+ (cb-get cpu) 4)) (peek-string (+ (cb-get cpu) 32) 9)
               (mem-read 32 (+ (cb-result cpu) 16)))
         (list 1 "GTASA0001" #x1234))
  (let ((rp (cb-result cpu)))
    (start cpu "cellSaveDataAutoLoad2" 0 *dirname* 0 *set-buf* *f-stat* *f-file* 0 0)
    (check "busy meanwhile" (r3 cpu) cell_savedata_error_busy)
    (setf (ppu-lr cpu) (hle-thunk-address (hle-index "cellSysutil" "cellSaveDataAutoLoad2")))
    (cb-return cpu -4 rp))                 ; CELL_SAVEDATA_CBRESULT_ERR_NODATA
  (check "auto load: no data" (list (r3 cpu) (ppu-npc cpu)) (list cell_savedata_error_cbresult *lr*)))

;;; auto save: parameters, two files
(let ((cpu (make-cpu)))
  (guest-fill *param* 1552 0)
  (poke-string *param* "Grand Theft Auto")
  (poke-string (+ *param* 128) "Slot 1")
  (poke-string (+ *param* 256) "CJ is home")
  (poke-string (+ *param* 1288) "L1")
  (start cpu "cellSaveDataAutoSave2" 0 *dirname* 0 *set-buf* *f-stat* *f-file* 0 0)
  (check "auto save: stat" (in-callback cpu *f-stat*) t)
  (mem-write 32 (cb-set cpu) *param*)      ; statSet->setParam
  (cb-return cpu 0)
  (check "auto save: file callback" (in-callback cpu *f-file*) t)
  (check "save directory and PARAM.SFO"
         (list (gethash savedir *ref-fs-dirs*) (not (null (ref-fs-get (concatenate 'string savedir "/PARAM.SFO")))))
         '(t t))
  (poke-string *data* "HELLO, WORLD")
  (poke-string *fname* "DATA.BIN")
  (let ((fs (cb-set cpu)))
    (mem-write 32 fs 1) (mem-write 32 (+ fs 8) 1) (mem-write 32 (+ fs 28) *fname*)
    (mem-write 32 (+ fs 32) 0) (mem-write 32 (+ fs 36) 12) (mem-write 32 (+ fs 40) 12)
    (mem-write 32 (+ fs 44) *data*))
  (cb-return cpu 0)
  (check "write" (list (in-callback cpu *f-file*) (mem-read 32 (cb-get cpu))
                       (ref-fs-get (concatenate 'string savedir "/DATA.BIN")))
         (list t 12 "HELLO, WORLD"))
  ;; overwrite the head: WRITE ends the file after it
  (let ((fs (cb-set cpu)))
    (mem-write 32 fs 1) (mem-write 32 (+ fs 8) 1) (mem-write 32 (+ fs 28) *fname*)
    (mem-write 32 (+ fs 32) 0) (mem-write 32 (+ fs 36) 5) (mem-write 32 (+ fs 40) 5)
    (mem-write 32 (+ fs 44) *data*))
  (cb-return cpu 0)
  (check "rewrite" (ref-fs-get (concatenate 'string savedir "/DATA.BIN")) "HELLO")
  (let ((fs (cb-set cpu)))                 ; the icon
    (mem-write 32 fs 1) (mem-write 32 (+ fs 8) 2) (mem-write 32 (+ fs 36) 3) (mem-write 32 (+ fs 40) 3)
    (mem-write 32 (+ fs 44) *data*))
  (cb-return cpu 0)
  (check "icon" (ref-fs-get (concatenate 'string savedir "/ICON0.PNG")) "HEL")
  (cb-return cpu 1)                        ; OK_LAST
  (check "auto save done" (list (r3 cpu) (ppu-npc cpu)) (list cell_ok *lr*)))

;;; list load: the list, the stat of the save, a read
(let ((cpu (make-cpu)))
  (start cpu "cellSaveDataListLoad2" 0 *set-list* *set-buf* *f-list* *f-stat* *f-file* 0 0)
  (check "list callback" (in-callback cpu *f-list*) t)
  (let ((lg (cb-get cpu)))
    (check "list" (list (mem-read 32 lg) (mem-read 32 (+ lg 4)) (mem-read 32 (+ lg 8))
                        (peek-string *buf* 10) (peek-string (+ *buf* 32) 3))
           (list 1 1 *buf* (format nil "GTASA0001~C" (code-char 0)) (format nil "L1~C" (code-char 0)))))
  (guest-fill *fixed* 48 0)
  (poke-string *fixed* "GTASA0001")
  (let ((ls (cb-set cpu)))
    (mem-write 32 ls cell_savedata_focuspos_listhead)
    (mem-write 32 (+ ls 8) 1) (mem-write 32 (+ ls 12) *fixed*) (mem-write 32 (+ ls 16) 0))
  (cb-return cpu 0)
  (check "list load: stat" (in-callback cpu *f-stat*) t)
  (let ((sg (cb-get cpu)))
    (check "stat of the save"
           (list (mem-read 32 (+ sg 4)) (peek-string (+ sg 64) 16) (peek-string (+ sg 192) 6)
                 (peek-string (+ sg 320) 10) (peek-string (+ sg 1352) 2)
                 (mem-read 32 (+ sg 1628)) (mem-read 32 (+ sg 1632)) (sext 32 (mem-read 32 (+ sg 1620))))
           (list 0 "Grand Theft Auto" "Slot 1" "CJ is home" "L1" 2 2 (+ 2 35)))
    ;; the files in name order: DATA.BIN, ICON0.PNG
    (check "file list"
           (list (mem-read 32 *buf*) (mem-read 64 (+ *buf* 8)) (peek-string (+ *buf* 40) 8)
                 (mem-read 32 (+ *buf* 56)) (peek-string (+ *buf* 96) 9))
           (list 1 5 "DATA.BIN" 2 "ICON0.PNG")))
  (cb-return cpu 0)
  (let ((fs (cb-set cpu)))                 ; read 3 bytes at 1
    (mem-write 32 fs 0) (mem-write 32 (+ fs 8) 1) (mem-write 32 (+ fs 28) *fname*)
    (mem-write 32 (+ fs 32) 1) (mem-write 32 (+ fs 36) 3) (mem-write 32 (+ fs 40) 16)
    (mem-write 32 (+ fs 44) (+ *data* #x100)))
  (cb-return cpu 0)
  (check "read" (list (mem-read 32 (cb-get cpu)) (peek-string (+ *data* #x100) 3)) (list 3 "ELL"))
  (let ((fs (cb-set cpu)))                 ; a file that is not there
    (poke-string (+ *fname* #x20) "NONE.BIN")
    (mem-write 32 fs 0) (mem-write 32 (+ fs 8) 1) (mem-write 32 (+ fs 28) (+ *fname* #x20))
    (mem-write 32 (+ fs 36) 3) (mem-write 32 (+ fs 40) 16) (mem-write 32 (+ fs 44) *data*))
  (cb-return cpu 0)
  (check "read a missing file" (list (r3 cpu) (ppu-npc cpu)) (list cell_savedata_error_failure *lr*)))

;;; list save with a new-data entry focused
(let ((cpu (make-cpu)) (nd (+ *m* #x4100)))
  (start cpu "cellSaveDataListSave2" 0 *set-list* *set-buf* *f-list* *f-stat* *f-file* 0 0)
  (poke-string (+ nd #x20) "GTASA0002")
  (mem-write 32 nd 0) (mem-write 32 (+ nd 4) (+ nd #x20)) (mem-write 32 (+ nd 8) 0)
  (let ((ls (cb-set cpu)))
    (mem-write 32 ls cell_savedata_focuspos_newdata)
    (mem-write 32 (+ ls 8) 0) (mem-write 32 (+ ls 16) nd))
  (cb-return cpu 0)
  (check "list save: new data" (list (in-callback cpu *f-stat*) (mem-read 32 (+ (cb-get cpu) 4))
                                     (peek-string (+ (cb-get cpu) 32) 9))
         (list t 1 "GTASA0002"))
  (cb-return cpu 1)
  (check "list save: stopped at stat" (r3 cpu) cell_ok))

;;; list delete
(let ((cpu (make-cpu)))
  (setf (ppu-lr cpu) *lr*)
  (call cpu (hle-module "cellSaveData") (nid "cellSaveDataListDelete") *set-list* *set-buf* *f-list* *f-done* 0 0)
  (check "delete: list" (list (in-callback cpu *f-list*) (mem-read 32 (cb-get cpu))) (list t 1))
  (let ((ls (cb-set cpu)))
    (mem-write 32 ls cell_savedata_focuspos_dirname) (mem-write 32 (+ ls 4) *fixed*)
    (mem-write 32 (+ ls 8) 1) (mem-write 32 (+ ls 12) *fixed*) (mem-write 32 (+ ls 16) 0))
  (mem-write 32 (cb-result cpu) 0)
  (hle-call cpu (hle-module "cellSaveData") (nid "cellSaveDataListDelete"))
  (check "delete: done callback"
         (list (in-callback cpu *f-done*) (mem-read 32 (cb-get cpu)) (peek-string (+ (cb-get cpu) 4) 9)
               (mem-read 32 (+ (cb-get cpu) 36)) (gethash savedir *ref-fs-dirs*)
               (ref-fs-get (concatenate 'string savedir "/DATA.BIN")))
         (list t 0 "GTASA0001" 4 nil nil))   ; 1 + 1 + PARAM.SFO's 2 KiB
  (mem-write 32 (aref (ppu-gpr cpu) 3) 1)
  (hle-call cpu (hle-module "cellSaveData") (nid "cellSaveDataListDelete"))
  (check "delete done" (list (r3 cpu) (ppu-npc cpu)) (list cell_ok *lr*)))

;;; list load with nothing to choose: the user can only cancel
(let ((cpu (make-cpu)))
  (start cpu "cellSaveDataListLoad2" 0 *set-list* *set-buf* *f-list* *f-stat* *f-file* 0 0)
  (check "empty list" (mem-read 32 (cb-get cpu)) 0)
  (let ((ls (cb-set cpu)))
    (mem-write 32 ls cell_savedata_focuspos_listhead) (mem-write 32 (+ ls 8) 0) (mem-write 32 (+ ls 16) 0))
  (cb-return cpu 0)
  (check "cancel" (r3 cpu) cell_cancel)
  (start cpu "cellSaveDataListLoad2" 0 *set-list* *set-buf* *f-list* 0 *f-file* 0 0)
  (check "no stat callback" (r3 cpu) cell_savedata_error_param))

;;; ---- sceNpTrophy -------------------------------------------------------------------------
(let* ((cpu (make-cpu)) (tr (hle-module "sceNpTrophy"))
       (ctx (+ *m* #x5000)) (hnd (+ *m* #x5004)) (cid (+ *m* #x5010)) (sig (+ *m* #x5100))
       (cb (+ *m* #x5300)) (out (+ *m* #x5400))
       (thunk (hle-thunk-address (hle-index "sceNpTrophy" "sceNpTrophyRegisterContext"))))
  (mem-write 32 cb #x7800) (mem-write 32 (+ cb 4) #x9000)
  (call cpu tr (nid "sceNpTrophyCreateContext") ctx cid sig 0)
  (check "context before init" (r3 cpu) sce_np_trophy_error_not_initialized)
  (call cpu tr (nid "sceNpTrophyInit") 0 0 0 0)
  (check "init" (r3 cpu) cell_ok)
  (call cpu tr (nid "sceNpTrophyInit") 0 0 0 0)
  (check "init twice" (r3 cpu) sce_np_trophy_error_already_initialized)
  (guest-fill cid 12 0) (poke-string cid "NPWR00001")
  (guest-fill sig 160 0)
  (call cpu tr (nid "sceNpTrophyCreateContext") ctx cid sig 0)
  (check "bad signature" (r3 cpu) sce_np_trophy_error_invalid_np_comm_id)
  (mem-write 32 sig #xB9DDE13B) (mem-write 16 (+ sig 4) #x100)
  (call cpu tr (nid "sceNpTrophyCreateContext") ctx cid sig 0)
  (check "context" (list (r3 cpu) (mem-read 32 ctx)) (list cell_ok 1))
  (call cpu tr (nid "sceNpTrophyCreateHandle") hnd)
  (check "handle" (list (r3 cpu) (mem-read 32 hnd)) (list cell_ok 1))
  (call cpu tr (nid "sceNpTrophyUnlockTrophy") 1 1 0 out)
  (check "unlock before register" (r3 cpu) sce_np_trophy_error_context_not_registered)
  (call cpu tr (nid "sceNpTrophyGetGameInfo") 1 1 (+ out #x100) 0)
  (check "game info before register" (r3 cpu) sce_np_trophy_error_context_not_registered)
  ;; register: the status callback sees NOT_INSTALLED, SETUP, FINALIZE, COMPLETE
  (setf (ppu-lr cpu) *lr*)
  (call cpu tr (nid "sceNpTrophyRegisterContext") 1 1 cb #xABCD 0)
  (let ((seen nil))
    (loop while (= (ppu-npc cpu) #x7800) do
      (push (aref (ppu-gpr cpu) 4) seen)
      (check "status callback args" (list (aref (ppu-gpr cpu) 3) (aref (ppu-gpr cpu) 7) (ppu-lr cpu))
             (list 1 #xABCD thunk))
      (setf (aref (ppu-gpr cpu) 3) 0)
      (hle-call cpu tr (nid "sceNpTrophyRegisterContext")))
    (check "statuses" (reverse seen) '(1 5 7 8)))
  (check "registered" (list (r3 cpu) (ppu-npc cpu)) (list cell_ok *lr*))
  (call cpu tr (nid "sceNpTrophyGetRequiredDiskSpace") 1 1 out 0)
  (check "disk space" (list (r3 cpu) (mem-read 64 out)) (list cell_ok 0))
  (call cpu tr (nid "sceNpTrophyUnlockTrophy") 1 1 0 out)
  (check "no trophies" (r3 cpu) sce_np_trophy_error_invalid_trophy_id)
  (call cpu tr (nid "sceNpTrophyUnlockTrophy") 2 1 0 out)
  (check "unknown context" (r3 cpu) sce_np_trophy_error_unknown_context)
  ;; game info and unlock state: no trophies, none unlocked
  (guest-fill (+ out #x100) #x500 #xEE)
  (call cpu tr (nid "sceNpTrophyGetGameInfo") 1 1 (+ out #x100) (+ out #x600))
  (check "game info" (list (r3 cpu) (mem-read 32 (+ out #x100)) (mem-read 8 (+ out #x114))
                           (mem-read 8 (+ out #x100 1175)) (mem-read 32 (+ out #x600)) (mem-read 32 (+ out #x610)))
         (list cell_ok 0 0 0 0 0))
  (call cpu tr (nid "sceNpTrophyGetGameInfo") 1 1 0 0)
  (check "game info, nothing to fill" (r3 cpu) sce_np_trophy_error_invalid_argument)
  (guest-fill (+ out #x700) 20 #xEE)
  (call cpu tr (nid "sceNpTrophyGetTrophyUnlockState") 1 1 (+ out #x700) (+ out #x710))
  (check "unlock state" (list (r3 cpu) (mem-read 64 (+ out #x700)) (mem-read 64 (+ out #x708))
                              (mem-read 32 (+ out #x710)))
         (list cell_ok 0 0 0))
  (call cpu tr (nid "sceNpTrophyGetTrophyUnlockState") 1 1 0 (+ out #x710))
  (check "unlock state, no flags" (r3 cpu) sce_np_trophy_error_invalid_argument)
  (call cpu tr (nid "sceNpTrophyGetTrophyUnlockState") 1 3 (+ out #x700) (+ out #x710))
  (check "unlock state, unknown handle" (r3 cpu) sce_np_trophy_error_unknown_handle)
  ;; a game that refuses the installation
  (setf (ppu-lr cpu) *lr*)
  (call cpu tr (nid "sceNpTrophyRegisterContext") 1 1 cb 0 0)
  (setf (aref (ppu-gpr cpu) 3) (ldb (byte 64 0) -1))
  (hle-call cpu tr (nid "sceNpTrophyRegisterContext"))
  (check "aborted" (list (r3 cpu) (ppu-npc cpu)) (list sce_np_trophy_error_processing_aborted *lr*))
  (call cpu tr (nid "sceNpTrophyTerm"))
  (check "term" (r3 cpu) cell_ok))
