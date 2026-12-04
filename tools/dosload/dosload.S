/* dosload.S - XSPE.COM: the MS-DOS loader of a 32-bit xspe program (FreeDOS + HIMEMX, no EMM386).
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 *   XSPE PROGRAM.ELF [ARGUMENTS]
 *
 * Taken from [OPTN64] dos/o64.asm (commit 75bdb30, O64.COM, the loader of optn64's DOS core;
 * the user's own project, which the user told us to take) and translated from nasm's Intel
 * syntax to AT&T syntax, assembled by the system's clang and linked flat by ld.lld
 * (tools/dosload/CMakeLists.txt). Kept from O64: the CPU and FPU checks, XMS, demand paging
 * with 4 KiB pages and a region table, rm_call (real mode for DOS and the BIOS, then back),
 * the clock (TSC or PIT), ring 3 with IOPL 3 and a TSS, the exception report, the private
 * calls 0x6F3600xx. Changed: the program and its arguments come from the command line; the
 * program's system calls are files (open, read, write, lseek, close) and its console, not
 * O64's message stream; a mapped file is any open file (X_MAPFILE), its clean pages evicted
 * when frames run out (a written page stays); the console goes to the text screen, to
 * LOG.TXT and, with XSPECON=1 in the environment, to port 0xE9. Left out: O64's ROM and
 * controller messages, the keyboard, VBE, DUMP.BIN.
 *
 * The program is an i386 ELF (ELF32, EM_386) whose PT_LOAD segments start on page
 * boundaries at or above 0x00400000. It runs flat in ring 3 with IOPL 3 (port I/O, cli/sti);
 * every interrupt and exception switches to this loader's stack (TSS), so a page fault
 * anywhere in the program is a page-in. Memory: the low 4 MiB are identity-mapped (this
 * loader, BIOS data, the text screen); the rest is what regions say a first touch gets:
 * zeros, a 32-bit pattern, or a file's bytes. Frames come from one locked XMS block.
 *
 * System calls: int $0x80, eax the number, the arguments on the stack above a return
 * address (FreeBSD i386's convention), the result in eax (-1 for an error):
 *   1 exit(code)                        5 open(path, flags: 0 read, 1 write new, 2 read-write)
 *   3 read(fd, buf, n)                  6 close(fd)
 *   4 write(fd, buf, n): fd 1, 2 are    19 lseek(fd, offset, whence) -> the new offset
 *     the console                       136 mkdir(path)
 *   X_MAPPHYS(phys, len) -> virtual address of the range, uncached 4 KiB pages (0xF0000000+)
 *   X_DMABUF() -> a 64 KiB ISA DMA buffer below 1 MiB, physical = virtual (0: none)
 *   X_TSCHZ() -> the TSC's Hz (0: no TSC)
 *   X_CLOCK() -> edx:eax the clock: the TSC, or PIT units (IRQ0 ticks * 65536 + channel 0)
 *   X_CLOCKHZ() -> the clock's units a second (the TSC's Hz, or 1193182)
 *   X_MAPFILE(virt, fd, offset, len) -> 0: [virt, virt + len) reads as the file's bytes from
 *     offset (virt and offset on page boundaries), its own DOS handle; clean pages evictable
 *   X_REGION(virt, len, pattern) -> 0: untouched pages there read as the pattern
 *   X_DISCARD(virt, len) -> 0: the pages dropped, their frames freed
 *   X_MEMINFO() -> 4 KiB frames free or evictable
 *   X_TRAP(virt, len) -> 0: touching those pages ends the run
 *   X_ATEXIT(fn): fn (flat, near ret) is called once when the run ends, in protected mode
 *   X_ENV() -> linear address of the DOS environment block
 *   X_ARGS() -> linear address of the arguments after PROGRAM.ELF (NUL-terminated)
 * Back in real mode: LOG.TXT (the console), the report (reason, code, the exception, the
 * paging counts) on the screen and port 0xE9, the DOS exit code (the program's, or 0x80 +
 * the reason when it did not exit); with XSPEEXIT=1 in the environment that code is also
 * written to port 0xEA, the exit port of an emulator (86Box with [OPTN64]'s dos/86box.patch).
 *
 * In .code16 parts an absolute memory operand is 16 bits (clang 19 truncates "%fs:0x100080"
 * to "%fs:0x80" without a warning): an address past 64 KiB goes through a 32-bit register.
 */

	.set SEL_C32, 0x08		/* loader code, base = load segment */
	.set SEL_D32, 0x10		/* loader data, base = load segment */
	.set SEL_FC, 0x18		/* flat code */
	.set SEL_FD, 0x20		/* flat data */
	.set SEL_C16, 0x28		/* 16-bit code, base = load segment */
	.set SEL_D16, 0x30		/* 16-bit flat data (unreal mode) */
	.set SEL_UC, 0x38 | 3		/* the program: flat code, ring 3 */
	.set SEL_UD, 0x40 | 3		/* the program: flat data, ring 3 */
	.set SEL_TSS, 0x48		/* ring 0 stack for every interrupt */

	.set V_LOG, 0xD0000000		/* the console's text, up to LOG_MAX */
	.set LOG_MAX, 0x00100000
	.set V_STK, 0xE0400000		/* the program's stack top (4 MiB below) */
	.set V_MMIO, 0xF0000000		/* X_MAPPHYS windows (to 0xFF800000) */
	.set V_SCR, 0xFFBFF000		/* scratch page (free-list links) */
	.set V_PT, 0xFFC00000		/* page tables (PD[1023] = PD) */
	.set V_PD, 0xFFFFF000
	.set V_TEXT, 0xB8000		/* the text screen, 80 x 25 */

	.set X_MAPPHYS, 0x6F360001
	.set X_DMABUF, 0x6F360002
	.set X_TSCHZ, 0x6F360003
	.set X_CLOCK, 0x6F360004
	.set X_MAPFILE, 0x6F360005
	.set X_REGION, 0x6F360006
	.set X_DISCARD, 0x6F360007
	.set X_MEMINFO, 0x6F360008
	.set X_TRAP, 0x6F360009
	.set X_ATEXIT, 0x6F360010
	.set X_ENV, 0x6F360012
	.set X_ARGS, 0x6F360013
	.set X_CLOCKHZ, 0x6F360014

	/* regions: 32 bytes each */
	.set RG_START, 0
	.set RG_END, 4
	.set RG_KIND, 8			/* K_ZERO, K_PAT, K_FILE, K_TRAP */
	.set RG_PAT, 12			/* pattern; file: the DOS handle */
	.set RG_FOFF, 16		/* file offset of RG_START */
	.set RG_FLEN, 20		/* file bytes from there (then zeros) */
	.set RG_EVICT, 28		/* 1: clean pages may be dropped */
	.set RG_SIZE, 32
	.set NREG, 32
	.set K_ZERO, 1
	.set K_PAT, 2
	.set K_FILE, 3
	.set K_TRAP, 4
	.set FIFO_N, 16384		/* evictable pages tracked (64 MiB) */

	/* report reasons */
	.set R_EXC, 3			/* CPU exception */
	.set R_SYS, 4			/* unknown system call */
	.set R_EXIT, 5			/* exit() */
	.set R_OOM, 6			/* no frame for a page */

	.set IOSZ, 0x8000

	/* MARK c: a progress mark to port 0xE9 (-DDOSLOAD_MARKS: bring-up only) */
	.macro MARK c
#ifdef DOSLOAD_MARKS
	pushw %ax
	movb $\c, %al
	outb %al, $0xE9
	movb $10, %al
	outb %al, $0xE9
	popw %ax
#endif
	.endm

	.text
	.code16
	.globl start, bss_end
start:
	cld
	movw $bss_start, %di		/* DOS leaves memory past the file as it was */
	movw $bss_end - bss_start, %cx
	xorb %al, %al
	rep stosb
	movw %cs, %ax
	movw %ax, back_seg
	movw %ax, rmc_seg
	movzwl %ax, %eax
	shll $4, %eax
	movl %eax, seg_lin
	MARK 0x61
	call parse_args
	movzwl 0x2C, %eax		/* the environment segment (PSP) */
	shll $4, %eax
	movl %eax, env_lin
	movw $s_con, %di		/* XSPECON=1: the console to port 0xE9 too */
	call env_has
	movb %al, con_on
	movw $s_exit, %di		/* XSPEEXIT=1: the exit code to port 0xEA at the end */
	call env_has
	movb %al, exit_on
	movb $0x4A, %ah			/* keep 64 KiB (a .COM owns all memory) */
	movw $0x1000, %bx
	int $0x21
	movb $0x48, %ah			/* 128 KiB for a 64 KiB-aligned DMA buffer */
	movw $0x2000, %bx
	int $0x21
	jc 1f
	movzwl %ax, %eax
	shll $4, %eax
	addl $0xFFFF, %eax
	andl $~0xFFFF, %eax
	movl %eax, dma_phys
