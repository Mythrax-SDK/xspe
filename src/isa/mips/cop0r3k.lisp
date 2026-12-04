;;;; cop0r3k.lisp - the R3000A's coprocessor 0 (the PS1's): its registers, rfe, exception entry and interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The R3000A's system control coprocessor as the PS1 has it, from [R3000]
;;;; ch. 3-4 and [PSXSPX] ("CPU Specifications": "COP0 - Register Summary",
;;;; "Exception Handling", "Misc", "Debug Registers"), and from what a console
;;;; printed for the cpu/cop program of [PS1TESTS]. It has no TLB: tlbr,
;;;; tlbwi, tlbwr and tlbp are reserved instructions. Registers (mips-cop0):
;;;;
;;;;    3 BPC   5 BDA   7 DCIC   9 BDAM   11 BPCM   the debug registers, R/W
;;;;            (stored; their breakpoints are not raised, see below)
;;;;    6 TAR   the target of the branch whose delay slot took the last
;;;;            exception (read only)
;;;;    8 BadVaddr  the address of the last address error (read only; written
;;;;            by the loads and stores that raise one, mips1.lisp, and by
;;;;            R3000A-TAKE-EXCEPTION for a misaligned fetch)
;;;;   12 SR    the status register: IEc KUc IEp KUp IEo KUo (bits 0-5, the
;;;;            mode stack), Im (8-15), Isc Swc PZ CM PE TS BEV (16-22), RE
;;;;            (25), CU0-CU3 (28-31)
;;;;   13 Cause ExcCode (2-6), Sw (8-9, the only bits mtc0 writes), IP
;;;;            (10-15, the machine's interrupt lines: on the PS1 bit 10 is
;;;;            the interrupt controller's (I_STAT and I_MASK) output), CE
;;;;            (28-29), BT (30), BD (31)
;;;;   14 EPC   15 PRId (2 on the PS1's CXD8606CQ)
;;;;
;;;; mfc0 lands after the next instruction, as a load does ([PSXSPX] "CPU
;;;; Coprocessor Opcodes": "the PSX does finish both COP0 and COP2 reads after
;;;; ONE opcode"). In user mode (SR.KUc = 1) without SR.CU0, the registers
;;;; 0-15 and rfe raise a coprocessor unusable exception, registers 16-31
;;;; ("Garbage") do not and read here as stored (mtc0 does not write them,
;;;; so 0). Reading registers 0-2, 4 and 10 is a reserved instruction. bc0f
;;;; and bc0t raise a coprocessor unusable exception ("Not supported by the
;;;; CPU"). Coprocessor 2 (the GTE, gte.lisp) is usable only with SR.CU2 set.
;;;;
;;;; What the enable bits decide, as the console shows it ([PS1TESTS]
;;;; cpu/cop, which runs in kernel mode and asks only whether an exception
;;;; came, and for coprocessor 3 that its code is 0Bh):
;;;;   - swc0 raises an exception without SR.CU0, in kernel mode too, and none
;;;;     with it. [PSXSPX] gives the code (0Bh). lwc0 is described the same
;;;;     way *(unverified)*: [PSXSPX] names both under one heading.
;;;;   - A cop0 command that is not rfe and not one of the four TLB commands
;;;;     raises no exception when coprocessor 0 is usable. The console shows
;;;;     it for command 00h; the other numbers are *(unverified)*.
;;;;   - A coprocessor 1 or 3 instruction (the PS1 has neither) raises a
;;;;     coprocessor unusable exception, Cause.CE 1 or 3, without SR.CU1 or
;;;;     SR.CU3, and none with it. The console shows it for mfc1, mfc3 and
;;;;     swc3; the other instructions follow the same rule *(unverified)*.
;;;; An instruction that raises no exception here has no effect: what an
;;;; absent coprocessor gives to mfc, cfc and swc, which way its branch
;;;; goes, and what swc0 stores are not known, so rt, the pc and the memory
;;;; stay as they are *(unverified)*.
;;;;
;;;; Exceptions. A step leaves an exception in mips-exc (exec.lisp);
;;;; (r3000a-take-exception cpu) enters it as the R3000A does: Cause.ExcCode
;;;; from the code, Cause.BD and EPC at the branch when the instruction was in
;;;; a delay slot (and Cause.BT and TAR when that branch was taken), the mode
;;;; stack in SR pushed (KUo IEo <- KUp IEp <- KUc IEc <- 0 0), and the pc at
;;;; the general vector, 80000080h, or BFC00180h with SR.BEV; a load in
;;;; flight completes first. (r3000a-interrupt cpu) takes an interrupt
;;;; before the next instruction when SR.IEc is set and SR.Im and Cause.IP
;;;; share a bit; a GTE command at pc is executed first, and EPC still
;;;; points to it ([PSXSPX] "Interrupts vs GTE Commands", which handlers rely
;;;; on). (r3000a-sys-step cpu) is the step of a machine: an interrupt, or an
;;;; instruction, then its exception if it raised one; r3000a-sys-run runs it.
;;;; A machine with HLE instead looks at mips-exc after r3000a-step itself.
;;;;
;;;; Left out: the debug breakpoints (BPC/BDA matches, DCIC's trace and jump
;;;; redirection, the 80000040h vector) are stored but not raised; bus
;;;; errors (IBE, DBE) are the machine's memory map's to raise; SR.Isc
;;;; (cache isolation, which the BIOS uses to flush the i-cache) is the
;;;; machine's to honour on stores; the delay of SR.CU2 taking effect.

(in-package :isa.mips)

;; an interrupt, for the exception entry (mips-exc code; the others are in state.lisp)


(defconstant +cop0-sr+ 12)
(defconstant +cop0-cause+ 13)
(defconstant +cop0-epc+ 14)
(defconstant +cop0-prid+ 15)


;; coprocessor 0 usable: kernel mode (SR.KUc = 0) or SR.CU0 [PSXSPX] "cop0r12"
(defmacro r3k-cop0-usable () `(or (= (bit-at (reg cop0 12) 1) 0) (= (bit-at (reg cop0 12) 28) 1)))

;; SR.CUn, the enable bit of coprocessor N [PSXSPX] "cop0r12"
(defmacro r3k-cop-enabled (n) `(= (bit-at (reg cop0 12) ,(+ 28 n)) 1))

;; coprocessor N unusable: Cause.CE <- N, and the exception
(defmacro raise-cpu (n) `(raise :cop-unusable :unit ,n))

;;; ---- the coprocessor 0 instructions ([R3000] ch. 4, [PSXSPX]) ------------------------

;; MFC0: "rt = cop0datRd", after the next instruction
(defmips mfc0 (:only :r3000a) (:asm "mfc0" rt rd) (:doc "Move From Coprocessor 0")
  (cond ((and (< rd 16) (not (r3k-cop0-usable))) (raise-cpu 0))
        ((or (< rd 3) (= rd 4) (= rd 10)) (raise :illegal))
        (t (set-reg-load gpr rt (reg cop0 rd)))))

;; MTC0: "cop0datRd = rt", the read-only bits and registers kept: SR's
;; unused bits 6-7, 23-24, 26-27 stay zero, Cause takes Sw (bits 8-9) only,
;; DCIC's unused bits 6-11 and 16-22 stay zero; TAR, BadVaddr, EPC, PRId and
;; the N/A and garbage registers are not written
(defmips mtc0 (:only :r3000a) (:asm "mtc0" rt rd) (:doc "Move To Coprocessor 0")
  (if (and (< rd 16) (not (r3k-cop0-usable)))
      (raise-cpu 0)
      (case rd
        ((3 5 9 11) (set-reg cop0 rd (wrap 32 (reg gpr rt))))
        (7 (set-reg cop0 7 (logand (reg gpr rt) #xFF80F03F)))
        (12 (set-reg cop0 12 (logand (reg gpr rt) #xF27FFF3F)))
        (13 (set-reg cop0 13 (logior (logand (reg cop0 13) #xFFFFFCFF) (logand (reg gpr rt) #x300)))))))

;; RFE: "bit2-3 are copied to bit0-1, and bit4-5 are copied to bit2-3, all
;; other bits (including bit4-5) are left unchanged"
(defmips rfe (:only :r3000a) (:asm "rfe") (:doc "Restore From Exception")
  (if (r3k-cop0-usable)
      (set-reg cop0 12 (logior (logand (reg cop0 12) #xFFFFFFF0) (bit-field (reg cop0 12) 2 4)))
      (raise-cpu 0)))

;; a cop0 command that is not rfe (whose encoding has more fixed bits, so
;; the decoder takes it first): "Trying to execute the TLBxx opcodes causes
;; a Reserved Instruction Exception" for 01h, 02h, 06h and 08h; another
;; number raises nothing ([PS1TESTS] cpu/cop testCop0InvalidOpcode, command
;; 00h with SR.CU0). Unusable as rfe is *(unverified)*
(defmips c0 (:only :r3000a) (:asm "c0" cofun) (:doc "a coprocessor 0 command the R3000A does not have")
  (if (r3k-cop0-usable)
      (case (wrap 6 cofun)
        ((1 2 6 8) (raise :illegal)))
      (raise-cpu 0)))

;; "mov [mem],cop0reg / mov cop0reg,[mem]": "Trying to execute these
;; opcodes causes a Coprocessor Unusable Exception", which the console
;; shows without SR.CU0 only, kernel mode or not ([PS1TESTS] cpu/cop
;; testSwc0Disabled, testSwc0Enabled)
(defmips lwc0 (:only :r3000a) (:asm "lwc0" rt (simm imm) rs) (:doc "Load Word to Coprocessor 0")
  (unless (r3k-cop-enabled 0) (raise-cpu 0)))
(defmips swc0 (:only :r3000a) (:asm "swc0" rt (simm imm) rs) (:doc "Store Word from Coprocessor 0")
  (unless (r3k-cop-enabled 0) (raise-cpu 0)))
;; "jf/jt cop0flg": the same sentence of [PSXSPX]; not measured with SR.CU0
(defmips bc0f (:only :r3000a) (:asm "bc0f" (b-rel offset)) (:doc "Branch on Coprocessor 0 False")
  (raise-cpu 0))
(defmips bc0t (:only :r3000a) (:asm "bc0t" (b-rel offset)) (:doc "Branch on Coprocessor 0 True")
  (raise-cpu 0))

;; coprocessors 1 and 3, which the PS1 does not have: without SR.CU1 or
;; SR.CU3 each instruction raises a coprocessor unusable exception
;; (Cause.CE 1 or 3); with it, none ([PS1TESTS] cpu/cop testCop1Enabled,
;; testCop3Enabled, testSwc3Enabled) and no effect
(defmacro define-r3k-absent-cop (n &rest names)
  `(progn
     ,@(mapcar (lambda (name)
                 `(defmips ,name (:only :r3000a) (:doc ,(format nil "coprocessor ~D (absent on the PS1)" n))
                    (unless (r3k-cop-enabled ,n) (raise-cpu ,n))))
               names)))

(define-r3k-absent-cop 1 mfc1 mtc1 cfc1 ctc1 bc1f bc1t lwc1 swc1 c1)
(define-r3k-absent-cop 3 mfc3 mtc3 cfc3 ctc3 bc3f bc3t lwc3 swc3 c3)

;;; ---- exception entry and interrupts ------------------------------------------------

(defun r3000a-exc-code (exc)
  "the Cause.ExcCode of the pending exception EXC (a +exc-...+ code) [PSXSPX] \"cop0r13\""
  (declare (type (unsigned-byte 8) exc))
  (cond ((= exc +exc-interrupt+) 0)
        ((= exc +exc-adel+) 4)
        ((= exc +exc-ades+) 5)
        ((= exc +exc-ibe+) 6)
        ((= exc +exc-dbe+) 7)
        ((= exc +exc-syscall+) 8)
        ((= exc +exc-break+) 9)
        ((= exc +exc-cpu+) 11)
        ((= exc +exc-overflow+) 12)
        (t 10)))

(defun r3000a-take-exception (cpu)
  "enter the exception pending in mips-exc (header); nothing if none"
  (declare (type mips cpu))
  (with-isa (r3000a)
    (let ((exc (mips-exc cpu)) (pc (mips-pc cpu)) (r (mips-ldr cpu)))
      (unless (= exc 0)
        ;; a load in flight completes
        (unless (= r 0)
          (setf (aref (mips-gpr cpu) r) (mips-ldv cpu)))
        (setf (mips-ldr cpu) 0)
        ;; a misaligned fetch: BadVaddr is the pc
        (when (and (= exc +exc-adel+) (/= (wrap 2 pc) 0))
          (set-reg cop0 8 pc))
        (let ((bd (mips-bd cpu)) (bt (mips-bt cpu)) (sr (reg cop0 +cop0-sr+)))
          (when (and (= bd 1) (= bt 1))
            (set-reg cop0 6 (mips-npc cpu)))
          (set-reg cop0 +cop0-cause+ (logior (logand (reg cop0 +cop0-cause+)
                                                     (if (= exc +exc-cpu+) #x3000FF00 #x0000FF00))
                                             (ash (r3000a-exc-code exc) 2)
                                             (ash bd 31) (ash (logand bd bt) 30)))
          (set-reg cop0 +cop0-epc+ (if (= bd 1) (wrap 32 (- pc 4)) pc))
          (set-reg cop0 +cop0-sr+ (logior (logand sr #xFFFFFFC0) (wrap 6 (ash sr 2))))
          (let ((v (if (= (bit-at sr 22) 1) #xBFC00180 #x80000080)))
            (setf (mips-pc cpu) v
                  (mips-npc cpu) (+ v 4)
                  (mips-nnpc cpu) (+ v 8)
                  (mips-bd cpu) 0 (mips-bt cpu) 0 (mips-jmp cpu) 0 (mips-lfr cpu) 0
                  (mips-exc cpu) 0)))))))

(defun r3000a-interrupt-pending-p (cpu)
  "an interrupt would be taken now: SR.IEc and a bit of Cause.IP/Sw enabled in SR.Im"
  (declare (type mips cpu))
  (with-isa (r3000a)
    (and (= (bit-at (reg cop0 +cop0-sr+) 0) 1)
         (/= (logand (reg cop0 +cop0-sr+) (reg cop0 +cop0-cause+) #xFF00) 0))))

(defun r3000a-interrupt (cpu)
  "take an interrupt before the next instruction if one is pending (header): -> 1 if taken, else 0"
  (declare (type mips cpu))
  (if (r3000a-interrupt-pending-p cpu)
      (let ((pc (mips-pc cpu)))
        (when (and (= (wrap 2 pc) 0) (= (logand (mips-fetch pc) #xFE000000) #x4A000000))
          ;; "the GTE command is executed, but nethertheless, the return
          ;; address in EPC points to the GTE command"
          (let ((r (mips-ldr cpu)))
            (unless (= r 0)
              (setf (aref (mips-gpr cpu) r) (mips-ldv cpu) (mips-ldr cpu) 0)))
          (r3000a-execute cpu (mips-fetch pc)))
        (setf (mips-exc cpu) +exc-interrupt+)
        (r3000a-take-exception cpu)
        1)
      0))

(defun r3000a-sys-step (cpu)
  "a machine's step: an interrupt, or an instruction and its exception if it raised one"
  (declare (type mips cpu))
  (when (= (r3000a-interrupt cpu) 0)
    (r3000a-step cpu)
    (unless (= (mips-exc cpu) 0)
      (r3000a-take-exception cpu))))

(defun r3000a-sys-run (cpu stop max)
  "r3000a-sys-step until pc = STOP or MAX steps ran: -> the number of steps"
  (declare (type mips cpu) (type (unsigned-byte 32) stop max))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (loop
      (when (or (= (mips-pc cpu) stop) (>= n max)) (return n))
      (r3000a-sys-step cpu)
      (setq n (+ n 1)))))

(defun r3000a-reset (cpu)
  "the R3000A's reset: pc at the reset vector BFC00000h, SR.BEV set and
   kernel mode with interrupts off ([R3000] \"Reset\"), PRId 2 [PSXSPX]"
  (declare (type mips cpu))
  (with-isa (r3000a)
    (mips-reset cpu #xBFC00000)
    (set-reg cop0 +cop0-sr+ #x00400000)
    (set-reg cop0 +cop0-cause+ 0)
    (set-reg cop0 +cop0-prid+ 2)))
