;; The C bitcode's semantics on sample values: each instruction run once
;; through the executor, the results checked against what C gives for the
;; operator at that width ([C23] 6.5), and what the bitcode defines where C
;; does not (src/isa/cbc/int.lisp)
(in-package :isa.cbc)

(defvar *fails* 0)

(defun run1 (cpu name &rest fields)
  "run instruction NAME with FIELDS (a plist) on CPU at pc #x1000"
  (setf (cbc-pc cpu) #x1000 (cbc-npc cpu) #x1008 (cbc-exc cpu) 0)
  (cbc-execute cpu (apply #'isa-encode 'cbc name fields))
  cpu)

(defun want (what got expected)
  (format t "~34A ~16,'0X~:[  WRONG, want ~16,'0X~;~]~%" what got (= got expected) expected)
  (unless (= got expected) (incf *fails*)))

(let ((cpu (make-cbc)))
  (flet ((r (n) (aref (cbc-r cpu) n))
         (setr (n v) (setf (aref (cbc-r cpu) n) v)))
    (setr 1 #xFFFFFFFFFFFFFFFF) (setr 2 5) (setr 3 #x80) (setr 4 #x1234567890ABCDEF)
    (setr 5 #x80000000) (setr 6 70) (setr 7 0)
    ;; arithmetic modulo 2^W: the sources' low W bits, the result zero-extended
    (run1 cpu 'add8 :rd 10 :ra 1 :rb 2) (want "add8 255 + 5" (r 10) 4)
    (run1 cpu 'add32 :rd 10 :ra 1 :rb 2) (want "add32 -1 + 5" (r 10) 4)
    (run1 cpu 'add64 :rd 10 :ra 4 :rb 4) (want "add64" (r 10) #x2468ACF121579BDE)
    (run1 cpu 'sub16 :rd 10 :ra 2 :rb 1) (want "sub16 5 - 65535" (r 10) 6)
    (run1 cpu 'sub64 :rd 10 :ra 7 :rb 2) (want "sub64 0 - 5" (r 10) #xFFFFFFFFFFFFFFFB)
    (run1 cpu 'mul32 :rd 10 :ra 4 :rb 4) (want "mul32 #x90ABCDEF squared" (r 10) #xA2F2A521)
    (run1 cpu 'mul8 :rd 10 :ra 3 :rb 2) (want "mul8 128 * 5" (r 10) #x80)
    ;; division: toward zero; the remainder has the dividend's sign
    (run1 cpu 'divu32 :rd 10 :ra 1 :rb 2) (want "divu32 4294967295 / 5" (r 10) 858993459)
    (run1 cpu 'divs32 :rd 10 :ra 1 :rb 2) (want "divs32 -1 / 5" (r 10) 0)
    (setr 8 #xFFFFFFF9)                 ; -7 at 32 bits
    (run1 cpu 'divs32 :rd 10 :ra 8 :rb 2) (want "divs32 -7 / 5" (r 10) #xFFFFFFFF)
    (run1 cpu 'rems32 :rd 10 :ra 8 :rb 2) (want "rems32 -7 % 5" (r 10) #xFFFFFFFE)
    (run1 cpu 'remu32 :rd 10 :ra 8 :rb 2) (want "remu32 4294967289 % 5" (r 10) 4)
    ;; the least value by -1 wraps, where C leaves it undefined
    (run1 cpu 'divs32 :rd 10 :ra 5 :rb 1) (want "divs32 INT_MIN / -1" (r 10) #x80000000)
    (run1 cpu 'rems32 :rd 10 :ra 5 :rb 1) (want "rems32 INT_MIN % -1" (r 10) 0)
    ;; a division by zero raises, and the destination keeps its value
    (setr 10 77)
    (run1 cpu 'divu64 :rd 10 :ra 2 :rb 7) (want "divu64 by 0: the exception" (cbc-exc cpu) +exc-divide+)
    (want "divu64 by 0: rd kept" (r 10) 77)
    (run1 cpu 'rems8 :rd 10 :ra 2 :rb 7) (want "rems8 by 0: the exception" (cbc-exc cpu) +exc-divide+)
    ;; a divisor that is zero in its low W bits only
    (setr 9 #x100)
    (run1 cpu 'divu8 :rd 10 :ra 2 :rb 9) (want "divu8 by 256: the exception" (cbc-exc cpu) +exc-divide+)
    (run1 cpu 'divu16 :rd 10 :ra 9 :rb 2) (want "divu16 256 / 5" (r 10) 51)
    ;; bitwise
    (run1 cpu 'and16 :rd 11 :ra 4 :rb 1) (want "and16" (r 11) #xCDEF)
    (run1 cpu 'or64 :rd 11 :ra 5 :rb 2) (want "or64" (r 11) #x80000005)
    (run1 cpu 'xor8 :rd 11 :ra 4 :rb 1) (want "xor8 #xEF ^ #xFF" (r 11) #x10)
    ;; shifts: the count modulo W
    (run1 cpu 'shl32 :rd 12 :ra 2 :rb 6) (want "shl32 5 << (70 mod 32)" (r 12) 320)
    (run1 cpu 'shl64 :rd 12 :ra 2 :rb 6) (want "shl64 5 << (70 mod 64)" (r 12) 320)
    (run1 cpu 'shl8 :rd 12 :ra 3 :rb 2) (want "shl8 128 << 5" (r 12) 0)
    (run1 cpu 'shru32 :rd 12 :ra 5 :rb 2) (want "shru32 2^31 >> 5" (r 12) #x04000000)
    (run1 cpu 'shrs32 :rd 12 :ra 5 :rb 2) (want "shrs32 INT_MIN >> 5" (r 12) #xFC000000)
    (run1 cpu 'shrs8 :rd 12 :ra 3 :rb 2) (want "shrs8 -128 >> 5" (r 12) #xFC)
    (run1 cpu 'shrs64 :rd 12 :ra 5 :rb 2) (want "shrs64 2^31 >> 5: positive" (r 12) #x04000000)
    ;; comparisons: 1 or 0, by the low W bits
    (run1 cpu 'eq8 :rd 13 :ra 1 :rb 4) (want "eq8 #xFF == #xEF" (r 13) 0)
    (setr 9 #x1FF)
    (run1 cpu 'eq8 :rd 13 :ra 1 :rb 9) (want "eq8 #xFF == #x1FF" (r 13) 1)
    (run1 cpu 'ne64 :rd 13 :ra 1 :rb 9) (want "ne64" (r 13) 1)
    (run1 cpu 'ltu32 :rd 13 :ra 2 :rb 1) (want "ltu32 5 < 4294967295" (r 13) 1)
    (run1 cpu 'lts32 :rd 13 :ra 2 :rb 1) (want "lts32 5 < -1" (r 13) 0)
    (run1 cpu 'lts32 :rd 13 :ra 5 :rb 7) (want "lts32 INT_MIN < 0" (r 13) 1)
    (run1 cpu 'lts64 :rd 13 :ra 5 :rb 7) (want "lts64 2^31 < 0" (r 13) 0)
    (run1 cpu 'leu8 :rd 13 :ra 3 :rb 3) (want "leu8 128 <= 128" (r 13) 1)
    (run1 cpu 'les8 :rd 13 :ra 2 :rb 3) (want "les8 5 <= -128" (r 13) 0)
    ;; conversions
    (run1 cpu 'zext8 :rd 14 :ra 4) (want "zext8" (r 14) #xEF)
    (run1 cpu 'sext8 :rd 14 :ra 4) (want "sext8 #xEF" (r 14) #xFFFFFFFFFFFFFFEF)
    (run1 cpu 'sext16 :rd 14 :ra 2) (want "sext16 5" (r 14) 5)
    (run1 cpu 'sext32 :rd 14 :ra 5) (want "sext32 2^31" (r 14) #xFFFFFFFF80000000)
    (run1 cpu 'zext64 :rd 14 :ra 4) (want "zext64: a move" (r 14) #x1234567890ABCDEF)
    ;; constants
    (run1 cpu 'li :rd 15 :imm #xFFFFFFFE) (want "li -2" (r 15) #xFFFFFFFFFFFFFFFE)
    (run1 cpu 'lih :rd 15 :imm #x12345678) (want "lih over li" (r 15) #x12345678FFFFFFFE)
    (run1 cpu 'li :rd 15 :imm #x7FFFFFFF) (want "li 2^31 - 1" (r 15) #x7FFFFFFF)
    (run1 cpu 'addi :rd 15 :ra 2 :imm #x8000) (want "addi 5 + -32768" (r 15) #xFFFFFFFFFFFF8005)
    ;; memory is little-endian; a load gives zeros above
    (setr 16 #x2000)
    (run1 cpu 'st64 :ra 16 :rb 4 :imm #xFFF8)
    (want "st64: byte at #x1FF8" (mem-read 8 #x1FF8) #xEF)
    (want "st64: byte at #x1FFF" (mem-read 8 #x1FFF) #x12)
    (run1 cpu 'ld64 :rd 17 :ra 16 :imm #xFFF8) (want "ld64 -8(r16)" (r 17) #x1234567890ABCDEF)
    (run1 cpu 'ld16 :rd 17 :ra 16 :imm #xFFFA) (want "ld16 -6(r16)" (r 17) #x90AB)
    (run1 cpu 'st8 :ra 16 :rb 1 :imm #xFFF9)
    (run1 cpu 'ld32 :rd 17 :ra 16 :imm #xFFF8) (want "ld32 after st8 at -7" (r 17) #x90ABFFEF)
    ;; control flow: taken to pc + offset, else npc stays pc + 8
    (run1 cpu 'br :imm #xFFFFFFF0) (want "br -16" (cbc-npc cpu) #xFF0)
    (run1 cpu 'bnz :ra 2 :imm 64) (want "bnz taken" (cbc-npc cpu) #x1040)
    (run1 cpu 'bnz :ra 7 :imm 64) (want "bnz not taken" (cbc-npc cpu) #x1008)
    (run1 cpu 'bz :ra 7 :imm 64) (want "bz taken" (cbc-npc cpu) #x1040)
    (run1 cpu 'call :imm 800) (want "call: npc" (cbc-npc cpu) #x1320)
    (want "call: r254" (r 254) #x1008)
    (setr 18 #x4000)
    (run1 cpu 'callr :ra 18) (want "callr: npc" (cbc-npc cpu) #x4000)
    (run1 cpu 'jr :ra 254) (want "jr 254: a return" (cbc-npc cpu) #x1008)
    ;; a call through r254 itself goes to its old value
    (setr 254 #x5000)
    (run1 cpu 'callr :ra 254) (want "callr 254: npc" (cbc-npc cpu) #x5000)
    (want "callr 254: r254" (r 254) #x1008)
    (run1 cpu 'halt) (want "halt" (cbc-exc cpu) +exc-halt+)
    ;; no instruction: a register field's high byte set, an opcode with none
    (setf (cbc-exc cpu) 0)
    (cbc-execute cpu (logior (apply #'isa-encode 'cbc 'add64 '(:rd 1 :ra 2 :rb 3)) (ash 1 40)))
    (want "a register number above 255" (cbc-exc cpu) +exc-illegal+)
    (setf (cbc-exc cpu) 0)
    (cbc-execute cpu (ash #xFF 56))
    (want "opcode #xFF" (cbc-exc cpu) +exc-illegal+)))

(format t "~D wrong~%" *fails*)