1:	movb $0x48, %ah			/* the evictable-page FIFO (64 KiB) */
	movw $FIFO_N * 4 / 16, %bx
	int $0x21
	jc err_mem
	movzwl %ax, %eax
	shll $4, %eax
	movl %eax, fifo_lin
	smsw %ax			/* V86 (EMM386/JEMM): no raw switch */
	testb $1, %al
	jnz err_v86
	MARK 0x62
	call cpu_check
	MARK 0x63
	call xms_init
	call unreal
	MARK 0x64
	call pg_init
	MARK 0x65
	call load_prog
	MARK 0x66
	movb $3, %ah			/* the cursor: the console goes on from it */
	xorb %bh, %bh
	int $0x10
	movzbl %dh, %eax
	movl %eax, con_row
	movzbl %dl, %eax
	movl %eax, con_col
	movw $msg_run, %dx
	call print
	call unreal
	call calibrate
	call build_idt
	jmp go

/* ------------------------------------------------------------ arguments */


/* parse_args: the program's name (prog_name, NUL-terminated in the PSP), the rest copied to
 * args_buf, NUL-terminated */
parse_args:
	movw $0x81, %si
	movzbw 0x80, %cx		/* the tail's length */
	movw %si, %bx
	addw %cx, %bx
	movb $0, (%bx)			/* (over the CR) */
1:	lodsb				/* blanks */
	testb %al, %al
	jz err_usage
	cmpb $' ', %al
	je 1b
	cmpb $9, %al
	je 1b
	decw %si
	movw %si, prog_name
2:	lodsb				/* the name */
	testb %al, %al
	jz 4f
	cmpb $' ', %al
	je 3f
	cmpb $9, %al
	jne 2b
3:	movb $0, -1(%si)
	jmp 5f
4:	decw %si			/* (the NUL: no arguments) */
5:	lodsb				/* blanks before the arguments */
	cmpb $' ', %al
	je 5b
	cmpb $9, %al
	je 5b
	decw %si
	movw $args_buf, %di
	movw $127, %cx
6:	lodsb
	stosb
	testb %al, %al
	jz 7f
	loop 6b
	movb $0, (%di)
7:	ret

/* ------------------------------------------------------------ CPU */

/* cpu_check: a 486 (EFLAGS.AC toggles: invlpg, bswap) with an FPU; CPUID if EFLAGS.ID
 * toggles, the TSC from it */
cpu_check:
	pushfl
	popl %eax
	movl %eax, %ecx
	xorl $1 << 18, %eax		/* AC */
	pushl %eax
	popfl
	pushfl
	popl %eax
	pushl %ecx
	popfl
	xorl %ecx, %eax
	testl $1 << 18, %eax
	jz err_cpu
	fninit				/* an FPU leaves a zero status word */
	movw $0x5A5A, fpu_sw
	fnstsw fpu_sw
	cmpw $0, fpu_sw
	jne err_fpu
	pushfl
	popl %eax
	movl %eax, %ecx
	xorl $1 << 21, %eax		/* ID: CPUID */
	pushl %eax
	popfl
	pushfl
	popl %eax
	pushl %ecx
	popfl
	xorl %ecx, %eax
	testl $1 << 21, %eax
	jz 1f
	xorl %eax, %eax
	cpuid
	testl %eax, %eax
	jz 1f
	movl $1, %eax
	cpuid
	shrl $4, %edx
	andl $1, %edx
	movb %dl, has_tsc
1:	ret

/* ------------------------------------------------------------ memory */

xms_init:
	movw $0x4300, %ax
	int $0x2F
	cmpb $0x80, %al
	jne err_xms
	pushw %es
	movw $0x4310, %ax
	int $0x2F
	movw %bx, xms_ptr
	movw %es, xms_ptr + 2
	popw %es
	movb $0x03, %ah			/* global A20 on */
	lcallw *xms_ptr
	testw %ax, %ax
	jz err_xms
	movb $0x88, %ah			/* largest free block, KiB (XMS 3) */
	lcallw *xms_ptr
	testl %eax, %eax
	jz err_xms
	movl %eax, xms_kb
	movl %eax, %edx
	movb $0x89, %ah			/* allocate it */
	lcallw *xms_ptr
	testw %ax, %ax
	jz err_xms
	movw %dx, xms_h
	movb $0x0C, %ah			/* lock: DX:BX physical */
	lcallw *xms_ptr
	testw %ax, %ax
	jz err_xms
	shll $16, %edx
	movw %bx, %dx
	movl xms_kb, %eax
	shll $10, %eax
	addl %edx, %eax
	andl $~0xFFF, %eax
	movl %eax, phys_end
	addl $0xFFF, %edx
	andl $~0xFFF, %edx
	movl %edx, phys_next
	movl %edx, phys_lo
	ret

xms_free:
	cmpw $0, xms_h
	je 1f
	movw xms_h, %dx
	movb $0x0D, %ah
	lcallw *xms_ptr
	movw xms_h, %dx
	movb $0x0A, %ah
	lcallw *xms_ptr
	movw $0, xms_h
1:	ret

/* unreal: DS, ES, FS, GS with 4 GiB limits (FS, GS base 0) */
unreal:
	pushf
	cli
	call fill_gdt
	lgdtl gdtr
	movl %cr0, %eax
	orb $1, %al
	movl %eax, %cr0
	jmp 1f
1:	movw $SEL_D16, %bx
	movw %bx, %ds
	movw %bx, %es
	movw %bx, %fs
	movw %bx, %gs
	andb $0xFE, %al
	movl %eax, %cr0
	jmp 2f
2:	movw %cs, %ax
	movw %ax, %ds
	movw %ax, %es
	xorw %ax, %ax
	movw %ax, %fs
	movw %ax, %gs
	popf
	ret

/* fill_gdt: descriptor bases at the load segment, GDTR / IDTR bases */
fill_gdt:
	movl seg_lin, %eax
	movw $gdt + SEL_C32, %bx
	call set_base
	movw $gdt + SEL_D32, %bx
	call set_base
	movw $gdt + SEL_C16, %bx
	call set_base
	movl seg_lin, %eax
	addl $tss, %eax
	movw $gdt + SEL_TSS, %bx
	call set_base
	movb $0x89, gdt + SEL_TSS + 5	/* (not busy: ltr follows) */
	movl seg_lin, %eax
	addl $gdt, %eax
	movl %eax, gdtr + 2
	movl seg_lin, %eax
	addl $idt, %eax
	movl %eax, idtr + 2
	ret
set_base:
	movw %ax, 2(%bx)
	pushl %eax
	shrl $16, %eax
	movb %al, 4(%bx)
	movb %ah, 7(%bx)
	popl %eax
	ret

/* rm_frame -> eax = a zeroed frame from the XMS block (set-up, real mode) */
rm_frame:
	movl phys_next, %eax
	leal 0x1000(%eax), %ecx
	cmpl phys_end, %ecx
	ja err_mem
	movl %ecx, phys_next
	pushl %edi
	pushl %eax
	movl %eax, %edi
	xorl %eax, %eax
	movw $1024, %cx
1:	movl %eax, %fs:(%edi)
	addl $4, %edi
	loop 1b
	popl %eax
	popl %edi
	ret

/* pg_init: the page directory (itself at PD[1023]), the low 4 MiB identity, the scratch
 * page's table; the console's log and the program's stack as zero regions */
pg_init:
	call rm_frame
	movl %eax, pd_phys
	movl %eax, %ebx
	orl $3, %eax
	movl %eax, %fs:1023 * 4(%ebx)	/* recursive */
	/* 0-4 MiB identity (user: the text screen, the DMA buffer) */
	call rm_frame
	movl %eax, %edi
	orl $7, %eax
	movl %eax, %fs:(%ebx)
	xorl %ecx, %ecx
	movl $7, %eax
1:	movl %eax, %fs:(%edi,%ecx,4)
	addl $0x1000, %eax
	incl %ecx
	cmpl $1024, %ecx
	jb 1b
	call rm_frame			/* the table of 0xFF800000 (scratch) */
	orl $3, %eax
	movl %eax, %fs:1022 * 4(%ebx)
	movl $V_LOG, %eax
	movl $V_LOG + LOG_MAX, %edx
	movl $K_ZERO, %ecx
	call rg_add
	movl $V_STK - 0x400000, %eax
	movl $V_STK, %edx
	movl $K_ZERO, %ecx
	call rg_add
	ret

/* rg_add(eax=start, edx=end, ecx=kind) -> bx = the entry (its other fields 0) */
rg_add:
	movzwl nreg, %ebx
	cmpw $NREG, %bx
	jae err_reg
	incw nreg
	shlw $5, %bx
	addw $regions, %bx
	movl %eax, RG_START(%bx)
	movl %edx, RG_END(%bx)
	movl %ecx, RG_KIND(%bx)
	xorl %ecx, %ecx
	movl %ecx, RG_PAT(%bx)
	movl %ecx, RG_FOFF(%bx)
	movl %ecx, RG_FLEN(%bx)
	movl %ecx, RG_EVICT(%bx)
	ret

/* ------------------------------------------------------------ the program */

/* seek(bx=handle, eax=offset) */
seek:
	pushl %eax
	movw %ax, %dx
	shrl $16, %eax
	movw %ax, %cx
	movw $0x4200, %ax
	int $0x21
	popl %eax
	jc err_file
	ret

