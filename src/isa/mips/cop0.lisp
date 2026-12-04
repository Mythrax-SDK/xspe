;;;; cop0.lisp - the R5900's coprocessor 0: moves, ERET, EI/DI, BC0, the TLB instructions, the debug and performance registers, and its exception entry.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [EEUM] (EE Core User's Manual) ch. 4 "Exception Processing" and ch. 5
;;;; "Memory Management", [EECORE] (EE Core Instruction Set Manual) "COP0
;;;; instructions"; PCSX2 [PCSX2] (pcsx2/COP0.cpp, R5900.cpp cpuException at
;;;; commit 2d5faa6) where it settles a detail. Every DEFMIPS here is the
;;;; R5900's only ((:only :r5900)): the R3000A's coprocessor 0 differs
;;;; ([R3000] ch. 6, its own file).
;;;;
;;;; Registers (mips-cop0, 32 bits each, by mfc0 number): 0 Index, 1 Random,
;;;; 2 EntryLo0, 3 EntryLo1, 4 Context, 5 PageMask, 6 Wired, 8 BadVAddr,
;;;; 9 Count, 10 EntryHi, 11 Compare, 12 Status, 13 Cause, 14 EPC, 15 PRId,
;;;; 16 Config, 23 BadPAddr, 24 BPC (the breakpoint control: mfc0 $24 is
;;;; mfbpc), 25 PCCR (the performance counter control: mfc0 $25 is mfps 0),
;;;; 28 TagLo, 29 TagHi, 30 ErrorEPC. The other debug registers and the two
;;;; counters, which have their own move instructions, are in mips-cop0x:
;;;; 1 IAB, 2 IABM, 3 DAB, 4 DABM, 5 DVB, 6 DVBM, 8 PCR0, 9 PCR1. The 48 TLB
;;;; entries are in mips-tlb, four words each: PageMask, EntryHi, EntryLo0,
;;;; EntryLo1 (what TLBWI copies from the registers of those names).
;;;;
;;;; What the machine does, not this file: Count's increment (every CPU
;;;; cycle [EEUM] 4.x) and the Compare interrupt (Cause.IP7), Random's
;;;; decrement, the interrupt lines (Cause.IP2 INTC, IP3 DMAC), CPCOND0 (the
;;;; DMAC's D_STAT/D_PCR, mips-cpcond0), the address translation that uses
;;;; the TLB, and the performance and debug events. The machine calls
;;;; R5900-TAKE-EXCEPTION when the run loop stops on an exception
;;;; (mips-exc), R5900-INTERRUPT-P and R5900-TAKE-INTERRUPT between steps.

(in-package :isa.mips)

;;; ---- Status and Cause fields ([EEUM] 4.x, "Status Register", "Cause Register") ----

(defconstant +st-ie+ #x1)               ; interrupt enable
(defconstant +st-exl+ #x2)              ; exception level
(defconstant +st-erl+ #x4)              ; error level
(defconstant +st-ksu+ #x18)             ; mode: 0 kernel, 1 supervisor, 2 user
(defconstant +st-eie+ #x10000)          ; enable IE
(defconstant +st-edi+ #x20000)          ; EI/DI allowed in every mode
(defconstant +st-bev+ #x400000)         ; bootstrap vectors
(defconstant +st-dev+ #x800000)         ; bootstrap vectors for counter/debug
;; the bits a program can write (IE EXL ERL KSU, IM2 IM3 IM7, EIE EDI CH,
;; BEV DEV, CU0-3); the rest read as written by hardware
(defconstant +st-writable+ #xF0C78C1F)
(defconstant +cause-bd+ #x80000000)     ; the exception is in a delay slot
(defconstant +cause-bd2+ #x40000000)    ; the same, for a level 2 exception
(defconstant +cause-ip7+ #x8000)        ; the Count/Compare interrupt
;; PCCR's bits a program can write: for each counter EXL, K, S, U (bits 1-4
;; and 11-14) and its event (5-9 and 15-19): #x7FFFFFFF written reads
;; #x000FFBFE on a console [PS2AUTOTESTS] (cpu/ee_cop0/performance,
;; "setting pccr"); and CTE (bit 31), which that line does not write
;; ([EEUM] ch. 10, the layout from memory *(unverified)*)
(defconstant +pccr-writable+ #x800FFBFE)

;; kernel mode: KSU = 0, or EXL or ERL set
(defmacro cop0-kernel-p ()
  `(let ((s (reg cop0 12)))
     (or (= (logand s +st-ksu+) 0) (/= (logand s (logior +st-exl+ +st-erl+)) 0))))

;;; ---- moves ([EECORE] MFC0 MTC0) ------------------------------------------------------

;; MFC0: "GPR[rt] <- sign_extend(CPR[0, rd])"
(defmips mfc0 (:only :r5900) (:asm "mfc0" rt rd) (:doc "Move from System Control Coprocessor")
  (set-reg gpr rt (reg32 (reg cop0 rd))))

;; MTC0: "CPR[0, rd] <- GPR[rt]31..0". Read-only registers keep their value
;; (Random, BadVAddr, PRId, BadPAddr and Cause, whose bits the hardware
;; sets); Status keeps its read-only bits; PCCR takes its writable bits
;; (the word is MTPS's with specifier 0); writing Compare clears the timer
;; interrupt (Cause.IP7) [EEUM] "Compare Register".
(defmips mtc0 (:only :r5900) (:asm "mtc0" rt rd) (:doc "Move to System Control Coprocessor")
  (let ((v (wrap 32 (reg gpr rt))) (c (mips-cop0 cpu)))
    (case rd
      ((1 8 13 15 23) nil)
      (12 (setf (aref c 12) (logior (logand v +st-writable+)
                                    (logand (aref c 12) (wrap 32 (lognot +st-writable+))))))
      (11 (setf (aref c 11) v
                (aref c 13) (logand (aref c 13) (wrap 32 (lognot +cause-ip7+)))))
      (25 (setf (aref c 25) (logand v +pccr-writable+)))
      (t (setf (aref c rd) v)))))

;;; ---- debug and performance registers ([EECORE] MFBPC ... MTPC, [EEUM] ch. 10) -------

(defmips mfiab (:only :r5900) (:asm "mfiab" rt) (:doc "Move from Instruction Address Breakpoint")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) 1))))
(defmips mfiabm (:only :r5900) (:asm "mfiabm" rt) (:doc "Move from Instruction Address Breakpoint Mask")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) 2))))
(defmips mfdab (:only :r5900) (:asm "mfdab" rt) (:doc "Move from Data Address Breakpoint")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) 3))))
(defmips mfdabm (:only :r5900) (:asm "mfdabm" rt) (:doc "Move from Data Address Breakpoint Mask")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) 4))))
(defmips mfdvb (:only :r5900) (:asm "mfdvb" rt) (:doc "Move from Data Value Breakpoint")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) 5))))
(defmips mfdvbm (:only :r5900) (:asm "mfdvbm" rt) (:doc "Move from Data Value Breakpoint Mask")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) 6))))
(defmips mtiab (:only :r5900) (:asm "mtiab" rt) (:doc "Move to Instruction Address Breakpoint")
  (setf (aref (mips-cop0x cpu) 1) (wrap 32 (reg gpr rt))))
(defmips mtiabm (:only :r5900) (:asm "mtiabm" rt) (:doc "Move to Instruction Address Breakpoint Mask")
  (setf (aref (mips-cop0x cpu) 2) (wrap 32 (reg gpr rt))))
(defmips mtdab (:only :r5900) (:asm "mtdab" rt) (:doc "Move to Data Address Breakpoint")
  (setf (aref (mips-cop0x cpu) 3) (wrap 32 (reg gpr rt))))
(defmips mtdabm (:only :r5900) (:asm "mtdabm" rt) (:doc "Move to Data Address Breakpoint Mask")
  (setf (aref (mips-cop0x cpu) 4) (wrap 32 (reg gpr rt))))
(defmips mtdvb (:only :r5900) (:asm "mtdvb" rt) (:doc "Move to Data Value Breakpoint")
  (setf (aref (mips-cop0x cpu) 5) (wrap 32 (reg gpr rt))))
(defmips mtdvbm (:only :r5900) (:asm "mtdvbm" rt) (:doc "Move to Data Value Breakpoint Mask")
  (setf (aref (mips-cop0x cpu) 6) (wrap 32 (reg gpr rt))))

;; MFPS/MTPS: the counter control PCCR (CPR[0,25]); the manual has the
;; specifier (the register field) as 0. On a console [PS2AUTOTESTS]
;; (cpu/ee_cop0/performance) MFPS with any specifier reads PCCR, MTPS
;; writes it only with specifier 0 (with 15: nothing), and only its
;; writable bits. MFPC/MTPC: counter PCR0 or PCR1 (the field's low bit,
;; the same lines).
(defmips mfps (:only :r5900) (:asm "mfps" rt f1_5) (:doc "Move from Performance Counter Control")
  (set-reg gpr rt (reg32 (reg cop0 25))))
(defmips mtps (:only :r5900) (:asm "mtps" rt f1_5) (:doc "Move to Performance Counter Control")
  (when (= f1_5 0)
    (set-reg cop0 25 (logand (wrap 32 (reg gpr rt)) +pccr-writable+))))
(defmips mfpc (:only :r5900) (:asm "mfpc" rt f1_5) (:doc "Move from Performance Counter")
  (set-reg gpr rt (reg32 (aref (mips-cop0x cpu) (+ 8 (wrap 1 f1_5))))))
(defmips mtpc (:only :r5900) (:asm "mtpc" rt f1_5) (:doc "Move to Performance Counter")
  (setf (aref (mips-cop0x cpu) (+ 8 (wrap 1 f1_5))) (wrap 32 (reg gpr rt))))

;;; ---- ERET, EI, DI ([EECORE] ERET EI DI) ----------------------------------------------

;; ERET: "if Status.ERL = 1 then PC <- ErrorEPC; Status.ERL <- 0 else PC <-
;; EPC; Status.EXL <- 0". It has no delay slot: the next instruction is the
;; target's (npc, not nnpc).
(defmips eret (:only :r5900) (:asm "eret") (:doc "Exception Return")
  (let* ((c (mips-cop0 cpu)) (s (aref c 12))
         (erl (/= (logand s +st-erl+) 0))
         (target (if erl (aref c 30) (aref c 14))))
    (setf (aref c 12) (logand s (wrap 32 (lognot (if erl +st-erl+ +st-exl+))))
          (mips-npc cpu) target
          (mips-nnpc cpu) (wrap 32 (+ target 4)))))

;; EI, DI: "if (Status.EDI = 1) or kernel mode then Status.EIE <- 1 (0)",
;; otherwise nothing
(defmips ei (:only :r5900) (:asm "ei") (:doc "Enable Interrupt")
  (when (or (/= (logand (reg cop0 12) +st-edi+) 0) (cop0-kernel-p))
    (set-reg cop0 12 (logior (reg cop0 12) +st-eie+))))

(defmips di (:only :r5900) (:asm "di") (:doc "Disable Interrupt")
  (when (or (/= (logand (reg cop0 12) +st-edi+) 0) (cop0-kernel-p))
    (set-reg cop0 12 (logand (reg cop0 12) (wrap 32 (lognot +st-eie+))))))

;;; ---- BC0 ([EECORE] BC0F BC0T BC0FL BC0TL): branch on CPCOND0 ------------------------

(defmips bc0f (:only :r5900) (:asm "bc0f" (b-rel offset)) (:doc "Branch on Coprocessor 0 False")
  (when (= (mips-cpcond0 cpu) 0) (branch-to (branch-target offset))))
(defmips bc0t (:only :r5900) (:asm "bc0t" (b-rel offset)) (:doc "Branch on Coprocessor 0 True")
  (when (/= (mips-cpcond0 cpu) 0) (branch-to (branch-target offset))))
(defmips bc0fl (:only :r5900) (:asm "bc0fl" (b-rel offset)) (:doc "Branch on Coprocessor 0 False Likely")
  (if (= (mips-cpcond0 cpu) 0) (branch-to (branch-target offset)) (nullify)))
(defmips bc0tl (:only :r5900) (:asm "bc0tl" (b-rel offset)) (:doc "Branch on Coprocessor 0 True Likely")
  (if (/= (mips-cpcond0 cpu) 0) (branch-to (branch-target offset)) (nullify)))

;;; ---- the TLB ([EECORE] TLBR TLBWI TLBWR TLBP, [EEUM] ch. 5) -------------------------
;;; 48 entries. An entry matches a virtual address when its VPN2 (EntryHi
;;; bits 31..13, less the bits PageMask covers) is the address's and, unless
;;; it is global (G set in both EntryLo0 and EntryLo1), its ASID (EntryHi
;;; 7..0) is EntryHi's.

(defconstant +tlb-entries+ 48)

(defmacro tlb-write (i)
  `(let ((k (* 4 ,i)) (c (mips-cop0 cpu)) (tlb (mips-tlb cpu)))
     (when (< ,i +tlb-entries+)
       (setf (aref tlb k) (logand (aref c 5) #x01FFE000)
             (aref tlb (+ k 1)) (logand (aref c 10) #xFFFFE0FF)
             (aref tlb (+ k 2)) (aref c 2)
             (aref tlb (+ k 3)) (aref c 3)))))

(defmips tlbwi (:only :r5900) (:asm "tlbwi") (:doc "Write Indexed TLB Entry")
  (tlb-write (wrap 6 (reg cop0 0))))

(defmips tlbwr (:only :r5900) (:asm "tlbwr") (:doc "Write Random TLB Entry")
  (tlb-write (wrap 6 (reg cop0 1))))

(defmips tlbr (:only :r5900) (:asm "tlbr") (:doc "Read Indexed TLB Entry")
  (let ((i (wrap 6 (reg cop0 0))) (c (mips-cop0 cpu)) (tlb (mips-tlb cpu)))
    (when (< i +tlb-entries+)
      (let ((k (* 4 i)))
        (setf (aref c 5) (aref tlb k)
              (aref c 10) (aref tlb (+ k 1))
              (aref c 2) (aref tlb (+ k 2))
              (aref c 3) (aref tlb (+ k 3)))))))

;; TLBP: "Index <- the matching entry, or Index.P (bit 31) <- 1 when none"
(defmips tlbp (:only :r5900) (:asm "tlbp") (:doc "Probe TLB for Matching Entry")
  (let* ((c (mips-cop0 cpu)) (tlb (mips-tlb cpu)) (probe (aref c 10)) (found #x80000000))
    (declare (type (unsigned-byte 32) found))
    (dotimes (i +tlb-entries+)
      (let* ((k (* 4 i))
             (mask (wrap 32 (lognot (logior (aref tlb k) #x1FFF))))
             (ehi (aref tlb (+ k 1)))
             (g (logand (aref tlb (+ k 2)) (aref tlb (+ k 3)) 1)))
        (when (and (= found #x80000000)
                   (= (logand ehi mask) (logand probe mask))
                   (or (= g 1) (= (wrap 8 ehi) (wrap 8 probe))))
          (setq found i))))
    (setf (aref c 0) found)))

;;; ---- exception entry ([EEUM] 4.x "Exception Processing", PCSX2 cpuException) ------

;; Cause.ExcCode values [EEUM]: 0 Int, 1 Mod, 2 TLBL, 3 TLBS, 4 AdEL, 5 AdES,
;; 6 IBE, 7 DBE, 8 Sys, 9 Bp, 10 RI, 11 CpU, 12 Ov, 13 Tr
(defun r5900-exc-code (exc)
  "the Cause.ExcCode of the kit's pending exception EXC (+exc-...+, mips-exc)"
  (declare (type (unsigned-byte 8) exc))
  (case exc
    (1 10) (2 8) (3 9) (4 12) (5 4) (6 5) (7 13) (8 11)
    (t 0)))

(defun r5900-take-exception (cpu code)
  "enter the level 1 exception CODE (a Cause.ExcCode) for the instruction at
   pc (in a delay slot when bd is 1): Cause.ExcCode, and, unless Status.EXL
   is already set, EPC (the branch's address for a delay slot, with
   Cause.BD) and EXL; then pc at the vector: base #x80000000, or
   #xBFC00200 with Status.BEV, plus #x000 for a TLB refill (TLBL/TLBS with
   EXL clear), #x200 for an interrupt, #x180 for the rest. Clears mips-exc."
  (declare (type mips cpu) (type (unsigned-byte 8) code))
  (let* ((c (mips-cop0 cpu)) (s (aref c 12))
         (offset (cond ((/= (logand s +st-exl+) 0) #x180)
                       ((or (= code 2) (= code 3)) #x000)
                       ((= code 0) #x200)
                       (t #x180)))
         (vector (+ (if (/= (logand s +st-bev+) 0) #xBFC00200 #x80000000) offset)))
    (setf (aref c 13) (logior (logand (aref c 13) (wrap 32 (lognot #x7C))) (ash code 2)))
    (when (= (logand s +st-exl+) 0)
      (if (= (mips-bd cpu) 1)
          (setf (aref c 14) (wrap 32 (- (mips-pc cpu) 4))
                (aref c 13) (logior (aref c 13) +cause-bd+))
          (setf (aref c 14) (mips-pc cpu)
                (aref c 13) (logand (aref c 13) (wrap 32 (lognot +cause-bd+)))))
      (setf (aref c 12) (logior s +st-exl+)))
    (mips-reset cpu vector)))

(defun r5900-take-level2 (cpu kind)
  "enter a level 2 exception: KIND 0 reset, 1 NMI, 2 performance counter, 3
   debug (Cause.EXC2). ErrorEPC (the branch for a delay slot, Cause.BD2)
   and Status.ERL; pc at #xBFC00000 for reset and NMI, else #x80000080
   (counter) or #x80000100 (debug), #xBFC00280/#xBFC00300 with Status.DEV"
  (declare (type mips cpu) (type (unsigned-byte 8) kind))
  (let* ((c (mips-cop0 cpu)) (s (aref c 12))
         (vector (cond ((< kind 2) #xBFC00000)
                       ((/= (logand s +st-dev+) 0) (if (= kind 2) #xBFC00280 #xBFC00300))
                       (t (if (= kind 2) #x80000080 #x80000100)))))
    (setf (aref c 13) (logior (logand (aref c 13) (wrap 32 (lognot #x70000))) (ash (wrap 3 kind) 16)))
    (if (= (mips-bd cpu) 1)
        (setf (aref c 30) (wrap 32 (- (mips-pc cpu) 4))
              (aref c 13) (logior (aref c 13) +cause-bd2+))
        (setf (aref c 30) (mips-pc cpu)
              (aref c 13) (logand (aref c 13) (wrap 32 (lognot +cause-bd2+)))))
    (setf (aref c 12) (logior s +st-erl+))
    (mips-reset cpu vector)))

(defun r5900-interrupt-p (cpu)
  "is an interrupt taken now: Status.IE and EIE set, EXL and ERL clear, and
   a Cause.IP bit (10 INT0, 11 INT1, 15 timer) enabled by its Status.IM bit"
  (declare (type mips cpu))
  (with-isa (r5900)
    (let ((s (reg cop0 12)) (cause (reg cop0 13)))
      (and (/= (logand s +st-ie+) 0) (/= (logand s +st-eie+) 0)
           (= (logand s (logior +st-exl+ +st-erl+)) 0)
           (/= (logand s cause #x8C00) 0)))))

(defun r5900-take-interrupt (cpu)
  "enter the interrupt exception (ExcCode 0) before the instruction at pc"
  (declare (type mips cpu))
  (r5900-take-exception cpu 0))

(defun r5900-reset-cop0 (cpu)
  "the reset values: PRId #x2E20 (the R5900 as PCSX2 reports it), Status
   BEV and ERL with CU0-2, Config #x440 (PCSX2 cpuReset)"
  (declare (type mips cpu))
  (with-isa (r5900)
    (set-reg cop0 15 #x2E20)
    (set-reg cop0 12 #x70400004)
    (set-reg cop0 16 #x440)))
