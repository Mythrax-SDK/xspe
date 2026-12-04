;;;; mipsi386m.lisp - the VR4300 on IA-32: the host register map.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The first half of the VR4300 -> IA-32 pair (the glue is mipsi386.lisp):
;;;; the register map must be known before emit.lisp loads. IA-32 has 7
;;;; registers (regmap.lisp): EBP holds the state struct (src/isa/mips/
;;;; state.lisp), EBX ESI EDI the block's hot guest registers, EAX ECX EDX
;;;; the plans' temporaries (and what a cdecl call may clobber). There is no
;;;; membase: the VR4300's loads and stores go through the N64's bus (the
;;;; mips-bus switch), which no plan covers yet.
;;;;
;;;; A guest GPR is 64 bits; the plans hold it as two halves of 32 bits
;;;; (src/isel/mipsi386.lisp): GPR numbers 0-31 the low halves, 32-63 the
;;;; high ones, each a 32-bit word of the state's 64-bit slot (:gprs 64,
;;;; :gpr-bits 32). The pc, npc and nnpc are 32-bit words (an HLE build);
;;;; :npc-step 4: between two instructions that do not branch, npc is the
;;;; pc + 4 and nnpc the pc + 8 (the delay slot's bookkeeping, exec.lisp).

(in-package :rec)

(define-regmap
    ((:host :i386)
     (:context ebp)
     (:gpr-alias ebx esi edi)
     (:scratch eax ecx edx)
     (:gpr-bits 32)
     (:pc-bits 32)
     (:gprs 64)
     (:npc-step 4)))