/* load_prog: the ELF's PT_LOAD segments as file regions (paged in) */
load_prog:
	movw prog_name, %dx
	movw $0x3D00, %ax
	int $0x21
	jc err_file
	MARK 0x67
	movw %ax, prog_fh
	movw %ax, %bx
	movw $52, %cx
	movw $iobuf, %dx
	movb $0x3F, %ah
	int $0x21
	jc err_file
	MARK 0x68
	cmpl $0x464C457F, iobuf
	jne err_elf
	cmpw $3, iobuf + 18		/* EM_386 */
	jne err_elf
	movl iobuf + 24, %eax
	movl %eax, entry
	movzwl iobuf + 44, %eax
	cmpw $16, %ax
	ja err_elf
	movw %ax, phnum
	movl iobuf + 28, %eax
	movw prog_fh, %bx
	call seek
	movw phnum, %cx
	shlw $5, %cx
	movw $phbuf, %dx
	movw prog_fh, %bx
	movb $0x3F, %ah
	int $0x21
	jc err_file
	movw $phbuf, %si
	movw phnum, %cx
1:	pushw %cx
	cmpl $1, (%si)			/* PT_LOAD */
	jne 2f
	movl 8(%si), %eax		/* vaddr */
	cmpl $0x400000, %eax		/* (not in the identity-mapped low 4 MiB) */
	jb err_elf
	movl %eax, %edx
	addl 20(%si), %edx		/* + memsz */
	addl $0xFFF, %edx
	andl $~0xFFF, %edx
	movl $K_FILE, %ecx
	call rg_add
	movzwl prog_fh, %eax
	movl %eax, RG_PAT(%bx)
	movl 4(%si), %eax		/* offset, back to the page's start */
	movl 8(%si), %edi
	andl $0xFFF, %edi
	subl %edi, %eax
	movl %eax, RG_FOFF(%bx)
	movl 16(%si), %eax		/* filesz */
	addl %edi, %eax
	movl %eax, RG_FLEN(%bx)
	andl $~0xFFF, RG_START(%bx)
2:	popw %cx
	addw $32, %si
	loop 1b
	ret

/* calibrate: the TSC across 18 BIOS ticks; without one the clock is the PIT */
calibrate:
	cmpb $0, has_tsc
	jne 1f
	movl $1193182, clock_hz
	ret
1:	sti
	movl %fs:0x46C, %eax
2:	cmpl %fs:0x46C, %eax
	je 2b
	rdtsc
	movl %eax, cal0
	movl %edx, cal0 + 4
	movl %fs:0x46C, %ebx
	addl $18, %ebx
3:	cmpl %ebx, %fs:0x46C
	jb 3b
	rdtsc
	subl cal0, %eax			/* Hz = delta * 1193182 / (18 * 65536) */
	movl $1193182, %ecx
	mull %ecx
	movl $18 * 65536, %ecx
	divl %ecx
	movl %eax, tsc_hz
	movl %eax, clock_hz
	ret

/* build_idt: exception stubs; #PF, the system call, IRQ0 / IRQ7 (at 0x20) */
build_idt:
	xorw %bx, %bx
	movl $idt_stubs, %eax
1:	pushl %eax
	cmpw $0x0E, %bx
	jne 2f
	movl $pf_entry, %eax
2:	cmpw $0x80, %bx
	jne 3f
	movl $sys80, %eax
3:	cmpw $0x20, %bx
	jne 4f
	movl $irq0, %eax
4:	cmpw $0x27, %bx
	jne 5f
	movl $irq_spur, %eax
5:	call 7f
	cmpw $0x80, %bx			/* int $0x80 from ring 3 */
	jne 6f
	movw $0xEE00, 4(%di)
6:	popl %eax
	addl $16, %eax
	incw %bx
	cmpw $256, %bx
	jb 1b
	ret
7:	movw %bx, %di
	shlw $3, %di
	addw $idt, %di
	movw %ax, (%di)
	movw $SEL_C32, 2(%di)
	movw $0x8E00, 4(%di)
	pushl %eax
	shrl $16, %eax
	movw %ax, 6(%di)
	popl %eax
	ret

/* pic_init(bl=master base, bh=master mask): reprogram the master 8259 */
pic_init:
	movb $0x11, %al			/* ICW1: edge, cascade, ICW4 */
	outb %al, $0x20
	outb %al, $0x80
	movb %bl, %al			/* ICW2: vector base */
	outb %al, $0x21
	outb %al, $0x80
	movb $0x04, %al			/* ICW3: slave on IRQ2 */
	outb %al, $0x21
	outb %al, $0x80
	movb $0x01, %al			/* ICW4: 8086 */
	outb %al, $0x21
	outb %al, $0x80
	movb %bh, %al
	outb %al, $0x21
	ret

/* pic_pm: protected mode: master at 0x20, IRQ0 only if the clock needs it; the slave masked */
pic_pm:
	movb $0xFF, %al
	outb %al, $0xA1
	movw $0xFF20, %bx
	cmpb $0, has_tsc
	jne 1f
	movb $0xFE, %bh
1:	jmp pic_init

/* pic_rm: back to the BIOS: master at 0x08, the masks found at start */
pic_rm:
	movb $0x08, %bl
	movb pic1, %bh
	call pic_init
	movb pic2, %al
	outb %al, $0xA1
	ret

/* ------------------------------------------------------------ run */

go:
	cli
	inb $0x21, %al
	movb %al, pic1
	inb $0xA1, %al
	movb %al, pic2
	movw %sp, rm_sp
	call pic_pm
	call fill_gdt
	lgdtl gdtr
	lidtl idtr
	movl %cr0, %eax
	orb $1, %al
	movl %eax, %cr0
	ljmpl $SEL_C32, $pm32

	.code32
pm32:
	movw $SEL_D32, %ax
	movw %ax, %ds
	movw %ax, %fs
	movw %ax, %gs
	movw %ax, %ss
	movl $pm_stack_top, %esp
	movw $SEL_FD, %ax
	movw %ax, %es
	movl pd_phys, %eax
	movl %eax, %cr3
	movl %cr0, %eax
	andl $~0x0C, %eax		/* EM, TS off */
	orl $0x80000022, %eax		/* PG, NE, MP */
	movl %eax, %cr0
	jmp 1f
1:	fninit
	movl entry, %ebx
	call clock_read
	movl %eax, clk_go
	movl %edx, clk_go + 4
	movl $pm_stack_top, tss + 4	/* esp0 / ss0 */
	movl $SEL_D32, tss + 8
	movw $104, tss + 102		/* no I/O bitmap: IOPL rules */
	movw $SEL_TSS, %ax
	ltr %ax
	movw $SEL_UD, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %fs
	movw %ax, %gs
	pushl $SEL_UD			/* ring 3: ss, esp, eflags, cs, eip */
	pushl $V_STK - 16
	pushfl
	popl %eax
	orl $0x3000, %eax		/* IOPL 3 */
	andl $~0x200, %eax
	cmpb $0, %ss:has_tsc
	jne 2f
	orl $0x200, %eax		/* no TSC: the IRQ0 clock runs */
2:	pushl %eax
	pushl $SEL_UC
	pushl %ebx
	iretl

/* ------------------------------------------------------------ clock (DS = loader data) */

/* clock_read -> edx:eax: the TSC, or ticks * 65536 + the PIT's progress in this tick (an
 * IRQ0 pending on a just-wrapped counter counts) */
clock_read:
	cmpb $0, has_tsc
	je 1f
	rdtsc
	ret
1:	pushl %ecx
	pushfl
	cli
	movb $0, %al			/* latch channel 0 */
	outb %al, $0x43
	inb $0x40, %al
	movb %al, %ah
	inb $0x40, %al
	xchgb %ah, %al
	movzwl %ax, %ecx
	negl %ecx
	addl $0x10000, %ecx
	andl $0xFFFF, %ecx		/* elapsed in this tick */
	movb $0x0A, %al			/* IRR: IRQ0 pending? */
	outb %al, $0x20
	inb $0x20, %al
	movl ticks, %eax
	movl ticks + 4, %edx
	testb $1, %al
	jz 2f
	cmpl $0x8000, %ecx		/* pending and the counter just wrapped */
	jae 2f
	addl $1, %eax
	adcl $0, %edx
2:	shldl $16, %eax, %edx
	shll $16, %eax
	addl %ecx, %eax
	adcl $0, %edx
	popfl
	popl %ecx
	ret

irq0:
	pushl %eax
	pushl %ds
	movw $SEL_D32, %ax
	movw %ax, %ds
	addl $1, ticks
	adcl $0, ticks + 4
	movb $0x20, %al
	outb %al, $0x20
	popl %ds
	popl %eax
	iretl

irq_spur:
	iretl

/* ------------------------------------------------------------ paging (PM)
 * DS = loader data, ES = flat; interrupts off. After a PTE change the TLB is flushed whole
 * (CR3 reloaded): [OPTN64] found invlpg with a segment override not honoured by 86Box. */

	.macro FLUSH_TLB
	pushl %eax
	movl %cr3, %eax
	movl %eax, %cr3
	popl %eax
	.endm

