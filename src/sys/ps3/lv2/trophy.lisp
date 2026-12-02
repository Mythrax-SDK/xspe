;;;; trophy.lisp - sceNpTrophy: contexts and handles of a game without trophies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; No trophy data is installed or kept. Initialisation, contexts and
;;;; handles behave as on the PS3; registering a context reports the
;;;; installation to the game's status callback (NOT_INSTALLED, then
;;;; PROCESSING_SETUP, _FINALIZE and _COMPLETE, each with 0 of 0 done) and
;;;; succeeds with a set of zero trophies, so unlocking any trophy is
;;;; SCE_NP_TROPHY_ERROR_INVALID_TROPHY_ID. On the PS3 the processing
;;;; statuses come later through cellSysutilCheckCallback; here they are
;;;; called in a row from sceNpTrophyRegisterContext, which re-enters
;;;; itself through its thunk after each call (as savedata.lisp does).

(in-package :sys.ps3.lv2)

(defconstant sce_np_trophy_error_already_initialized #x80022901)
(defconstant sce_np_trophy_error_not_initialized #x80022902)
(defconstant sce_np_trophy_error_not_supported #x80022903)
(defconstant sce_np_trophy_error_context_not_registered #x80022904)
(defconstant sce_np_trophy_error_invalid_argument #x80022906)
(defconstant sce_np_trophy_error_exceeds_max #x80022907)
(defconstant sce_np_trophy_error_unknown_context #x8002290A)
(defconstant sce_np_trophy_error_processing_aborted #x8002290F)
(defconstant sce_np_trophy_error_unknown_handle #x80022911)
(defconstant sce_np_trophy_error_invalid_trophy_id #x80022920)
(defconstant sce_np_trophy_error_invalid_np_comm_id #x80022918)
(defconstant sce_np_trophy_error_busy #x800229FF)   ; SCE_NP_TROPHY_ERROR_UNKNOWN

(defconstant sce_np_trophy_status_not_installed 1)
(defconstant sce_np_trophy_status_processing_setup 5)
(defconstant sce_np_trophy_status_processing_finalize 7)
(defconstant sce_np_trophy_status_processing_complete 8)
(defconstant np-trophy-comm-sign-magic #xB9DDE13B)

(defconstant trophy-max 4)    ; contexts and handles each (ids 1..4)

(declaim (type (simple-array (unsigned-byte 8) (4)) *trophy-context* *trophy-handle*)
         (type (unsigned-byte 32) *trophy-init* *trophy-step* *trophy-reg-context* *trophy-cb*
               *trophy-cb-arg*)
         (type (unsigned-byte 64) *trophy-ret-lr*))
(defparameter *trophy-context* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *trophy-handle* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *trophy-init* 0)
(defparameter *trophy-step* 0)         ; registration: status callbacks made so far (0: none running)
(defparameter *trophy-reg-context* 0)
(defparameter *trophy-cb* 0)
(defparameter *trophy-cb-arg* 0)
(defparameter *trophy-ret-lr* 0)

;; context and handle states: 0 free, 1 created, 2 registered (contexts)
(defun trophy-reset ()
  (setq *trophy-init* 0 *trophy-step* 0)
  (dotimes (i trophy-max)
    (setf (aref *trophy-context* i) 0 (aref *trophy-handle* i) 0)))

(defun trophy-context-ok (id)
  (declare (type (unsigned-byte 32) id))
  (and (>= id 1) (<= id trophy-max) (/= (aref *trophy-context* (- id 1)) 0)))

(defun trophy-handle-ok (id)
  (declare (type (unsigned-byte 32) id))
  (and (>= id 1) (<= id trophy-max) (/= (aref *trophy-handle* (- id 1)) 0)))

(defun trophy-check (context handle)
  "CELL_OK when CONTEXT and HANDLE are known to an initialised library"
  (declare (type (unsigned-byte 32) context handle))
  (cond ((= *trophy-init* 0) sce_np_trophy_error_not_initialized)
        ((not (trophy-context-ok context)) sce_np_trophy_error_unknown_context)
        ((not (trophy-handle-ok handle)) sce_np_trophy_error_unknown_handle)
        (t cell_ok)))

(defhle "sceNpTrophy" "sceNpTrophyInit" ((pool u32) (pool-size u32) (container u32) (options u64))
  (cond ((/= *trophy-init* 0) sce_np_trophy_error_already_initialized)
        ((/= options 0) sce_np_trophy_error_not_supported)
        (t (setq *trophy-init* 1) cell_ok)))

(defhle "sceNpTrophy" "sceNpTrophyTerm" ()
  (if (= *trophy-init* 0)
      sce_np_trophy_error_not_initialized
      (progn (trophy-reset) cell_ok)))

;; COMM-ID: SceNpCommunicationId {char data[9]; char term; u8 num; char dummy};
;; COMM-SIGN: 160 bytes, a magic, version 1.00 and 6 zero bytes in front
(defhle "sceNpTrophy" "sceNpTrophyCreateContext" ((context u32) (comm-id u32) (comm-sign u32) (options u64))
  (cond
    ((= comm-sign 0) sce_np_trophy_error_invalid_argument)
    ((= *trophy-init* 0) sce_np_trophy_error_not_initialized)
    ((or (= context 0) (= comm-id 0)) sce_np_trophy_error_invalid_argument)
    ((> options 1) sce_np_trophy_error_not_supported)
    ((or (> (mem-read 8 (+ comm-id 10)) 99)
         (/= (mem-read 32 comm-sign) np-trophy-comm-sign-magic)
         (/= (mem-read 16 (+ comm-sign 4)) #x100)
         (/= (mem-read 32 (+ comm-sign 6)) 0)
         (/= (mem-read 16 (+ comm-sign 10)) 0))
     sce_np_trophy_error_invalid_np_comm_id)
    (t
     (let ((slot trophy-max))
       (dotimes (i trophy-max)
         (when (and (= slot trophy-max) (= (aref *trophy-context* i) 0)) (setq slot i)))
       (if (= slot trophy-max)
           sce_np_trophy_error_exceeds_max
           (progn (setf (aref *trophy-context* slot) 1)
                  (mem-write 32 context (+ slot 1))
                  cell_ok))))))

(defhle "sceNpTrophy" "sceNpTrophyDestroyContext" ((context u32))
  (cond ((= *trophy-init* 0) sce_np_trophy_error_not_initialized)
        ((not (trophy-context-ok context)) sce_np_trophy_error_unknown_context)
        (t (setf (aref *trophy-context* (- context 1)) 0) cell_ok)))

(defhle "sceNpTrophy" "sceNpTrophyCreateHandle" ((handle u32))
  (cond
    ((= *trophy-init* 0) sce_np_trophy_error_not_initialized)
    ((= handle 0) sce_np_trophy_error_invalid_argument)
    (t
     (let ((slot trophy-max))
       (dotimes (i trophy-max)
         (when (and (= slot trophy-max) (= (aref *trophy-handle* i) 0)) (setq slot i)))
       (if (= slot trophy-max)
           sce_np_trophy_error_exceeds_max
           (progn (setf (aref *trophy-handle* slot) 1)
                  (mem-write 32 handle (+ slot 1))
                  cell_ok))))))

(defhle "sceNpTrophy" "sceNpTrophyDestroyHandle" ((handle u32))
  (cond ((= *trophy-init* 0) sce_np_trophy_error_not_initialized)
        ((not (trophy-handle-ok handle)) sce_np_trophy_error_unknown_handle)
        (t (setf (aref *trophy-handle* (- handle 1)) 0) cell_ok)))

(defhle "sceNpTrophy" "sceNpTrophyAbortHandle" ((handle u32))
  (cond ((= *trophy-init* 0) sce_np_trophy_error_not_initialized)
        ((not (trophy-handle-ok handle)) sce_np_trophy_error_unknown_handle)
        (t cell_ok)))

(defun trophy-status-for (step)
  (declare (type (unsigned-byte 32) step))
  (case step
    (0 sce_np_trophy_status_not_installed)
    (1 sce_np_trophy_status_processing_setup)
    (2 sce_np_trophy_status_processing_finalize)
    (t sce_np_trophy_status_processing_complete)))

(defconstant trophy-steps 4)

;; statusCb(context, status, completed, total, arg) -> s32 (< 0: stop)
(defhle "sceNpTrophy" "sceNpTrophyRegisterContext"
    ((context u32) (handle u32) (status-cb u32) (arg u32) (options u64))
  (:returns void)
  (let ((thunk (hle-thunk-address (hle-index "sceNpTrophy" "sceNpTrophyRegisterContext")))
        (code cell_ok))
    (declare (type (unsigned-byte 32) code))
    (cond
      ((/= *trophy-step* 0)
       (if (/= (ppu-npc cpu) thunk)
           (setq code sce_np_trophy_error_busy)
           ;; a status callback returned
           (cond
             ((< (sext 32 (ldb (byte 32 0) (hle-gpr cpu 3))) 0)
              (setq *trophy-step* 0 code sce_np_trophy_error_processing_aborted))
             ((>= *trophy-step* trophy-steps)
              (setf (aref *trophy-context* (- *trophy-reg-context* 1)) 2)
              (setq *trophy-step* 0 code cell_ok))
             (t
              (let ((s *trophy-step*))
                (setq *trophy-step* (+ s 1))
                (hle-tail-call cpu *trophy-cb* thunk *trophy-reg-context* (trophy-status-for s) 0 0
                               *trophy-cb-arg*)
                (return-from hle nil)))))
       (when (= *trophy-step* 0)
         (setf (ppu-npc cpu) *trophy-ret-lr*)))
      (t
       (setq code (trophy-check context handle))
       (cond
         ((/= code cell_ok) nil)
         ((= status-cb 0) (setq code sce_np_trophy_error_invalid_argument))
         ((> options 1) (setq code sce_np_trophy_error_not_supported))
         (t
          (setq *trophy-step* 1 *trophy-reg-context* context *trophy-cb* status-cb
                *trophy-cb-arg* arg *trophy-ret-lr* (ppu-lr cpu))
          (hle-tail-call cpu status-cb thunk context (trophy-status-for 0) 0 0 arg)
          (return-from hle nil)))))
    (setf (hle-gpr cpu 3) (wrap 64 (sext 32 code)))))

(defhle "sceNpTrophy" "sceNpTrophyGetRequiredDiskSpace"
    ((context u32) (handle u32) (reqspace u32) (options u64))
  (cond ((= reqspace 0) sce_np_trophy_error_invalid_argument)
        ((/= options 0) sce_np_trophy_error_not_supported)
        (t (let ((e (trophy-check context handle)))
             (if (/= e cell_ok)
                 e
                 (progn (mem-write 64 reqspace 0) cell_ok))))))

(defhle "sceNpTrophy" "sceNpTrophyUnlockTrophy" ((context u32) (handle u32) (trophy-id s32) (platinum-id u32))
  (let ((e (trophy-check context handle)))
    (cond ((/= e cell_ok) e)
          ((/= (aref *trophy-context* (- context 1)) 2) sce_np_trophy_error_context_not_registered)
          ;; no trophies: every id is out of range
          (t sce_np_trophy_error_invalid_trophy_id))))

;; SceNpTrophyGameDetails: five counts, title[128], description[1024],
;; reserved[4]; SceNpTrophyGameData: five counts; SceNpTrophyFlagArray:
;; 128 bits (RPCS3's sceNpTrophy.h [RPCS3], facts only)
(defconstant np-trophy-game-details-size (+ 20 128 1024 4))
(defconstant np-trophy-game-data-size 20)
(defconstant np-trophy-flag-array-size 16)

(defhle "sceNpTrophy" "sceNpTrophyGetGameInfo" ((context u32) (handle u32) (details u32) (data u32))
  (let ((e (trophy-check context handle)))
    (cond ((/= e cell_ok) e)
          ((/= (aref *trophy-context* (- context 1)) 2) sce_np_trophy_error_context_not_registered)
          ((and (= details 0) (= data 0)) sce_np_trophy_error_invalid_argument)
          ;; no trophies, none unlocked
          (t (when (/= details 0) (guest-fill details np-trophy-game-details-size 0))
             (when (/= data 0) (guest-fill data np-trophy-game-data-size 0))
             cell_ok))))

(defhle "sceNpTrophy" "sceNpTrophyGetTrophyUnlockState" ((context u32) (handle u32) (flags u32) (count u32))
  (if (or (= flags 0) (= count 0))
      sce_np_trophy_error_invalid_argument
      (let ((e (trophy-check context handle)))
        (cond ((/= e cell_ok) e)
              (t (guest-fill flags np-trophy-flag-array-size 0)
                 (mem-write 32 count 0)
                 cell_ok)))))

(defhle-todo "sceNpTrophy"
  "sceNpTrophyGetGameProgress" "sceNpTrophySetSoundLevel"
  "sceNpTrophyGetGameDetails" "sceNpTrophyGetLatestTrophies"
  "sceNpTrophyGetUserInfo" "sceNpTrophyGetTrophyIcon" "sceNpTrophyGetTrophyDetails"
  "sceNpTrophyGetTrophyInfo" "sceNpTrophyGetGameIcon" "sceNpTrophyNetworkSync")
