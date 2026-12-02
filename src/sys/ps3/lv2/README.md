# src/sys/ps3/lv2 - the HLE firmware

LV2 syscalls and the PRX libraries (sysPrxForUser, cellSysutil, sys_fs, ...)
written in Lisp. No firmware files are used. Function bodies are runtime
code (static subset, `docs/lisp.md`); the tables, NIDs and dispatchers are
built at compile time.

Package `SYS.PS3.LV2` (uses `CORE`, `ISA.PPC`, `ISA.RSX`; imports SHA-1 and
the guest structs from `LIB`, src/lib/sha1.lisp and gstruct.lisp, and
exports the latter again). `plat.lisp` is the PS3 machine's glue (RSX,
vblank, audio, handlers on the scheduler's clock); the machine's other glue
is `src/sys/ps3/present.lisp` (the RSX's events to the presenter).

| File | Contents |
|---|---|
| `nid.lisp` | `compute-nid`, `(nid "name")`, the module/function/syscall tables |
| `abi.lisp` | calling convention, `defhle`, `deflv2`, `-todo` forms, import binding, guest memory helpers (guest structs: `src/lib/gstruct.lisp`) |
| `error.lisp` | `CELL_E*` codes, `*hle-unimplemented-result*` |
| `hosts.lisp` | the `defhost`s (log, tty, time, exit, pad, files) with deterministic references |
| `alloc.lisp` | guest memory arenas (user memory, HLE objects, stacks) |
| `lv2.lisp` | syscalls: process, tty, timebase frequency, memory |
| `thread.lisp` | the PPU thread table, the virtual clock, blocking and waking, the thread syscalls |
| `sync.lisp` | the LV2 object table; lwmutex, lwcond, mutex, cond, semaphore, rwlock, event flag |
| `event.lisp` | event queues and ports |
| `timer.lisp` | current time, `sys_timer_usleep`/`sleep`, timers |
| `mmapper.lisp` | the mmapper: address areas, memory objects mapped into them (syscalls and sysPrxForUser's wrappers) |
| `prx4user.lisp` | sysPrxForUser: TLS, lwmutex, lwcond, spinlocks, threads, atexit, once, exit(spawn), libc bits |
| `sched.lisp` | the scheduler: `sched-run` |
| `sysutil.lisp` | cellSysutil callbacks + system params, cellSysmodule |
| `vidout.lisp`, `pad.lisp`, `gcmsys.lisp`, `fs.lisp` | cellVideoOut, cellPad (sys_io), cellGcmSys, cellFs (sys_fs) |
| `kbmouse.lisp` | cellKb and cellMouse (sys_io): no keyboard or mouse connected |
| `rtc.lisp` | cellRtc: the current clock, ticks and dates, time_t, weekdays |
| `net.lisp` | sys_net (libnet) and cellNetCtl: no network, the state Disconnected |
| `np.lisp` | sceNp and sceNpCommerce2: signed out of PSN (SCE_NP_MANAGER_STATUS_OFFLINE) |
| `dispatch.lisp` | generated `hle-call`, `hle-call-index`, `hle-resolve`, `hle-find-module`, `lv2-syscall`; `hle-reset`. Loads last. |

## ABI

64-bit PowerPC ELF, as the PS3 uses it: integer/pointer arguments in r3..r10,
then the parameter save area at r1 + 48 + 8i; float arguments in f1..f13,
counted separately; result in r3 (an s32 error code sign-extended) or f1;
return through LR; r2 TOC, r13 TLS. A function pointer is an OPD
`{entry, toc}`.

## Adding a function

```lisp
(defhle "sysPrxForUser" "sys_lwmutex_trylock" ((lwmutex u32))
  (lwmutex-take cpu lwmutex))            ; returns s32 by default

(defhle "sysPrxForUser" "sys_time_get_system_time" ()
  (:returns u64)                         ; s32 u32 s64 u64 f32 f64 void
  (host-time-usec 0))

(deflv2 403 "sys_tty_write" ((ch s32) (buf u32) (len u32) (pwritelen u32))
  ...)

(defhle-todo "cellGcmSys" "cellGcmSetFlipMode")  ; known, no body yet
;; an entry (nid "label") registers a NID whose name is unknown
(deflv2-todo (402 "sys_tty_read"))
```

The NID comes from the name; `(:nid #x...)` only for a function whose name
is unknown. `cpu` is the `ppu` struct; `(return-from hle v)` returns early.
Call another body with `(call-hle "mod" "name" cpu args...)` /
`(call-lv2 "name" cpu args...)`. Guest structs:
`(define-guest-struct name (:pack 4) (field type [count]) ...)` with
`guest-ref`, `guest-set`, `guest-offset`, `guest-sizeof`. Add the file to
`files.cmake` (before `dispatch.lisp`) and a check to `tests/sys/ps3/lv2/`.

## Binding imports

Function index k (definition order) has a thunk at `*hle-thunk-base*` + 8k
(the trap word `0x04000000 | k`, primary opcode 1, then `blr`) and an OPD at
`*hle-opd-base*` + 8k. `(hle-install-thunks)` writes them. The loader, for
each import stub (library name + FNID): `(hle-find-module name-ea len)`,
`(hle-resolve module nid)`, then stores `(hle-opd-address k)` in the stub's
slot; an unknown NID gets `(hle-bind-unknown module nid)`, which logs it
when called. The PPU executor runs `(hle-call-index cpu k)` on the trap word
(`hle-trap-index`); the function returns by NPC = LR. `sc` runs
`(lv2-syscall cpu)`.

Unknown NIDs and TODO functions log through `host-hle-log` and return
`*hle-unimplemented-result*` (CELL_OK by default); unknown syscalls return
CELL_ENOSYS.

## Threads and the scheduler

Every PPU thread is a slot of the thread table (`thread.lisp`): thread id
0x01000000 + slot, slot 0 the main thread. A slot holds the thread's
`ppu` struct (`*thr-cpu*`, an array of 64 embedded structs) and what LV2
knows about it, as parallel arrays: state (free, created, ready, waiting,
zombie), priority, entry OPD, arguments, stack, r13, join state, exit
value, and the wait record of a blocked thread. LV2 objects (`sync.lisp`)
share one table: kind, protocol, attribute and six words the kind names
with accessor macros; an id is `(tag << 24) | (slot + 1)` with LV2's tags
(0x85 mutex, 0x86 cond, 0x88 rwlock, 0x8D event queue, 0x0E event port,
0x95 lwmutex, 0x96 semaphore, 0x97 lwcond, 0x98 event flag, 0x11 timer).

**Blocking.** A body running in `*thr-current*` that must wait calls
`(sched-block slot kind obj timeout)` (and fills WARG0..2, its context)
and returns anything; the wrapper stores that in r3 and the call
completes, so the thread resumes after it. Whoever ends the wait calls
`(sched-wake slot result)`, which writes the real result to that thread's
r3 (an event receive also fills r4..r7) and makes it ready. Waiters are not
queued: waking scans the table for threads waiting on (kind, object) and
takes the first in protocol order (FIFO: blocking order; priority: lowest
LV2 priority number, then blocking order). Mutexes and lwmutexes are
handed over: unlocking with waiters makes the first one the owner, with
the lock count it asked for. A condition waiter that is signalled (or
times out) is requeued on its mutex without a deadline and gets its count
back with it. Priority inheritance is not modelled.

**Scheduling** (`sched.lisp`). `(sched-run boot max)` runs the process for
at most MAX instructions in all; `*sched-stop*` says why it stopped (the
loader's `run-` codes 0..6, plus 7 deadlock). The first call copies BOOT,
the ppu the loader prepared, into slot 0. One slice runs one ready thread
for up to `*sched-quantum*` (10000) instructions, and ends early when it
blocks, yields, exits, starts or wakes a thread of higher priority, or the
next deadline comes. The next thread is the ready one of highest priority,
least recently run among equals, but never the thread of the last slice
when another is ready: the best two ready threads share the time like the
Cell PPU's two hardware threads, lower ones wait as on LV2. HLE traps and
`sc` are dispatched by the run loop, as `ldr-run` does, to stop at missing
functions; calling `sched-run` again goes on. A thread's entry function
returns to the `sys_ppu_thread_exit` thunk, which runs the registered
atexit functions (tail calls back into itself), frees the TLS and exits.
Spinlocks give the slice up and re-run their thunk.

**Time.** The virtual clock (`clock-now`, microseconds) advances one
microsecond per `*clock-ipus*` (100) instructions run by any thread, and
jumps to the next deadline (a timed wait, a sleep, a timer) when no
thread is ready; with no deadline the run stops (deadlock, or exit when no
thread is left). `sys_time_get_system_time`, `sys_time_get_current_time`
(the host's Unix time at the reset + the clock), timeouts, sleeps and
timers all read it, so runs are deterministic. The PPU's `mftb` still
reads `host-timebase`, a separate clock.

**Host threads later.** The design keeps all per-thread state in the
thread's `ppu` and its slot, so threads could run on host threads with: a
lock around the HLE and the tables (or per-object locks) and wake-ups that
signal the sleeping host thread instead of flipping a state byte;
`sched-block` making the host thread wait (its body returning only once
woken) instead of returning at once; a clock that is real or kept in step
across threads (then runs are no longer deterministic); the PPU's
reservation (`lwarx`/`stwcx.`) and guest memory accesses made atomic
across host threads; and `*thr-current*`, `*sched-switch*` and the other
run-loop globals becoming thread-local.

## Coverage

Working: SHA-1/NIDs; dispatch, binding, trap; syscalls 1, 22, 41, 43-49,
52, 53, 56 (threads), 70-76 (timers), 82, 83, 85-87, 118, 132, 139 (event
flags), 90-94, 114 (semaphores), 95-99, 111, 112 (lwmutex, lwcond),
100-110 (mutex, cond), 120-127 (rwlock), 128-131, 133-138, 140 (event
queues and ports), 141, 142, 144, 145, 147 (time), 329-332, 334, 335,
337 (mmapper; the areas skip the loader's staging area at 0x60000000,
one mapping of a memory object at a time), 348, 349, 352, 403;
the scheduler; sysPrxForUser TLS, lwmutex, lwcond, spinlocks, thread
create/exit/get_id/once/atexit, process exit, exitspawn (ends the
process), system time, `_sys_memset/memcpy/strlen`; cellSysutil callbacks (delivered
by tail calls that re-enter the checker) and system params; cellSysmodule;
cellVideoOut state/resolution/configure; cellPad init/data/info2; cellGcmSys
(the RSX's driver: init, IO map, labels and reports, the command buffer
and its wrap, display buffers, flips and flip status, handlers, tiles,
z-cull; `gcm-service` runs the FIFO, see src/isa/rsx/README.md); cellFs
open/read/write/lseek/close/stat/fstat/mkdir with a sandboxed path check.

TODO: interrupt threads, the raw lwcond syscalls (113, 115, 116),
`_sys_lwmutex_unlock2`, priority inheritance, printf family, heap, PRX loading, the scheduler calling
gcm-service / gcm-vblank / gcm-next-handler, SDATA, pad pressure/sensors from the
host, everything registered with `-todo`.

## Libraries for GTA San Andreas (and host interfaces in the unix resolute)

| File | Module(s) | Implemented | TODO (`defhle-todo`) |
|---|---|---|---|
| `fsdir.lisp`, `fs.lisp` | sys_fs | `cellFsOpendir/Readdir/Closedir` (`.`, `..`, then the host's entries by name), `Unlink`, `Rmdir`, `Rename`, `Truncate`, `Ftruncate`, `Fsync` (syscall 820), `GetFreeSize` (each device's free blocks as LV2 reports them); the HLE path scratch | AIO, `Utime`, `Chmod`, block sizes, SDATA |
| `game.lisp` | cellGame, cellSysutil | `BootCheck` (a disc game), `PatchCheck` (never a patch), `DataCheck` (disc, `/dev_hdd0/game/<dir>`), `CreateGameData` (a temporary `_GDATA_<n>` directory), `ContentPermit` (which makes it the data's, with its PARAM.SFO), `GetParamInt/String` (PARAM.SFO), `GetSizeKB`, `GetDiscContentInfoUpdatePath`; `cellSysCacheMount/Clear`; a PARAM.SFO reader and writer (`sfo-find`, `sfo-build`) | `DeleteGameData`, `SetParamString`, `ContentErrorDialog`, themes, web paths |
| `audio.lisp` | cellAudio | `Init/Quit`, `PortOpen/Start/Stop/Close`, `GetPortConfig`, `GetPortTimestamp`, `GetPortBlockTag`, `SetPortLevel`, `AddData`; the mixer period | `Add2chData`, `Add6chData`, notify event queues (need LV2 event queues), personal devices, `SendAck` |
| `avconf.lisp` | cellSysutil, cellSysutilAvconfExt | `cellAudioOutGetState/Configure/GetConfiguration/GetSoundAvailability(2)/GetNumberOfDevice/GetDeviceInfo`; `cellVideoOutSetGamma/GetGamma/GetScreenSize`, available audio in/out device lists (empty) | device registration, `Configure2`, XV colour, cursor colour, copy control |
| `sync2.lisp` | cellSync2 | attributes and buffer sizes of all four objects; mutex and semaphore init/finalize/lock/trylock/unlock/acquire/release/count without contention | waiting (needs the scheduler: logs and returns `CELL_SYNC2_ERROR_DEADLK`), conditions, queues |
| `savedata.lisp` | cellSysutil, cellSaveData | `cellSaveDataListSave/Load(2)`, `AutoSave/Load(2)`, `ListDelete` | fixed, list-auto, user, delete, import/export, list items, overlay |
| `trophy.lisp` | sceNpTrophy | `Init/Term`, contexts and handles, `RegisterContext` (status callbacks), `GetRequiredDiskSpace` (0), `UnlockTrophy` (no trophies), `GetGameInfo` and `GetTrophyUnlockState` (none, none unlocked) | trophy info, icons, progress, sound level, network sync |

**Guest callbacks.** cellSaveData and `sceNpTrophyRegisterContext` call the
game back several times and go on afterwards. The function tail-calls the
callback with its own thunk as the return address (`hle-tail-call`), records
its stage and the caller's LR, and returns; the callback's `blr` lands on
the thunk, which calls the same function again, now at the next stage. The
operation ends by setting NPC to the saved LR and r3 to its result. A call
from anywhere else meanwhile is told it is busy.

**Audio.** A period is 256 samples at 48 kHz (16000/3 us). `audio-update`
runs the periods due by `host-time-usec 0` (at most 32 at a time, then the
clock is re-based): each started port's current block goes to
`host-audio-block` and is cleared, `host-audio-period` ends the period, the
port moves to its next block and stores its number in its read index (u64,
which games poll). Every cellAudio call runs `audio-update`; the run loop
must call it too (exported), since a game waiting on the read index calls
nothing. Port buffers (256 KiB each) and read indices live in one HLE
arena block.

**cellGame.** The game's PARAM.SFO comes from `(hle-set-game-sfo ea size)`
(exported for the loader, which has read it from the disc) or else from
`/dev_bdvd/PS3_GAME/PARAM.SFO` through the host.

**Save data** is kept in `/dev_hdd0/home/00000001/savedata/<dir>/`: the
game's files plus a PARAM.SFO written with `sfo-build` (ATTRIBUTE, CATEGORY
"SD", DETAIL, PARENTAL_LEVEL, SAVEDATA_DIRECTORY, SAVEDATA_LIST_PARAM,
SUB_TITLE, TITLE). There is no dialog: the focused entry of a list is the
user's choice (the new-data entry when focused), an empty choice is
`CELL_CANCEL`. A callback's error result ends the operation with
`CELL_SAVEDATA_ERROR_CBRESULT` (out-of-range results: `..._PARAM`). Writes
go to the host at once (not committed atomically at the end), secure files
are plain files, `RECREATE_YES` does not delete old files yet.

### Host interfaces

| defhost | |
|---|---|
| `host-fs-unlink (path len) -> s32`, `host-fs-rmdir (path len) -> s32` | remove a file / an empty directory (`host-fs-enotempty` -9) |
| `host-fs-rename (from flen to tlen) -> s32` | POSIX rename; directories move with their contents |
| `host-fs-dirent (path len index name max) -> s32` | entry INDEX of a directory by name, without `.`/`..`: its name at guest NAME, its length + `#x10000` for a directory; `host-fs-enoent` past the end |
| `host-fs-mtime (path len) -> s64` | seconds since the epoch |
| `host-fs-ftruncate (h size) -> s32` | `host-fs-ebadf` on a read-only handle |
| `host-audio-block (port ea channels level)` | one port's 256 frames of big-endian f32 for this period, LEVEL the bits of an f32 |
| `host-audio-period (counter)` | the period's mix is complete |

The unix resolute (`tools/ctil/resolute/unix/unix.c`) implements these and
the interfaces of `hosts.lisp`: the log and tty on stdout (as the
references print them), clock 0 monotonic from the first query and clock 1
the real time, `host-process-exit` prints and returns (the run loop stops
on `*hle-stop*`), pad 0 connected with nothing pressed (input belongs to
sdl3), and the file system below `$KIT_FS_ROOT` (default `./kit-fs`,
mount directories created on first use; `/app_home` from `$KIT_APP_HOME`
when set). `/dev_bdvd` is the disc image the game booted from, read through
the loader's ISO reader (fs.lisp `disc-lookup`/`disc-read`, redefined in
src/sys/ps3/loader/iso.lisp); booted from a host file, it is a host directory
(`$KIT_BDVD` when set). Audio is mixed to stereo (centre and surrounds
folded in at -3 dB) at 48 kHz s16le and played through SDL3 (the sdl3
resolute, a build with `CTIL_HAVE_SDL3`), or appended raw to
`$KIT_AUDIO_OUT` when that is set, or dropped (`KIT_AUDIO=none`, or no
SDL3). The SDL queue is capped at 200 ms while the emulator runs ahead of
real time. `lower_hle` (tests/lower/hle.lisp)
compares the lowered C against golden output.