/* pte(eax=va) -> edx = flat address of its PTE (the table present) */
	.macro PTE
	movl %eax, %edx
	shrl $12, %edx
	leal V_PT(,%edx,4), %edx
	.endm

/* ensure_pt(eax=va): the page table of va present (CF: no frame) */
ensure_pt:
	pushl %eax
	pushl %ecx
	pushl %edi
	movl %eax, %edi
	shrl $22, %edi
	testl $1, %es:V_PD(,%edi,4)
	jnz 1f
	call frame_alloc
	testl %eax, %eax
	jz 2f
	orl $7, %eax
	movl %eax, %es:V_PD(,%edi,4)
	shll $12, %edi
	addl $V_PT, %edi
	FLUSH_TLB
	xorl %eax, %eax
	movl $1024, %ecx
	rep stosl
1:	clc
	popl %edi
	popl %ecx
	popl %eax
	ret
2:	stc
	popl %edi
	popl %ecx
	popl %eax
	ret

/* map_scr(eax=phys): the scratch page onto a frame */
map_scr:
	orl $3, %eax
	movl %eax, %es:V_PT + (V_SCR >> 12) * 4
	FLUSH_TLB
	ret

/* frame_alloc -> eax = a frame (the free list, the XMS block, an evicted clean file page),
 * 0 if none */
frame_alloc:
	movl free_head, %eax
	testl %eax, %eax
	jz 1f
	pushl %eax
	call map_scr
	movl %es:V_SCR, %eax
	movl %eax, free_head
	popl %eax
	decl nfree
	ret
1:	movl phys_next, %eax
	cmpl phys_end, %eax
	jae 2f
	addl $0x1000, phys_next
	ret
2:	pushl %ebx
	pushl %ecx
	pushl %edx
	movl fifo_cnt, %ecx		/* second chance: at most one lap */
	shll $1, %ecx
3:	cmpl $0, fifo_cnt
	je 6f
	movl fifo_head, %ebx
	movl fifo_lin, %eax
	movl %es:(%eax,%ebx,4), %eax	/* va */
	incl %ebx
	andl $FIFO_N - 1, %ebx
	movl %ebx, fifo_head
	decl fifo_cnt
	PTE
	movl %es:(%edx), %ebx
	testl $1, %ebx
	jz 3b				/* (gone already: discarded) */
	testl $0x40, %ebx		/* written: it stays, and leaves the FIFO */
	jnz 3b
	testl $0x20, %ebx		/* accessed: once more around */
	jz 4f
	decl %ecx
	js 4f
	andl $~0x20, %es:(%edx)
	FLUSH_TLB
	call fifo_push
	jmp 3b
4:	movl $0, %es:(%edx)
	FLUSH_TLB
	andl $~0xFFF, %ebx
	movl %ebx, %eax
	incl n_evict
	jmp 7f
6:	xorl %eax, %eax
7:	popl %edx
	popl %ecx
	popl %ebx
	ret

/* frame_free(eax=phys) */
frame_free:
	pushl %eax
	call map_scr
	movl free_head, %eax
	movl %eax, %es:V_SCR
	popl %eax
	movl %eax, free_head
	incl nfree
	ret

/* fifo_push(eax=va): an evictable page */
fifo_push:
	pushl %ebx
	pushl %ecx
	cmpl $FIFO_N, fifo_cnt
	jae 1f
	movl fifo_head, %ebx
	addl fifo_cnt, %ebx
	andl $FIFO_N - 1, %ebx
	movl fifo_lin, %ecx
	movl %eax, %es:(%ecx,%ebx,4)
	incl fifo_cnt
1:	popl %ecx
	popl %ebx
	ret

/* rg_find(eax=va) -> ebx = the region (newest first), CF if none */
rg_find:
	pushl %ecx
	movzwl nreg, %ecx
	movl %ecx, %ebx
	shll $5, %ebx
	addl $regions, %ebx
1:	subl $RG_SIZE, %ebx
	decl %ecx
	js 2f
	cmpl RG_START(%ebx), %eax
	jb 1b
	cmpl RG_END(%ebx), %eax
	jae 1b
	clc
	popl %ecx
	ret
2:	stc
	popl %ecx
	ret

/* page_in(eax=va): map and fill the page (and, for files, the next ones of the cluster while
 * free frames last); CF: no region, a trap, or no frame */
page_in:
	pushal
	andl $~0xFFF, %eax
	call rg_find
	jc 9f
	cmpl $K_TRAP, RG_KIND(%ebx)
	je 9f
	call ensure_pt
	jc 8f
	PTE
	testl $1, %es:(%edx)
	jnz 7f				/* (a cluster brought it in) */
	cmpl $K_FILE, RG_KIND(%ebx)
	je 10f
	call frame_alloc
	testl %eax, %eax
	jz 8f
	orl $7, %eax
	movl %eax, %es:(%edx)
	movl 28(%esp), %eax		/* va (pushal's eax) */
	andl $~0xFFF, %eax
	FLUSH_TLB
	movl %eax, %edi
	xorl %eax, %eax
	cmpl $K_PAT, RG_KIND(%ebx)
	jne 1f
	movl RG_PAT(%ebx), %eax
1:	movl $1024, %ecx
	rep stosl
	incl n_anon
7:	clc
	popal
	ret
8:	movl $1, pf_oom
9:	stc
	popal
	ret

	/* a file page: read up to IOSZ from its offset, map the pages */
10:	movl %eax, %esi			/* va */
	subl RG_START(%ebx), %eax	/* offset in the region */
	movl RG_FLEN(%ebx), %ecx
	subl %eax, %ecx			/* file bytes left (<= 0: zeros) */
	jg 11f
	xorl %ecx, %ecx
	jmp 12f
11:	cmpl $IOSZ, %ecx
	jbe 1f
	movl $IOSZ, %ecx
1:	movl RG_FOFF(%ebx), %edx
	addl %eax, %edx
	movl %edx, rmc_off
	movl %ecx, rmc_len
	movl RG_PAT(%ebx), %eax
	movw %ax, rmc_fh
	movl $rm_pread, %eax
	call rm_call
	movl rmc_ret, %ecx		/* bytes read */
12:	movl %ecx, pi_have
	movl $0, pi_off
	/* the faulting page always, the others only while frames last unevicted */
13:	call frame_alloc
	testl %eax, %eax
	jz 20f
	pushl %eax
	movl %esi, %eax
	call ensure_pt
	jc 21f
	PTE
	popl %eax
	orl $7, %eax
	movl %eax, %es:(%edx)
	FLUSH_TLB
	movl %esi, %edi			/* copy 4 KiB (or what was read), then zeros */
	movl pi_have, %eax
	subl pi_off, %eax
	jg 1f
	xorl %eax, %eax
1:	cmpl $0x1000, %eax
	jbe 2f
	movl $0x1000, %eax
2:	movl %eax, %ecx
	pushl %esi
	movl $iobuf, %esi
	addl pi_off, %esi
	rep movsb			/* (DS = loader: iobuf) */
	popl %esi
	movl $0x1000, %ecx
	subl %eax, %ecx
	xorl %eax, %eax
	rep stosb
	incl n_filein
	cmpl $0, RG_EVICT(%ebx)
	je 3f
	movl %esi, %eax
	call fifo_push
3:	addl $0x1000, pi_off		/* the next page of the cluster? */
	addl $0x1000, %esi
	movl pi_off, %eax
	cmpl pi_have, %eax
	jae 7b
	cmpl RG_END(%ebx), %esi
	jae 7b
	movl free_head, %eax		/* only from free frames */
	orl %eax, %eax
	jnz 4f
	movl phys_next, %eax
	cmpl phys_end, %eax
	jae 7b
4:	movl %esi, %eax
	call ensure_pt
	jc 7b
	PTE
	testl $1, %es:(%edx)
	jnz 7b
	jmp 13b
20:	cmpl $0, pi_off
	je 8b
	jmp 7b
21:	popl %eax
	jmp 8b

/* discard(eax=start, edx=end): present pages dropped, their frames freed */
discard:
	pushal
	andl $~0xFFF, %eax
1:	cmpl %edx, %eax
	jae 5f
	movl %eax, %ecx
	shrl $22, %ecx
	testl $1, %es:V_PD(,%ecx,4)
	jz 4f
	pushl %edx
	PTE
	movl %es:(%edx), %ebx
	testl $1, %ebx
	jz 3f
	movl $0, %es:(%edx)
	FLUSH_TLB
	pushl %eax
	movl %ebx, %eax
	andl $~0xFFF, %eax
	call frame_free
	popl %eax
3:	popl %edx
	addl $0x1000, %eax
	jmp 1b
4:	addl $0x400000, %eax		/* no table: the whole 4 MiB is empty */
	andl $~0x3FFFFF, %eax
	jmp 1b
5:	popal
	ret

