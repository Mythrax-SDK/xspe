# src/sys/ps2: the PlayStation 2

`XSPE_MACHINE=ps2`. Package `SYS.PS2` (the machine, its HLE kernel and
IOP; one package for the area's files) and `SYS.PS2.MAIN` (the binary's
entry). Guests: `mips` (the EE's R5900; the R3000A model is loaded for a
later IOP), `gs` (`src/isa/gs`), `vu` (`src/isa/vu`). The binary
interprets the EE (`XSPE_MACHINE_INTERP`: no MIPS -> x86-64 recompiler
yet). Firmware is HLE, as everywhere in the kit: no PS2 boot ROM is
needed or read.

| File | What |
|---|---|
| `machine.cmake`, `files.cmake` | the guests, mode `hle` only, the switches `interp` and `mips-bus` (docs/design.md, "Build switches"), the entry |
| `bus0.lisp` | loaded before the ISAs: the EE's loads, stores and fetches go through the bus (`src/isa/mips/state.lisp`, "A machine's bus") |
| `mem.lisp` | the EE's memory map (RAM and its mirrors, kseg0/1, the kernel's fixed TLB mappings, scratchpad, VU memories, IOP RAM, the registers, the GS) and the bus functions |
| `io.lisp` | the registers at `#x10000000`: INTC, the four timers, GIF/VIF/DMAC registers, the FIFOs, SIF, KPUTCHAR |
| `dmac.lisp` | the DMA controller: normal and source chain transfers (all tag IDs, TTE, call/ret, IRQ), fromSPR/toSPR, GS readback through VIF1, D_STAT's interrupts; the GIF's three paths, PATH3's mask (GIF_MODE's M3R, VIF1's MSKPATH3: the GIF channel waits for it, GIF_STAT's P3Q and FQC say its FIFO); CPCOND0 (BC0T/BC0F) from D_STAT's CIS and D_PCR's CPC |
| `vu.lisp` | VU0/VU1 and VIF0/VIF1 in the machine: PATH1 (XGKICK), PATH2 (DIRECT), VIF interrupts, VU0 shared with the EE's COP2 (VCALLMS) |
| `kern.lisp` | the EE kernel: threads, the scheduler, semaphores, interrupt handlers and their dispatch, alarms |
| `sys.lisp` | the syscalls (numbers as ps2sdk's `syscallnr.h`), the custom syscall table |
| `load.lisp` | disc images (2048 or raw 2352-byte sectors), `cdrom0:` paths, SYSTEM.CNF's BOOT2, ELF32 |
| `iop.lisp` | the IOP at the SIF level: the command protocol, RPC servers (fileio, cdvdfsv, loadfile, the IOP heap, mcserv, padman), MSIFRPC |
| `iopcpu.lisp` | the IOP's R3000A (the r3000a model the PS1 runs): its memory map (2 MiB RAM, scratchpad, interrupt controller), the bus shared with the EE through a flag, the kernel's traps, exceptions (interrupt handlers called on the kernel's stack, syscalls), its run loop |
| `iopk.lisp` | the IOP's kernel as HLE: its libraries (loadcore, sysclib, intrman, sysmem, stdio with printf), IRX modules loaded, relocated, their imports linked (to a kernel trap, or to a module's registered export table, as loadcore.c links), their entry run as modload runs it (a thread of priority 8), sysmem's blocks |
| `iopsif.lisp` | the IOP kernel's sifcmd and sifman: RPC servers run by IOP modules (queue, register, sceSifRpcLoop or GetNextRequest/ExecRequest), bound and called from the EE's side; SIF DMA and commands to the EE |
| `iopcnt.lisp` | the IOP's six root counters (the PS1's three and three of 32 bits), a bank of src/dev/rcnt: their clocks and prescales, gates and interrupt lines; each with its event cycle; counter 5 is the kernel's timer |
| `spu2io.lisp` | the SPU2 (src/dev/spu2: its registers, 2 MiB of sound RAM, the transfer port, DMA, AutoDMA's buffers, the interrupt at IRQA; no voices and no mixer yet) on the IOP: its registers at `#x1F900000`, the DMA channels 4 and 7, line 9, its clock of 768 IOP cycles a sample |
| `sio2.lisp` | the IOP's SIO2, the pads' and memory cards' serial port: its registers, the queue of transfers run on its start, bytes by PIO or by the DMA channels 11 and 12 (a block a transfer), the end's interrupt; the ports' devices |
| `ds2.lisp` | the DualShock 2 on the SIO2's pad ports: its modes (digital, analog, with pressures), config mode and its commands, the host's buttons and sticks |
| `mcard.lisp` | the 8 MB memory cards on the SIO2's card ports: sectors of 512 + 16 bytes, flash writes and block erases, the terminator, the card's size, SECRMAN's xor step; with --cards, one image file a slot under the fs root |
| `iopk2.lisp` | the IOP kernel's other libraries the games' modules import, as HLE: dmacman (over the DMA registers), vblank, thfpool, modload, secrman, timrman (over the counters), cdvdman (its callback in the CDVD line's interrupt), ioman |
| `iopthr.lisp` | the IOP kernel's threads (thbase: priorities, ready queues, preemption, sleep/wakeup, delays and alarms on the IOP's clock), semaphores (thsemap), event flags (thevent) and message boxes (thmsgbx), as ps2sdk's threadman describes them and a console's ps2autotests outputs show them |
| `present.lisp` | the picture at each vertical blank: read, hashed, shown through the presenter's device layer |
| `run.lisp` | the loop: EE slices, syscalls, interrupts, vertical blanks, timers, the IOP's answers |
| `main.lisp` | the binary's entry (docs/run.md, "The PS2") |

## Time

A virtual clock in EE cycles (294.912 MHz), each instruction 2 cycles
(an approximation). NTSC vertical blanks every 4 920 115 cycles (59.94
Hz): VBLANK start (INTC 2), the GS's VSINT, the picture, the pads;
VBLANK end 22 lines later (INTC 3). Timers count from the cycle they were
set at. The EE runs in slices of at most 2000 instructions that end at
the next event, at a syscall or an exception; between them the IOP's
answers are delivered and interrupts taken. An INTC line's interrupt is
taken after the first read of I_STAT that sees it, or 64 cycles after it
rose (the EE runs one instruction at a time meanwhile): a program polling
I_STAT for a line whose handler is on reads it, as on the console, where
the line rises during the uncached read (`io.lisp`). Transfers (DMA, GIF,
VIF, VU programs) run to their end when started. With no thread ready the
clock jumps to the next event.

## The kernel (`kern.lisp`, `sys.lisp`)

What Play!'s HLE kernel [PLAY] does, in Lisp: threads with priorities
and the kernel's scheduling rules (no time slices; preemption at a
syscall or after the interrupt handlers), semaphores, SleepThread /
WakeupThread, Suspend/Resume, AddIntcHandler / AddDmacHandler chains
(called until one returns a negative value), Enable/Disable Intc/Dmac,
alarms (in H-blanks), SetGsCrt, GsPutIMR/GsGetIMR, SetVSyncFlag,
SetSyscall (a table in RAM at `#x10000`, where Play!'s is, so that
libkernel's FindAddress finds and patches it), SetupThread / SetupHeap,
the SIF syscalls, GetOsdConfigParam (Japanese, 4:3), Deci2Call as a
console with no DECI2 host (sockets open, sends refused with
DECI2_ERR_NOROUTE, kputs to the log). Handlers return to
`addiu v1, zero, -#x1000; syscall` at `#x1000`, threads' functions to
ExitThread at `#x1010`, custom syscalls to `#x1020`. Not done: event
flags (counted as TODO calls), ExecPS2/LoadExecPS2, the TLB syscalls.

## The IOP (`iop.lisp`)

The IOP in LLE: its R3000A runs the game's own IRX modules, which
LOADFILE loads from the disc and starts (it answers the EE when a
module's start returns), beside the EE at an eighth of its clock; the
kernel is HLE (`iopcpu.lisp`, `iopk.lisp`, `iopthr.lisp`, `iopsif.lisp`,
`iopk2.lisp`): loadcore, sysclib, threads and their alarms, semaphores,
event flags, message boxes, intrman, sysmem, stdio, sifcmd's RPC servers, sifman, dmacman, vblank,
thfpool, modload, secrman, timrman, cdvdman, ioman. The hardware under
them is described: the interrupt controller, the DMA controller's
registers (no device takes a transfer yet: said once per channel), the
the SIO2 and its DMA channels (`sio2.lisp`), the six root counters
(`iopcnt.lisp`), whose counter 5 is the kernel's
timer, as threadman takes it at boot. A module importing a library the
kernel has not does not load (-200, said); a disc's memory card modules
(mcman, mcserv) run there too, over the SIO2's cards (`mcard.lisp`,
`--cards`), and the HLE's MCSERV stands only for the console's own
(rom0:). Until a game's module runs there, the
EE's SIF libraries talk to the HLE's servers below. The EE's
SIF libraries, in the game, talk to the description: SifSetDma's
transfers to the IOP's command buffer are commands (INIT, BIND, CALL,
RDATA, SET_SREG, MSIFRPC's); data to other IOP addresses lands in the
IOP's RAM; answers are queued and delivered one at a time with SIF0's
DMA interrupt. Every bind succeeds. An IOP reset (its command sent to
address 0, SUBADDR as read here) loads an image's modules: FILEIO's and
LOADFILE's versions become those their modules carry in the image
(`PsIIfileio  2800`, `PsIIloadfile2800`), else the one its name says
(`IOPRP280.IMG`, `DNAS280.IMG`: 2800), else the console's own (FILEIO
1000, said with the image's name). Servers:

| Server | What |
|---|---|
| `#x80000001` FILEIO | its init answers the module's version (`1000....`, which the EE's library compares with its own); open/close/read/lseek/getstat of `cdrom0:` files in the version's protocol: before 2200 the old one (Play!'s FileIoHandler1000, 2100's open), from 2200 the newer one, each answer written to the buffer the init gave and told with a SIF command `#x80000011` (FileIoHandler2200; its other commands answer -1, said once) |
| `#x80000003` | the IOP heap: allocations |
| `#x80000006` LOADFILE | modules "load" (logged; their servers are HLE or answer 0); its init answers the version: the reset image's, before a reset `2710` |
| `#x80000592`-`#x8000059C` CDVDFSV | init, disk type (CD or DVD from the image), status, reads to EE memory, SearchFile, disk ready |
| `#x80000400` MCSERV | a formatted, empty card in each port |
| `#x80000100` ... PADMAN | the pad areas, written at each vertical blank from the platform's pad (`--pad-script`) |
| MSIFRPC | binds and calls answered (the network modules are not HLE) |
| any other | answered at once, the answer's first word 0 (a game's own IRX, as Vib-Ripple's ISND) |

## Vib-Ripple (SCPS-11032)

A CD image (`MODE2/2352`), BOOT2 `cdrom0:\SCPS_110.32;1`. With
`--frames 1800` (30 s virtual) the game loads its modules, reads
`VIBRI.DAT`, draws through VIF1 and VU1 (XGKICK to PATH1): the memory
card check screen, then the network settings question (no provider
settings: set them up here? circle / cross). Test `ps2_disc`. With
`tests/sys/ps2/intro.pad` (cross, then circle) it goes on to "the
network functions cannot be used" and, by frame 4300 (72 s virtual), to
the intro's 3D scene: textured, Gouraud-shaded geometry transformed by
VU1 programs. Test `ps2_disc_3d`. The interpreter runs the EE at 40-50
million instructions a second: about a third of real time.

## Not done yet

The GS drawn through Vulkan (the software rasterizer is the reference;
the picture is uploaded), bilinear filtering and mipmaps, IPU (MPEG-2
video), the SPU2's voices, effects and mixer and so all sound (its
registers, RAM and transfers are there, `spu2io.lisp`), the CDVD's
timing, memory card files on the host, event flags, VU pipelines and
VIF stalls, DMAC stall control and MFIFO, bus timing, the IOP in LLE.