/* pf_entry: #PF: page in, or end the run as an exception */
pf_entry:
	pushal
	pushl %ds
	pushl %es
	movw $SEL_D32, %ax
	movw %ax, %ds
	movw $SEL_FD, %ax
	movw %ax, %es
	incl n_pf
	testb $1, 40(%esp)		/* present: a protection fault */
	jnz 1f
	movl %cr2, %eax
	call page_in
	jc 1f
	popl %es
	popl %ds
	popal
	addl $4, %esp			/* the error code */
	iretl
1:	movl 40(%esp), %eax
	movl %eax, r_err
	movl 44(%esp), %eax
	movl %eax, r_eip
	movl %cr2, %eax
	movl %eax, r_cr2
	movl $14, r_vec
	movl $R_EXC, r_reason
	cmpl $0, pf_oom
	je finish
	movl $R_OOM, r_reason
	jmp finish

/* ------------------------------------------------------------ real-mode calls */

/* rm_call(eax = 16-bit routine): run it in real mode with the BIOS interrupts back, then
 * return here (PM, paging); interrupts off on entry */
rm_call:
	pushal
	pushl %ds
	pushl %es
	pushl %fs
	pushl %gs
	movw %ax, rmc_fn
	movl %esp, rmc_esp
	movw %ss, rmc_ss
	movw $SEL_D32, %ax
	movw %ax, %ss
	movl $rmc_stack_top, %esp
	movl %cr0, %eax			/* paging off (this code is identity-mapped) */
	andl $0x7FFFFFFF, %eax
	movl %eax, %cr0
	ljmp $SEL_C16, $1f
	.code16
1:	movw $SEL_D16, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %fs
	movw %ax, %gs
	movw %ax, %ss
	movl %cr0, %eax
	andb $0xFE, %al
	movl %eax, %cr0
	.byte 0xEA			/* jmp far rmc_seg:2f */
	.word 2f
rmc_seg:
	.word 0
2:	movw %cs, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %ss
	movw rm_sp, %sp
	xorw %ax, %ax
	movw %ax, %fs
	movw %ax, %gs
	lidtl rm_idtr
	call pic_rm
	inb $0x21, %al			/* but not the keyboard: its bytes stay in the 8042 */
	orb $2, %al
	outb %al, $0x21
	movl %fs:0x46C, %eax
	movl %eax, rmc_t0
	sti
	callw *rmc_fn
	movb $0x03, %ah			/* A20 on again (DOS or the BIOS may have turned it */
	lcallw *xms_ptr			/* off; paging needs it) */
	cli
	movl %fs:0x46C, %eax		/* BIOS ticks meanwhile: the PM clock's */
	subl rmc_t0, %eax
	addl %eax, ticks
	adcl $0, ticks + 4
	call pic_pm
	call fill_gdt
	lgdtl gdtr
	lidtl idtr
	movl %cr0, %eax
	orb $1, %al
	movl %eax, %cr0
	ljmpl $SEL_C32, $3f
	.code32
3:	movw $SEL_D32, %ax
	movw %ax, %ds
	movw %ax, %ss
	movl $rmc_stack_top, %esp
	movl %cr0, %eax
	orl $0x80000000, %eax
	movl %eax, %cr0
	jmp 4f
4:	andb $~2, gdt + SEL_TSS + 5	/* TR again (busy bit cleared) */
	movw $SEL_TSS, %ax
	ltr %ax
	movw $SEL_FD, %ax		/* (the saved ES comes back below) */
	movw %ax, %es
	lssl rmc_esp, %esp
	popl %gs
	popl %fs
	popl %es
	popl %ds
	popal
	ret

	.code16
/* the real-mode routines rm_call runs: rmc_fh, rmc_off, rmc_len, rmc_mode in; rmc_ret out
 * (-1 for an error); the data through iobuf */

/* rm_pread: seek rmc_fh to rmc_off, read rmc_len into iobuf */
rm_pread:
	movw rmc_fh, %bx
	movl rmc_off, %eax
	movw %ax, %dx
	shrl $16, %eax
	movw %ax, %cx
	movw $0x4200, %ax
	int $0x21
	jc 1f
rm_read:
	movw rmc_fh, %bx
	movw rmc_len, %cx
	movw $iobuf, %dx
	movb $0x3F, %ah
	int $0x21
	jc 1f
	movzwl %ax, %eax
	movl %eax, rmc_ret
	ret
1:	movl $-1, rmc_ret
	ret

/* rm_write: rmc_len bytes of iobuf to rmc_fh */
rm_write:
	movw rmc_fh, %bx
	movw rmc_len, %cx
	movw $iobuf, %dx
	movb $0x40, %ah
	int $0x21
	jc 1b
	movzwl %ax, %eax
	movl %eax, rmc_ret
	ret

/* rm_open: the path in iobuf, rmc_mode 0 read, 1 write (created, truncated), 2 read-write */
rm_open:
	movw $iobuf, %dx
	cmpl $1, rmc_mode
	je 2f
	movb $0x3D, %ah
	movb rmc_mode, %al
	int $0x21
	jc 1b
3:	movzwl %ax, %eax
	movl %eax, rmc_ret
	ret
2:	movb $0x3C, %ah
	xorw %cx, %cx
	int $0x21
	jc 1b
	jmp 3b

/* rm_close: rmc_fh */
rm_close:
	movw rmc_fh, %bx
	movb $0x3E, %ah
	int $0x21
	jc 1b
	movl $0, rmc_ret
	ret

/* rm_seek: rmc_fh to rmc_off from rmc_mode (0 start, 1 here, 2 end) */
rm_seek:
	movw rmc_fh, %bx
	movl rmc_off, %eax
	movw %ax, %dx
	shrl $16, %eax
	movw %ax, %cx
	movb $0x42, %ah
	movb rmc_mode, %al
	int $0x21
	jc 1b
	shll $16, %edx
	movw %ax, %dx
	movl %edx, rmc_ret
	ret

/* rm_mkdir: the path in iobuf */
rm_mkdir:
	movw $iobuf, %dx
	movb $0x39, %ah
	int $0x21
	jc 1b
	movl $0, rmc_ret
	ret

/* rm_dup: rmc_fh duplicated */
rm_dup:
	movw rmc_fh, %bx
	movb $0x45, %ah
	int $0x21
	jc 1b
	jmp 3b

	.code32
/* ------------------------------------------------------------ system calls */

/* sys80: a system call from ring 3: eax the number, the arguments above a return address on
 * the program's stack (copied to sc_a0..3), the result in eax (frame: ebp+36 eax, +40 eip,
 * +48 eflags, +52 the program's esp) */
sys80:
	pushal
	pushl %ds
	pushl %es
	movl %esp, %ebp
	movw $SEL_D32, %ax
	movw %ax, %ds
	movw $SEL_FD, %ax
	movw %ax, %es
	movl 52(%ebp), %esi		/* the program's esp: return, a0, a1, a2, a3 */
	movl %es:4(%esi), %eax
	movl %eax, sc_a0
	movl %es:8(%esi), %eax
	movl %eax, sc_a1
	movl %es:12(%esi), %eax
	movl %eax, sc_a2
	movl %es:16(%esi), %eax
	movl %eax, sc_a3
	movl 36(%ebp), %eax
	cmpl $3, %eax
	je sys_read
	cmpl $4, %eax
	je sys_write
	cmpl $5, %eax
	je sys_open
	cmpl $6, %eax
	je sys_close
	cmpl $19, %eax
	je sys_lseek
	cmpl $136, %eax
	je sys_mkdir
	cmpl $1, %eax
	je sys_exit
	cmpl $X_CLOCK, %eax
	je sys_clock
	cmpl $X_CLOCKHZ, %eax
	je sys_clockhz
	cmpl $X_MAPPHYS, %eax
	je sys_mapphys
	cmpl $X_DMABUF, %eax
	je sys_dmabuf
	cmpl $X_TSCHZ, %eax
	je sys_tschz
	cmpl $X_MAPFILE, %eax
	je sys_mapfile
	cmpl $X_REGION, %eax
	je sys_region
	cmpl $X_DISCARD, %eax
	je sys_discard
	cmpl $X_MEMINFO, %eax
	je sys_meminfo
	cmpl $X_TRAP, %eax
	je sys_trap
	cmpl $X_ATEXIT, %eax
	je sys_atexit
	cmpl $X_ENV, %eax
	je sys_env
	cmpl $X_ARGS, %eax
	je sys_args
	movl %eax, r_sys
	movl $R_SYS, r_reason
	jmp finish
sys_ret:
	movl %eax, 36(%ebp)
	andl $~1, 48(%ebp)
	popl %es
	popl %ds
	popal
	iretl

sys_tschz:
	movl tsc_hz, %eax
	jmp sys_ret

sys_clockhz:
	movl clock_hz, %eax
	jmp sys_ret

sys_clock:
	call clock_read
	movl %edx, 28(%ebp)		/* (pushal's edx) */
	jmp sys_ret

sys_atexit:
	movl sc_a0, %eax
	movl %eax, atexit_fn
	xorl %eax, %eax
	jmp sys_ret

sys_env:
	movl env_lin, %eax
	jmp sys_ret

sys_args:
	movl seg_lin, %eax
	addl $args_buf, %eax
	jmp sys_ret

sys_dmabuf:
	movl dma_phys, %eax
	jmp sys_ret

sys_meminfo:
	movl phys_end, %eax
	subl phys_next, %eax
	shrl $12, %eax
	addl nfree, %eax
	addl fifo_cnt, %eax
	jmp sys_ret

/* sys_mapfile(virt, fd, offset, len): a region of the file's bytes, through a handle of its
 * own (DOS function 45h), its clean pages evictable */
sys_mapfile:
	movl sc_a1, %eax
	movw %ax, rmc_fh
	movl $rm_dup, %eax
	call rm_call
	movl rmc_ret, %eax
	cmpl $-1, %eax
	je sys_ret
	movl sc_a0, %eax
	movl %eax, %edx
	addl sc_a3, %edx
	addl $0xFFF, %edx
	andl $~0xFFF, %edx
	andl $~0xFFF, %eax
	call discard
	pushl %ebx
	call rg_add32
	movl $K_FILE, RG_KIND(%ebx)
	movl rmc_ret, %eax
	movl %eax, RG_PAT(%ebx)
	movl sc_a2, %eax
	movl %eax, RG_FOFF(%ebx)
	movl sc_a3, %eax
	movl %eax, RG_FLEN(%ebx)
	movl $1, RG_EVICT(%ebx)
	popl %ebx
	xorl %eax, %eax
	jmp sys_ret

/* sys_region(virt, len, pattern): the whole pages inside the range */
sys_region:
	movl sc_a0, %eax
	movl %eax, %edx
	addl sc_a1, %edx
	andl $~0xFFF, %edx
	addl $0xFFF, %eax
	andl $~0xFFF, %eax
	call discard
	pushl %ebx
	call rg_add32
	movl $K_PAT, RG_KIND(%ebx)
	movl sc_a2, %ecx
	movl %ecx, RG_PAT(%ebx)
	popl %ebx
	xorl %eax, %eax
	jmp sys_ret

/* sys_trap(virt, len): whole pages; a touch there ends the run */
sys_trap:
	movl sc_a0, %eax
	movl %eax, %edx
	addl sc_a1, %edx
	andl $~0xFFF, %edx
	addl $0xFFF, %eax
	andl $~0xFFF, %eax
	call discard
	pushl %ebx
	call rg_add32
	movl $K_TRAP, RG_KIND(%ebx)
	popl %ebx
	xorl %eax, %eax
	jmp sys_ret

/* sys_discard(virt, len) */
sys_discard:
	movl sc_a0, %eax
	movl %eax, %edx
	addl sc_a1, %edx
	addl $0xFFF, %eax		/* whole pages inside the range only */
	andl $~0xFFF, %eax
	andl $~0xFFF, %edx
	call discard
	xorl %eax, %eax
	jmp sys_ret

/* rg_add32(eax=start, edx=end) -> ebx = a new region (PM) */
rg_add32:
	movzwl nreg, %ebx
	cmpw $NREG, %bx
	jae 1f
	incw nreg
	shll $5, %ebx
	addl $regions, %ebx
	movl %eax, RG_START(%ebx)
	movl %edx, RG_END(%ebx)
	xorl %eax, %eax
	movl %eax, RG_KIND(%ebx)
	movl %eax, RG_PAT(%ebx)
	movl %eax, RG_FOFF(%ebx)
	movl %eax, RG_FLEN(%ebx)
	movl %eax, RG_EVICT(%ebx)
	ret
1:	movl $R_SYS, r_reason
	movl $-1, r_sys
	jmp finish

/* sys_mapphys(phys, len): uncached 4 KiB pages (PCD | PWT) */
sys_mapphys:
	movl sc_a0, %esi		/* phys */
	movl sc_a1, %ecx		/* len */
	movl %esi, %eax
	andl $0xFFF, %eax
	addl %eax, %ecx
	addl $0xFFF, %ecx
	shrl $12, %ecx			/* pages */
	movl mmio_next, %eax
	movl %ecx, %edx
	shll $12, %edx
	addl %eax, %edx
	jc 3f
	cmpl $V_SCR & ~0x3FFFFF, %edx
	ja 3f
	movl %edx, mmio_next
	pushl %eax
	movl %eax, %edi
	andl $~0xFFF, %esi
1:	movl %edi, %eax
	call ensure_pt
	jc 2f
	PTE
	movl %esi, %eax
	orl $0x1F, %eax			/* present, writable, user, PWT, PCD */
	movl %eax, %es:(%edx)
	FLUSH_TLB
	addl $0x1000, %edi
	addl $0x1000, %esi
	loop 1b
	popl %eax
	movl sc_a0, %edx
	andl $0xFFF, %edx
	addl %edx, %eax
	jmp sys_ret
2:	popl %eax
3:	xorl %eax, %eax
	jmp sys_ret

sys_exit:
	movl sc_a0, %eax
	movl %eax, r_code
	movl $R_EXIT, r_reason
	jmp finish

/* sys_mkdir(path) */
sys_mkdir:
	call path_in
	movl $rm_mkdir, %eax
	call rm_call
	movl rmc_ret, %eax
	jmp sys_ret

/* path_in: the path at sc_a0 (at most 127 bytes) copied to iobuf */
path_in:
	movl sc_a0, %esi
	movl $iobuf, %edi
	movl $127, %ecx
1:	movb %es:(%esi), %al
	movb %al, (%edi)
	incl %esi
	incl %edi
	testb %al, %al
	jz 2f
	loop 1b
	movb $0, (%edi)
2:	ret

/* sys_open(path, flags) */
sys_open:
	call path_in
	movl sc_a1, %eax
	andl $3, %eax
	movl %eax, rmc_mode
	movl $rm_open, %eax
	call rm_call
	movl rmc_ret, %eax
	jmp sys_ret

sys_close:
	movl sc_a0, %eax
	movw %ax, rmc_fh
	movl $rm_close, %eax
	call rm_call
	movl rmc_ret, %eax
	jmp sys_ret

sys_lseek:
	movl sc_a0, %eax
	movw %ax, rmc_fh
	movl sc_a1, %eax
	movl %eax, rmc_off
	movl sc_a2, %eax
	movl %eax, rmc_mode
	movl $rm_seek, %eax
	call rm_call
	movl rmc_ret, %eax
	jmp sys_ret

/* sys_read(fd, buf, n): through iobuf, IOSZ at a time, until a short read */
sys_read:
	movl $0, sc_done
	movl sc_a0, %eax
	movw %ax, rmc_fh
1:	movl sc_a2, %ecx
	subl sc_done, %ecx
	jz 3f
	cmpl $IOSZ, %ecx
	jbe 2f
	movl $IOSZ, %ecx
2:	movl %ecx, rmc_len
	movl $rm_read, %eax
	call rm_call
	movl rmc_ret, %ecx
	cmpl $-1, %ecx
	je 4f
	jecxz 3f
	movl sc_a1, %edi
	addl sc_done, %edi
	addl %ecx, sc_done
	movl $iobuf, %esi
	pushl %ecx
	rep movsb			/* (may page the program's buffer in) */
	popl %ecx
	cmpl rmc_len, %ecx
	je 1b
3:	movl sc_done, %eax
	jmp sys_ret
4:	cmpl $0, sc_done
	jne 3b
	movl $-1, %eax
	jmp sys_ret

/* sys_write(fd, buf, n): fd 1 and 2 the console, else through iobuf to DOS */
sys_write:
	movl sc_a0, %eax
	cmpl $1, %eax
	je 5f
	cmpl $2, %eax
	je 5f
	movw %ax, rmc_fh
	movl $0, sc_done
1:	movl sc_a2, %ecx
	subl sc_done, %ecx
	jz 3f
	cmpl $IOSZ, %ecx
	jbe 2f
	movl $IOSZ, %ecx
2:	movl %ecx, rmc_len
	movl sc_a1, %esi
	addl sc_done, %esi
	movl $iobuf, %edi
	pushl %ds
	pushl %es
	popl %ds			/* ds flat, es loader */
	movw $SEL_D32, %ax
	movw %ax, %es
	rep movsb
	movw $SEL_FD, %ax
	movw %ax, %es
	popl %ds
	movl $rm_write, %eax
	call rm_call
	movl rmc_ret, %ecx
	cmpl $-1, %ecx
	je 4f
	addl %ecx, sc_done
	cmpl rmc_len, %ecx
	je 1b
3:	movl sc_done, %eax
	jmp sys_ret
4:	cmpl $0, sc_done
	jne 3b
	movl $-1, %eax
	jmp sys_ret
5:	movl sc_a1, %esi
	movl sc_a2, %ecx
	jecxz 7f
6:	movb %es:(%esi), %al
	call con_putc
	incl %esi
	loop 6b
7:	movl sc_a2, %eax
	jmp sys_ret

/* con_putc(al): the console: LOG.TXT's buffer, port 0xE9 with XSPECON=1, the text screen */
con_putc:
	pushl %eax
	pushl %ecx
	pushl %edi
	cmpb $0, con_on
	je 1f
	outb %al, $0xE9
1:	movl log_pos, %edi
	cmpl $LOG_MAX, %edi
	jae 2f
	movb %al, %es:V_LOG(%edi)
	incl log_pos
2:	cmpb $13, %al
	je 9f
	cmpb $10, %al
	je 5f
	movl con_row, %edi		/* a character at the cursor */
	imull $80, %edi, %edi
	addl con_col, %edi
	movb %al, %es:V_TEXT(,%edi,2)
	movb $7, %es:V_TEXT + 1(,%edi,2)
	incl con_col
	cmpl $80, con_col
	jb 9f
5:	movl $0, con_col		/* a new line, scrolling at the bottom */
	incl con_row
	cmpl $25, con_row
	jb 9f
	movl $24, con_row
	pushl %esi
	pushl %ds
	pushl %es
	popl %ds
	movl $V_TEXT + 160, %esi
	movl $V_TEXT, %edi
	movl $24 * 40, %ecx
	rep movsl
	movl $0x07200720, %eax
	movl $40, %ecx
	rep stosl
	popl %ds
	popl %esi
9:	popl %edi
	popl %ecx
	popl %eax
	ret

/* exceptions: [esp] the vector, the error code, eip, cs, eflags */
exc_common:
	movw $SEL_D32, %bx
	movw %bx, %ds
	movl (%esp), %eax
	movl %eax, r_vec
	movl 4(%esp), %eax
	movl %eax, r_err
	movl 8(%esp), %eax
	movl %eax, r_eip
	movl %cr2, %eax
	movl %eax, r_cr2
	movl $R_EXC, r_reason
	jmp finish

/* atexit_tramp(eax=fn): runs in the flat code segment: the program's segments, a near call,
 * back to the loader */
atexit_tramp:
	movw $SEL_FD, %bx
	movw %bx, %ds
	movw %bx, %es
	cld
	call *%eax
	lretl

/* finish: back to real mode (from any 32-bit state) */
finish:
	cli
	movw $SEL_D32, %ax
	movw %ax, %ds
	movw $SEL_FD, %ax
	movw %ax, %es
	call clock_read
	movl %eax, clk_end
	movl %edx, clk_end + 4
	movw $SEL_D32, %ax
	movw %ax, %ss
	movl $pm_stack_top, %esp
	movl atexit_fn, %eax		/* X_ATEXIT: once (a fault in it ends here) */
	testl %eax, %eax
	jz 1f
	movl $0, atexit_fn
	movl seg_lin, %ecx
	addl $atexit_tramp, %ecx
	movl %ecx, far_ptr
	movw $SEL_FC, far_ptr + 4
	/* on this loader's stack, flat: the program's stack pages may not be present, and a
	 * page fault in ring 0 on its own stack is a triple fault */
	movl seg_lin, %ecx
	addl $pm_stack_top, %ecx
	movw $SEL_FD, %bx
	movw %bx, %ss
	movl %ecx, %esp
	lcalll *far_ptr
	movw $SEL_D32, %ax
	movw %ax, %ds
	movw %ax, %ss
	movl $pm_stack_top, %esp
1:	movw $SEL_D32, %ax
	movw %ax, %es
	movl %cr0, %eax
	andl $0x7FFFFFFF, %eax
	movl %eax, %cr0
	ljmp $SEL_C16, $pm16

	.code16
pm16:
	movw $SEL_D16, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %fs
	movw %ax, %gs
	movw %ax, %ss
	movl %cr0, %eax
	andb $0xFE, %al
	movl %eax, %cr0
	.byte 0xEA			/* jmp far back_seg:rm_back */
	.word rm_back
back_seg:
	.word 0
rm_back:
	movw %cs, %ax
	movw %ax, %ds
	movw %ax, %es
	movw %ax, %ss
	movw rm_sp, %sp
	xorw %ax, %ax
	movw %ax, %fs
	movw %ax, %gs
	lidtl rm_idtr
	call pic_rm
	sti
	movb $2, %ah			/* the BIOS cursor where the console left it */
	xorb %bh, %bh
	movb con_row, %dh
	movb con_col, %dl
	int $0x10
	jmp report

/* ------------------------------------------------------------ report */

report:
	movl phys_next, %eax		/* frames ever taken from the block */
	subl phys_lo, %eax
	shrl $12, %eax
	movl %eax, n_frames_used
	movw $name_log, %dx		/* LOG.TXT */
	movl $V_LOG, %esi
	movl log_pos, %ecx
	call write_file
	cmpb $0, con_on			/* (the report on a line of its own) */
	je 1f
	movb $10, %al
	outb %al, $0xE9
1:	movw $rep_tab, %si
2:	movw (%si), %dx
	testw %dx, %dx
	jz 5f
	call print
	movw 2(%si), %bx
	movl 4(%bx), %eax
	cmpw $8, 4(%si)
	jne 3f
	call hex32
3:	movl (%bx), %eax
	call hex32
	movw $msg_nl, %dx
	call print
	addw $6, %si
	jmp 2b
5:	movw prog_fh, %bx
	movb $0x3E, %ah
	int $0x21
	call xms_free
	movb $0x4C, %ah			/* the program's exit code, or 0x80 + the reason */
	movb r_code, %al
	cmpl $R_EXIT, r_reason
	je 6f
	movb r_reason, %al
	orb $0x80, %al
6:	cmpb $0, exit_on		/* (an emulator's exit port: 86Box with [OPTN64]'s patch) */
	je 7f
	outb %al, $0xEA
7:	int $0x21

/* v2p_rm(eax=virtual) -> eax = physical or 0 (not present), ecx = bytes left in its page
 * (real mode, after the run: walks the tables) */
v2p_rm:
	pushl %ebx
	pushl %edx
	movl %eax, %edx
	movl %eax, %ebx
	shrl $22, %ebx
	movl pd_phys, %ecx
	movl %fs:(%ecx,%ebx,4), %ebx
	testl $1, %ebx
	jz 1f
	andl $~0xFFF, %ebx
	movl %edx, %ecx
	shrl $12, %ecx
	andl $1023, %ecx
	movl %fs:(%ebx,%ecx,4), %ebx
	testl $1, %ebx
	jz 1f
	andl $~0xFFF, %ebx
	movl %edx, %eax
	andl $0xFFF, %eax
	addl %ebx, %eax
	jmp 2f
1:	xorl %eax, %eax
2:	movl %edx, %ecx
	andl $0xFFF, %ecx
	negl %ecx
	addl $0x1000, %ecx
	popl %edx
	popl %ebx
	ret

/* copy_lo(esi=virtual, di=buffer here, ecx=bytes): absent pages give zeros */
copy_lo:
	pushal
	call unreal
	movzwl %di, %edi
	addl seg_lin, %edi
	movl %ecx, %edx
1:	testl %edx, %edx
	jz 5f
	movl %esi, %eax
	pushl %ecx
	call v2p_rm
	movl %ecx, %ebx
	popl %ecx
	cmpl %edx, %ebx
	jbe 2f
	movl %edx, %ebx
2:	pushl %esi
	pushw %es
	pushw %ds
	xorw %cx, %cx
	movw %cx, %es
	movw %cx, %ds
	movl %ebx, %ecx
	testl %eax, %eax
	jz 3f
	movl %eax, %esi
	.byte 0x67			/* addr32 rep movsb */
	rep movsb
	jmp 4f
3:	xorb %al, %al
	.byte 0x67			/* addr32 rep stosb */
	rep stosb
4:	popw %ds
	popw %es
	popl %esi
	addl %ebx, %esi
	subl %ebx, %edx
	jmp 1b
5:	popal
	ret

/* write_file(dx=name, esi=virtual, ecx=bytes) */
write_file:
	pushl %esi
	pushl %ecx
	movb $0x3C, %ah
	xorw %cx, %cx
	int $0x21
	popl %ecx
	popl %esi
	jc 4f
	movw %ax, %bx
1:	testl %ecx, %ecx
	jz 3f
	movl %ecx, %edx
	cmpl $IOSZ, %edx
	jbe 2f
	movl $IOSZ, %edx
2:	pushl %ecx
	pushl %edx
	movl %edx, %ecx
	movw $iobuf, %di
	call copy_lo
	popl %edx
	pushl %edx
	movw %dx, %cx
	movw $iobuf, %dx
	movb $0x40, %ah
	int $0x21
	popl %edx
	popl %ecx
	addl %edx, %esi
	subl %edx, %ecx
	jmp 1b
3:	movb $0x3E, %ah
	int $0x21
4:	ret

/* hex32(eax): eight hex digits to stdout (and port 0xE9 with XSPECON=1) */
hex32:
	pushl %eax
	pushw %cx
	pushw %dx
	movw $8, %cx
1:	roll $4, %eax
	pushl %eax
	andb $15, %al
	addb $'0', %al
	cmpb $'9', %al
	jbe 2f
	addb $'A' - '0' - 10, %al
2:	cmpb $0, con_on
	je 3f
	outb %al, $0xE9
3:	movb %al, %dl
	movb $2, %ah
	int $0x21
	popl %eax
	loop 1b
	popw %dx
	popw %cx
	popl %eax
	ret

/* print(dx='$'-terminated): to stdout, and port 0xE9 with XSPECON=1 */
print:
	cmpb $0, con_on
	je 3f
	pushw %si
	pushw %ax
	movw %dx, %si
1:	movb (%si), %al
	cmpb $'$', %al
	je 2f
	outb %al, $0xE9
	incw %si
	jmp 1b
2:	popw %ax
	popw %si
3:	movb $9, %ah
	int $0x21
	ret

/* env_has(di = "NAME=value", NUL) -> al = 1 if the DOS environment has that string */
env_has:
	pushw %ds
	pushw %si
	pushw %bx
	movw %di, %bx
	movw 0x2C, %ax
	movw %ax, %ds
	xorw %si, %si
	movb $0, %ah
1:	cmpb $0, (%si)			/* the end of the block */
	je 5f
	movw %bx, %di
	pushw %si
2:	movb %cs:(%di), %al
	testb %al, %al
	jz 3f
	cmpb (%si), %al
	jne 4f
	incw %si
	incw %di
	jmp 2b
3:	popw %si
	movb $1, %ah
	jmp 5f
4:	popw %si
6:	lodsb				/* the next string */
	testb %al, %al
	jnz 6b
	jmp 1b
5:	movb %ah, %al
	popw %bx
	popw %si
	popw %ds
	ret

fail:	call print
	call xms_free
	movw $0x4C02, %ax
	int $0x21
err_usage:
	movw $msg_usage, %dx
	jmp fail
err_v86:
	movw $msg_v86, %dx
	jmp fail
err_cpu:
	movw $msg_cpu, %dx
	jmp fail
err_fpu:
	movw $msg_fpu, %dx
	jmp fail
err_xms:
	movw $msg_xms, %dx
	jmp fail
err_mem:
	movw $msg_mem, %dx
	jmp fail
err_reg:
	movw $msg_reg, %dx
	jmp fail
err_file:
	movw $msg_file, %dx
	jmp fail
err_elf:
	movw $msg_elf, %dx
	jmp fail

/* ------------------------------------------------------------ data */

msg_usage:	.ascii "usage: XSPE PROGRAM.ELF [ARGUMENTS]\r\n$"
msg_v86:	.ascii "xspe: the CPU is in V86 mode (remove EMM386/JEMM)\r\n$"
msg_cpu:	.ascii "xspe: needs an i486 or later\r\n$"
msg_fpu:	.ascii "xspe: needs an FPU (486DX, or SX with a 487)\r\n$"
msg_xms:	.ascii "xspe: no usable XMS (HIMEMX)\r\n$"
msg_mem:	.ascii "xspe: not enough memory\r\n$"
msg_reg:	.ascii "xspe: too many regions\r\n$"
msg_file:	.ascii "xspe: file error\r\n$"
msg_elf:	.ascii "xspe: not an i386 ELF linked at 4 MiB or above\r\n$"
msg_nl:		.ascii "\r\n$"
msg_run:	.ascii "xspe-dos: loaded, running\r\n$"
name_log:	.asciz "LOG.TXT"
s_con:		.asciz "XSPECON=1"
s_exit:		.asciz "XSPEEXIT=1"

/* the report's lines: the label, the variable, its size (4 or 8) */
rep_tab:
	.word 1f, r_reason, 4
	.word 2f, r_code, 4
	.word 3f, r_vec, 4
	.word 4f, r_err, 4
	.word 5f, r_eip, 4
	.word 6f, r_cr2, 4
	.word 7f, r_sys, 4
	.word 8f, n_pf, 4
	.word 9f, n_filein, 4
	.word 10f, n_anon, 4
	.word 11f, n_evict, 4
	.word 12f, n_frames_used, 4
	.word 13f, xms_kb, 4
	.word 14f, clock_hz, 4
	.word 15f, clk_go, 8
	.word 16f, clk_end, 8
	.word 0
1:	.ascii "xspe-dos: reason=$"
2:	.ascii "xspe-dos: code=$"
3:	.ascii "xspe-dos: vec=$"
4:	.ascii "xspe-dos: err=$"
5:	.ascii "xspe-dos: eip=$"
6:	.ascii "xspe-dos: cr2=$"
7:	.ascii "xspe-dos: sys=$"
8:	.ascii "xspe-dos: faults=$"
9:	.ascii "xspe-dos: file_pages=$"
10:	.ascii "xspe-dos: anon_pages=$"
11:	.ascii "xspe-dos: evictions=$"
12:	.ascii "xspe-dos: pages_used=$"
13:	.ascii "xspe-dos: xms_kb=$"
14:	.ascii "xspe-dos: clock_hz=$"
15:	.ascii "xspe-dos: clock_go=$"
16:	.ascii "xspe-dos: clock_end=$"

mmio_next:	.long V_MMIO

	.balign 8
gdt:	.quad 0
	.word 0xFFFF, 0			/* 0x08 loader code 32 */
	.byte 0, 0x9A, 0xCF, 0
	.word 0xFFFF, 0			/* 0x10 loader data 32 */
	.byte 0, 0x92, 0xCF, 0
	.word 0xFFFF, 0			/* 0x18 flat code 32 */
	.byte 0, 0x9A, 0xCF, 0
	.word 0xFFFF, 0			/* 0x20 flat data 32 */
	.byte 0, 0x92, 0xCF, 0
	.word 0xFFFF, 0			/* 0x28 loader code 16 */
	.byte 0, 0x9A, 0x00, 0
	.word 0xFFFF, 0			/* 0x30 flat data 16 (unreal) */
	.byte 0, 0x92, 0x8F, 0
	.word 0xFFFF, 0			/* 0x38 flat code 32, ring 3 */
	.byte 0, 0xFA, 0xCF, 0
	.word 0xFFFF, 0			/* 0x40 flat data 32, ring 3 */
	.byte 0, 0xF2, 0xCF, 0
	.word 103, 0			/* 0x48 TSS (base set at run time) */
	.byte 0, 0x89, 0x00, 0
gdt_end:
gdtr:	.word gdt_end - gdt - 1
	.long 0
idtr:	.word 256 * 8 - 1
	.long 0
rm_idtr: .word 0x3FF
	.long 0

/* exception stubs: 16 bytes each, an error code pushed for all */
	.code32
	.balign 16
idt_stubs:
	.set v, 0
	.rept 256
	.if v == 8 || (v >= 10 && v <= 14) || v == 17
	pushl $v
	jmp exc_common
	.else
	pushl $0
	pushl $v
	jmp exc_common
	.endif
	.balign 16, 0x90
	.set v, v + 1
	.endr
	.code16

	.bss
bss_start:
prog_name:	.space 2
prog_fh:	.space 2
phnum:		.space 2
nreg:		.space 2
	.balign 4
seg_lin:	.space 4
xms_ptr:	.space 4
xms_kb:		.space 4
xms_h:		.space 4
phys_lo:	.space 4
phys_next:	.space 4
phys_end:	.space 4
pd_phys:	.space 4
free_head:	.space 4
nfree:		.space 4
fifo_lin:	.space 4
fifo_head:	.space 4
fifo_cnt:	.space 4
dma_phys:	.space 4
tsc_hz:		.space 4
clock_hz:	.space 4
entry:		.space 4
has_tsc:	.space 4
fpu_sw:		.space 4
con_on:		.space 4
exit_on:	.space 4
con_row:	.space 4
con_col:	.space 4
log_pos:	.space 4
	.balign 8
ticks:		.space 8
cal0:		.space 8
clk_go:		.space 8
clk_end:	.space 8
pic1:		.space 1
pic2:		.space 1
rm_sp:		.space 2
rmc_fn:		.space 2
rmc_fh:		.space 2
rmc_esp:	.space 4			/* (rmc_ss follows: lss) */
rmc_ss:		.space 4
rmc_off:	.space 4
rmc_len:	.space 4
rmc_mode:	.space 4
rmc_ret:	.space 4
rmc_t0:		.space 4
pi_have:	.space 4
pi_off:		.space 4
pf_oom:		.space 4
n_pf:		.space 4
n_filein:	.space 4
n_anon:		.space 4
n_evict:	.space 4
n_frames_used:	.space 4
r_reason:	.space 4
r_code:		.space 4
r_vec:		.space 4
r_err:		.space 4
r_eip:		.space 4
r_cr2:		.space 4
r_sys:		.space 4
env_lin:	.space 4
atexit_fn:	.space 4
far_ptr:	.space 8
sc_a0:		.space 4
sc_a1:		.space 4
sc_a2:		.space 4
sc_a3:		.space 4
sc_done:	.space 4
args_buf:	.space 128
tss:		.space 104
	.balign 8
regions:	.space NREG * RG_SIZE
idt:		.space 256 * 8
phbuf:		.space 16 * 32
		.space 4096			/* (also X_ATEXIT's) */
pm_stack_top:
		.space 1024
rmc_stack_top:
	.balign 16
iobuf:		.space IOSZ
bss_end:
