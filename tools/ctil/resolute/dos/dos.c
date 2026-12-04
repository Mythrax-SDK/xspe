/* dos.c - the dos resolute's host functions and start-up, over the loader XSPE.COM.
 * SPDX-License-Identifier: GPL-3.0-or-later
 *
 * Each function of ../unix/unix.h is here, parallel to unix.c. What MS-DOS under the loader
 * cannot give is refused, said once on the console with its reason, and answers as "not
 * there" (-1, 0 or nothing), as unix.c does for a missing input:
 *   - host threads (XSPE_THREADS_HOST: a DOS build has the deterministic scheduler only)
 *   - save states (host_state_save, _load), audio out, the media layer (no FFmpeg), pads
 *     and the pad script, the PS3's disc key and licences, RSX dumps
 *   - the guest file system's unlink, rmdir, rename, directory entries, times, ftruncate
 * Memory: guest memory is a region of zeros at DOS_MEM_BASE (CTIL_MEM_WINDOW bytes, paged in
 * when touched); the wide space at DOS_WMEM_BASE; the code cache at DOS_CODE_BASE. A host
 * file read into guest memory on whole pages is mapped (X_MAPFILE: its pages read from the
 * file when touched, dropped when clean and frames run out), not copied.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "ctilrt.h"
#include "dos.h"

uint8_t *CTIL_N(mem);
uint8_t *CTIL_N(wmem);

/* ---- system calls ---- */

int32_t dos_sys(uint32_t n, uint32_t a0, uint32_t a1, uint32_t a2, uint32_t a3)
{
	int32_t r;
	uint32_t d;
	__asm__ __volatile__("pushl %%edi\n\tpushl %%esi\n\tpushl %%ecx\n\tpushl %%ebx\n\tpushl $0\n\t"
			     "int $0x80\n\taddl $20, %%esp"
			     : "=a"(r), "=d"(d)
			     : "a"(n), "b"(a0), "c"(a1), "S"(a2), "D"(a3)
			     : "memory", "cc");
	(void)d;
	return r;
}

uint64_t dos_clock(void)
{
	uint32_t lo, hi;
	__asm__ __volatile__("pushl $0\n\tint $0x80\n\taddl $4, %%esp" : "=a"(lo), "=d"(hi) : "a"(DOS_X_CLOCK)
			     : "memory", "cc");
	return (uint64_t)hi << 32 | lo;
}

/* ---- the console ---- */

static char con_buf[512];
static unsigned con_n;

void dos_flush(void)
{
	if (con_n)
		dos_sys(DOS_SYS_WRITE, 1, (uint32_t)(uintptr_t)con_buf, con_n, 0);
	con_n = 0;
}

void dos_putc(int c)
{
	if (c == '\n')
		con_buf[con_n++] = '\r';
	con_buf[con_n++] = (char)c;
	if (c == '\n' || con_n >= sizeof con_buf - 2)
		dos_flush();
}

void dos_puts(const char *s)
{
	while (*s)
		dos_putc((unsigned char)*s++);
}

/* X as digits of BASE, at least WIDTH of them */
static void put_num(uint64_t x, unsigned base, unsigned width)
{
	char d[24];
	unsigned n = 0;
	do {
		unsigned v = (unsigned)(x % base);
		d[n++] = (char)(v < 10 ? '0' + v : 'A' + v - 10);
		x /= base;
	} while (x);
	while (n < width && n < sizeof d)
		d[n++] = '0';
	while (n)
		dos_putc(d[--n]);
}

void CTIL_N(host_write_string)(const char *s) { dos_puts(s); }
void CTIL_N(host_write_dec)(int64_t x)
{
	if (x < 0) {
		dos_putc('-');
		put_num((uint64_t)0 - (uint64_t)x, 10, 1);
	} else
		put_num((uint64_t)x, 10, 1);
}
void CTIL_N(host_write_udec)(uint64_t x) { put_num(x, 10, 1); }
void CTIL_N(host_write_hex)(uint64_t x, uint8_t digits) { put_num(x, 16, digits); }
void CTIL_N(host_newline)(void) { dos_putc('\n'); }
void CTIL_N(host_write_char)(uint32_t c) { dos_putc((int)c); }

/* a thing the DOS host does not have: said once for each WHAT */
static void dos_refuse(const char *what, unsigned *said)
{
	if (*said)
		return;
	*said = 1;
	dos_puts(CTIL_NAME ": not on the DOS host: ");
	dos_puts(what);
	dos_putc('\n');
}
#define REFUSE(what)                                                                                                   \
	do {                                                                                                           \
		static unsigned said_;                                                                                 \
		dos_refuse(what, &said_);                                                                              \
	} while (0)

/* ---- exit and the fatal-error path ---- */

static int exit_status;

void dos_exit(int status)
{
	dos_flush();
	dos_sys(DOS_SYS_EXIT, (uint32_t)status, 0, 0, 0);
	for (;;)
		;
}

void dos_fatal(const char *what, const char *where)
{
	dos_putc('\n');
	dos_puts(CTIL_NAME ": ");
	dos_puts(what);
	dos_puts(" at ");
	dos_puts(where);
	dos_putc('\n');
	dos_exit(70);
}

void CTIL_N(trap)(const char *what, const char *where)
{
	dos_puts(CTIL_NAME ": trap: ");
	dos_fatal(what, where);
}

void CTIL_N(host_mem_outside)(uint32_t ea)
{
	dos_puts(CTIL_NAME ": guest memory offset ");
	put_num(ea, 16, 8);
	dos_puts(" is past the window\n");
	dos_exit(70);
}

void CTIL_N(host_mem_alias)(uint64_t ea)
{
	dos_puts(CTIL_NAME ": guest address ");
	put_num(ea, 16, 16);
	dos_puts(": its bits 59:28 are dropped by the {4:28} host map\n");
	dos_exit(70);
}

void CTIL_N(host_exit_status)(int32_t status) { exit_status = status; }
int32_t CTIL_N(host_stop_requested)(void) { return 0; }

/* ---- the clock ---- */

static uint32_t clock_hz;

static uint64_t usec_now(void)
{
	uint64_t t = dos_clock();
	/* units * 10^6 / Hz in two parts: no overflow for 2^64 / 10^6 units */
	return t / clock_hz * 1000000u + t % clock_hz * 1000000u / clock_hz;
}

static uint64_t usec_start;

uint64_t CTIL_N(host_real_usec)(void) { return usec_now() - usec_start + 1; }

void CTIL_N(host_sleep_usec)(uint64_t us)
{
	uint64_t end = usec_now() + us;
	dos_flush();
	while (usec_now() < end)
		;
}

uint64_t CTIL_N(host_time_usec)(uint32_t clock)
{
	if (clock != 0)
		REFUSE("the date (host_time_usec 1): the epoch's microseconds are 0");
	return clock != 0 ? 0 : usec_now() - usec_start;
}

uint64_t CTIL_N(host_sched_usec)(void) { return usec_now(); }

static uint64_t guest_clock_ns(void) { return (usec_now() - usec_start) * 1000u; }

uint64_t CTIL_N(host_timebase)(void)
{
	uint64_t ns = guest_clock_ns();
	return ns / 1000000000u * 79800000u + ns % 1000000000u * 798u / 10000u;
}

uint64_t CTIL_N(host_a64_counter)(void)
{
	uint64_t ns = guest_clock_ns();
	return ns / 1000000000u * 19200000u + ns % 1000000000u * 192u / 10000u;
}

uint64_t CTIL_N(host_a32_counter)(void) { return CTIL_N(host_a64_counter)(); }

/* ---- the command line and the settings ---- */

#define ARGS_MAX 32
static int CTIL_N(argc);
static char *CTIL_N(argv)[ARGS_MAX + 1];
static char args_copy[128];

/* the loader's argument string split at blanks; argv[0] is the program */
static void args_split(void)
{
	const char *s = (const char *)(uintptr_t)(uint32_t)dos_sys(DOS_X_ARGS, 0, 0, 0, 0);
	char *p = args_copy;
	size_t n = strlen(s);
	if (n >= sizeof args_copy)
		n = sizeof args_copy - 1;
	memcpy(args_copy, s, n);
	args_copy[n] = 0;
	CTIL_N(argv)[0] = (char *)CTIL_NAME;
	CTIL_N(argc) = 1;
	for (;;) {
		while (*p == ' ' || *p == '\t')
			*p++ = 0;
		if (!*p || CTIL_N(argc) == ARGS_MAX)
			break;
		CTIL_N(argv)[CTIL_N(argc)++] = p;
		while (*p && *p != ' ' && *p != '\t')
			p++;
	}
	CTIL_N(argv)[CTIL_N(argc)] = NULL;
}

/* settings the command line gave (host_arg_setting): before the DOS environment */
#define SET_MAX 16
static struct {
	char name[40];
	const char *value;
} settings[SET_MAX];
static unsigned settings_n;

const char *dos_getenv(const char *name)
{
	const char *e = (const char *)(uintptr_t)(uint32_t)dos_sys(DOS_X_ENV, 0, 0, 0, 0);
	size_t n = strlen(name);
	unsigned i;
	for (i = 0; i < settings_n; i++)
		if (!strcmp(settings[i].name, name))
			return settings[i].value;
	/* the block: NAME=value strings, an empty one last; DOS keeps names upper case */
	while (*e) {
		size_t k = strlen(e);
		if (k > n && e[n] == '=' && !strncmp(e, name, n))
			return e + n + 1;
		e += k + 1;
	}
	return NULL;
}

int32_t CTIL_N(host_arg_byte)(uint32_t i, uint32_t k)
{
	const char *a;
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -2;
	a = CTIL_N(argv)[i + 1];
	return k < strlen(a) ? (unsigned char)a[k] : -1;
}

int32_t CTIL_N(host_arg_setting)(const char *name, uint32_t i)
{
	size_t p = strlen(CTIL_ENV_PREFIX), n = strlen(name);
	if ((int64_t)i + 1 >= CTIL_N(argc) || settings_n == SET_MAX || p + n >= sizeof settings[0].name)
		return -1;
	memcpy(settings[settings_n].name, CTIL_ENV_PREFIX, p);
	memcpy(settings[settings_n].name + p, name, n + 1);
	settings[settings_n].value = CTIL_N(argv)[i + 1];
	settings_n++;
	return 0;
}

int32_t CTIL_N(host_arg)(uint32_t i, uint32_t ea, uint32_t max)
{
	size_t n;
	if ((int64_t)i + 1 >= CTIL_N(argc))
		return -1;
	n = strlen(CTIL_N(argv)[i + 1]);
	if (n > max)
		n = max;
	if (n > CTIL_N(mem_room)(ea))
		n = (size_t)CTIL_N(mem_room)(ea);
	memcpy(CTIL_N(mem_at)(ea), CTIL_N(argv)[i + 1], n);
	return (int32_t)n;
}

/* ---- host files (src/lib/hosts.lisp) ---- */

#define HOST_FILE_MAX 16
static int32_t host_fd[HOST_FILE_MAX] = {-1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1, -1};

static char *guest_string(uint32_t ea, uint32_t len, char *buf, size_t size)
{
	uint32_t i;
	if (len >= size)
		return NULL;
	for (i = 0; i < len; i++)
		buf[i] = (char)*CTIL_N(mem_at)((uint32_t)(ea + i));
	buf[len] = 0;
	return buf;
}

int32_t CTIL_N(host_file_open)(uint32_t path, uint32_t len)
{
	char name[128];
	int h;
	int32_t fd;
	if (!guest_string(path, len, name, sizeof name))
		return -1;
	for (h = 0; h < HOST_FILE_MAX && host_fd[h] >= 0; h++)
		;
	if (h == HOST_FILE_MAX)
		return -6;
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)name, 0, 0, 0);
	if (fd < 0)
		return -1;
	host_fd[h] = fd;
	return h;
}

static int32_t host_file_fd(uint32_t h) { return h < HOST_FILE_MAX ? host_fd[h] : -1; }

int64_t CTIL_N(host_file_size)(uint32_t h)
{
	int32_t fd = host_file_fd(h), n;
	if (fd < 0)
		return -4;
	n = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	return n < 0 ? -5 : (int64_t)(uint32_t)n;
}

/* N bytes from OFF to guest memory at EA: the whole pages mapped (X_MAPFILE) when EA's host
 * address and OFF are both on page boundaries, the rest read */
int64_t CTIL_N(host_file_read)(uint32_t h, uint64_t off, uint32_t ea, uint32_t n)
{
	int32_t fd = host_file_fd(h);
	uint64_t room = CTIL_N(mem_room)(ea), done = 0;
	uint32_t at = (uint32_t)(uintptr_t)(CTIL_N(mem) + ea);
	int64_t size;
	if (fd < 0)
		return -4;
	if (n > room)
		n = (uint32_t)room;
	size = CTIL_N(host_file_size)(h);
	if (size < 0)
		return -5;
	if ((uint64_t)size <= off)
		return 0;
	if (n > (uint64_t)size - off)
		n = (uint32_t)((uint64_t)size - off);
	if (!(at & 0xFFF) && !(off & 0xFFF) && n >= 0x10000 && off < 0x80000000u) {
		uint32_t whole = n & ~0xFFFu;
		if (dos_sys(DOS_X_MAPFILE, at, (uint32_t)fd, (uint32_t)off, whole) == 0)
			done = whole;
	}
	if (done < n) {
		if (dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)(off + done), 0, 0) < 0)
			return -5;
		while (done < n) {
			int32_t k = dos_sys(DOS_SYS_READ, (uint32_t)fd, at + (uint32_t)done, (uint32_t)(n - done), 0);
			if (k < 0)
				return -5;
			if (k == 0)
				break;
			done += (uint32_t)k;
		}
	}
	return (int64_t)done;
}

int32_t CTIL_N(host_file_close)(uint32_t h)
{
	int32_t fd = host_file_fd(h);
	if (fd < 0)
		return -4;
	dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	host_fd[h] = -1;
	return 0;
}

int32_t CTIL_N(host_file_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	(void)path, (void)len, (void)index, (void)name, (void)max;
	REFUSE("directory entries (host_file_dirent)");
	return -1;
}

void CTIL_N(host_write_bytes)(uint32_t ea, uint32_t len)
{
	uint32_t i;
	for (i = 0; i < len; i++)
		dos_putc(*CTIL_N(mem_at)((uint32_t)(ea + i)));
}

int32_t CTIL_N(host_disc_key)(uint32_t ea)
{
	(void)ea;
	return -1;
}

int32_t CTIL_N(host_npdrm_license)(uint32_t cid, uint32_t ea)
{
	(void)cid, (void)ea;
	return -1;
}

/* ---- the guest file system below FS_ROOT (default KITFS) ---- */

enum { FS_ENOENT = -1, FS_EEXIST = -2, FS_EISDIR = -3, FS_EBADF = -4, FS_EIO = -5, FS_EMFILE = -6,
       FS_EINVAL = -7, FS_ENOTDIR = -8, FS_ENOTEMPTY = -9 };

/* the DOS path of the LEN-byte guest path at EA: the root, then the path with '/' as '\' */
static char *fs_path(uint32_t ea, uint32_t len, char *buf, size_t size)
{
	const char *root = dos_getenv(CTIL_ENV("FS_ROOT"));
	size_t r, i;
	if (!root || !*root)
		root = "KITFS";
	r = strlen(root);
	if (r + len + 1 > size)
		return NULL;
	memcpy(buf, root, r);
	for (i = 0; i < len; i++) {
		char c = (char)*CTIL_N(mem_at)((uint32_t)(ea + i));
		buf[r + i] = c == '/' ? '\\' : c;
	}
	buf[r + len] = 0;
	return buf;
}

#define FS_MAX 16
static int32_t fs_fd[FS_MAX];
static uint8_t fs_used[FS_MAX];

static int32_t fs_handle(uint32_t h) { return h < FS_MAX && fs_used[h] ? fs_fd[h] : -1; }

int32_t CTIL_N(host_fs_open)(uint32_t path, uint32_t len, uint32_t flags)
{
	char p[128];
	int h;
	int32_t fd;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	for (h = 0; h < FS_MAX && fs_used[h]; h++)
		;
	if (h == FS_MAX)
		return FS_EMFILE;
	/* O_TRUNC or O_CREAT on a write: a new file; else open as it is */
	if ((flags & 3) != 0 && (flags & 01100))
		fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p, 1, 0, 0);
	else
		fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p, (flags & 3) ? 2 : 0, 0, 0);
	if (fd < 0)
		return FS_ENOENT;
	if (flags & 02000)
		dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	fs_fd[h] = fd;
	fs_used[h] = 1;
	return h;
}

int32_t CTIL_N(host_fs_close)(uint32_t h)
{
	int32_t fd = fs_handle(h);
	if (fd < 0)
		return FS_EBADF;
	dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	fs_used[h] = 0;
	return 0;
}

int64_t CTIL_N(host_fs_read)(uint32_t h, uint32_t ea, uint64_t n)
{
	int32_t fd = fs_handle(h), k;
	uint64_t room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return FS_EBADF;
	if (n > room)
		n = room;
	k = dos_sys(DOS_SYS_READ, (uint32_t)fd, (uint32_t)(uintptr_t)CTIL_N(mem_at)(ea), (uint32_t)n, 0);
	return k < 0 ? FS_EIO : (int64_t)k;
}

int64_t CTIL_N(host_fs_write)(uint32_t h, uint32_t ea, uint64_t n)
{
	int32_t fd = fs_handle(h), k;
	uint64_t room = CTIL_N(mem_room)(ea);
	if (fd < 0)
		return FS_EBADF;
	if (n > room)
		n = room;
	k = dos_sys(DOS_SYS_WRITE, (uint32_t)fd, (uint32_t)(uintptr_t)CTIL_N(mem_at)(ea), (uint32_t)n, 0);
	return k < 0 || (uint64_t)k != n ? FS_EIO : (int64_t)k;
}

int64_t CTIL_N(host_fs_seek)(uint32_t h, int64_t off, uint32_t whence)
{
	int32_t fd = fs_handle(h), r;
	if (fd < 0)
		return FS_EBADF;
	r = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)off, whence > 2 ? 0 : whence, 0);
	return r < 0 ? FS_EINVAL : (int64_t)(uint32_t)r;
}

int64_t CTIL_N(host_fs_size)(uint32_t h)
{
	int32_t fd = fs_handle(h), here, end;
	if (fd < 0)
		return FS_EBADF;
	here = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 1, 0);
	end = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, (uint32_t)here, 0, 0);
	return end < 0 ? FS_EIO : (int64_t)(uint32_t)end;
}

int64_t CTIL_N(host_fs_stat)(uint32_t path, uint32_t len)
{
	char p[128];
	int32_t fd, end;
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	fd = dos_sys(DOS_SYS_OPEN, (uint32_t)(uintptr_t)p, 0, 0, 0);
	if (fd < 0)
		return FS_ENOENT;
	end = dos_sys(DOS_SYS_LSEEK, (uint32_t)fd, 0, 2, 0);
	dos_sys(DOS_SYS_CLOSE, (uint32_t)fd, 0, 0, 0);
	return end < 0 ? FS_EIO : (int64_t)(uint32_t)end;
}

int32_t CTIL_N(host_fs_mkdir)(uint32_t path, uint32_t len)
{
	char p[128];
	const char *root = dos_getenv(CTIL_ENV("FS_ROOT"));
	if (!fs_path(path, len, p, sizeof p))
		return FS_EINVAL;
	dos_sys(DOS_SYS_MKDIR, (uint32_t)(uintptr_t)(root && *root ? root : "KITFS"), 0, 0, 0);
	return dos_sys(DOS_SYS_MKDIR, (uint32_t)(uintptr_t)p, 0, 0, 0) < 0 ? FS_EEXIST : 0;
}

int32_t CTIL_N(host_fs_unlink)(uint32_t path, uint32_t len)
{
	(void)path, (void)len;
	REFUSE("unlink in the guest file system");
	return FS_EIO;
}

int32_t CTIL_N(host_fs_rmdir)(uint32_t path, uint32_t len)
{
	(void)path, (void)len;
	REFUSE("rmdir in the guest file system");
	return FS_EIO;
}

int32_t CTIL_N(host_fs_rename)(uint32_t from, uint32_t flen, uint32_t to, uint32_t tlen)
{
	(void)from, (void)flen, (void)to, (void)tlen;
	REFUSE("rename in the guest file system");
	return FS_EIO;
}

int32_t CTIL_N(host_fs_dirent)(uint32_t path, uint32_t len, uint32_t index, uint32_t name, uint32_t max)
{
	(void)path, (void)len, (void)index, (void)name, (void)max;
	REFUSE("directory entries in the guest file system");
	return FS_ENOENT;
}

int64_t CTIL_N(host_fs_mtime)(uint32_t path, uint32_t len)
{
	(void)path, (void)len;
	return 0;
}

int32_t CTIL_N(host_fs_ftruncate)(uint32_t h, uint64_t size)
{
	(void)h, (void)size;
	REFUSE("ftruncate in the guest file system");
	return FS_EIO;
}

void CTIL_N(host_fs_guest_time)(int64_t seconds) { (void)seconds; }

/* ---- the HLE's log and TTY, the process ---- */

void CTIL_N(host_hle_log)(uint32_t what, const char *module, const char *name, uint32_t id)
{
	dos_puts(what < 2 ? "hle: " : "lv2: ");
	dos_puts(what == 0 ? "unknown NID " : what == 1 ? "TODO " : what == 2 ? "unknown syscall " : "TODO syscall ");
	if (what < 2)
		dos_puts(module);
	if (what == 1) {
		dos_puts("::");
		dos_puts(name);
	}
	dos_putc(' ');
	put_num(id, what < 2 ? 16 : 10, what < 2 ? 8 : 1);
	if (what > 2) {
		dos_putc(' ');
		dos_puts(name);
	}
	dos_putc('\n');
}

uint32_t CTIL_N(host_tty_write)(uint32_t ch, uint32_t ea, uint32_t len)
{
	(void)ch;
	CTIL_N(host_write_bytes)(ea, len);
	return len;
}

void CTIL_N(host_process_exit)(int32_t status)
{
	dos_puts("process exit ");
	CTIL_N(host_write_dec)(status);
	dos_putc('\n');
	dos_flush();
}

/* ---- pads, the pad script, the control mode: none (no input on the DOS host yet) ---- */

uint64_t CTIL_N(host_pad_state)(uint32_t port)
{
	(void)port;
	return 0;
}
uint32_t CTIL_N(host_pad_axes)(uint32_t port)
{
	(void)port;
	return 0x80808080u;
}
uint64_t CTIL_N(host_pointer)(uint32_t panel)
{
	(void)panel;
	return 0;
}
void CTIL_N(host_pad_script_step)(uint64_t frame) { (void)frame; }
uint32_t CTIL_N(host_control_read)(uint64_t frame)
{
	(void)frame;
	return 0;
}
uint64_t CTIL_N(host_control_arg)(void) { return 0; }

/* ---- save states: none ---- */

uint8_t CTIL_N(host_state_given)(void) { return 0; }
int32_t CTIL_N(host_state_save)(void)
{
	REFUSE("save states");
	return -1;
}
int32_t CTIL_N(host_state_load)(void)
{
	REFUSE("save states");
	return -1;
}

/* ---- audio and the media layer: none ---- */

void CTIL_N(host_audio_block)(uint32_t port, uint32_t ea, uint32_t channels, uint32_t level)
{
	(void)port, (void)ea, (void)channels, (void)level;
}
void CTIL_N(host_audio_period)(uint64_t counter) { (void)counter; }

int32_t CTIL_N(host_media_open)(uint32_t codec)
{
	(void)codec;
	REFUSE("the media layer (no FFmpeg)");
	return -1;
}
int32_t CTIL_N(host_media_open_config)(uint32_t codec, uint32_t ea, uint32_t n, uint32_t align)
{
	(void)ea, (void)n, (void)align;
	return CTIL_N(host_media_open)(codec);
}
void CTIL_N(host_media_close)(uint32_t h) { (void)h; }
void CTIL_N(host_media_put)(uint32_t h, uint32_t i, uint32_t b) { (void)h, (void)i, (void)b; }
int32_t CTIL_N(host_media_decode)(uint32_t h, uint32_t n)
{
	(void)h, (void)n;
	return -1;
}
uint32_t CTIL_N(host_media_channels)(uint32_t h)
{
	(void)h;
	return 0;
}
int32_t CTIL_N(host_media_sample)(uint32_t h, uint32_t ch, uint32_t i)
{
	(void)h, (void)ch, (void)i;
	return 0;
}
int32_t CTIL_N(host_media_input)(uint32_t h, uint32_t ea, uint32_t n)
{
	(void)h, (void)ea, (void)n;
	return -1;
}
uint32_t CTIL_N(host_media_width)(uint32_t h)
{
	(void)h;
	return 0;
}
uint32_t CTIL_N(host_media_height)(uint32_t h)
{
	(void)h;
	return 0;
}
uint32_t CTIL_N(host_media_components)(uint32_t h)
{
	(void)h;
	return 0;
}
uint32_t CTIL_N(host_media_color)(uint32_t h)
{
	(void)h;
	return 0;
}
int32_t CTIL_N(host_media_image)(uint32_t h, uint32_t ea, uint32_t pitch, uint32_t format)
{
	(void)h, (void)ea, (void)pitch, (void)format;
	return -1;
}

/* ---- the recompiler's code cache (src/rec/hosts.lisp): a region of the loader, at
 * DOS_CODE_BASE; an i486 has no execute protection and snoops its own stores (a jump after the
 * copy is enough: Intel486 Programmer's Reference Manual, self-modifying code) ---- */

#define CODE_FULL 0xFFFFFFFFu
static uint32_t code_used;
static uint8_t code_ready;

void CTIL_N(host_code_reset)(void) { code_used = 0; }

uint32_t CTIL_N(host_code_commit)(const uint8_t *buf, uint32_t len)
{
	uint32_t at = code_used;
	if (!code_ready) {
		dos_sys(DOS_X_REGION, DOS_CODE_BASE, DOS_CODE_SIZE, 0, 0);
		code_ready = 1;
	}
	if ((uint64_t)at + len > DOS_CODE_SIZE)
		return CODE_FULL;
	memcpy((uint8_t *)(uintptr_t)(DOS_CODE_BASE + at), buf, len);
	code_used = (at + len + 15) & ~15u;
	return at;
}

uint32_t CTIL_N(host_code_run)(uint32_t entry, void *cpu)
{
	uint32_t (*fn)(void *, uint8_t *);
	void *p = (void *)(uintptr_t)(DOS_CODE_BASE + entry);
	memcpy(&fn, &p, sizeof fn);
	return fn(cpu, CTIL_N(mem));
}

/* ---- dumps and records: none ---- */

int32_t CTIL_N(host_rsx_dump_open)(uint32_t kind, uint64_t id)
{
	(void)kind, (void)id;
	return -1;
}
void CTIL_N(host_rsx_dump_word)(uint32_t w) { (void)w; }
void CTIL_N(host_rsx_dump_close)(void) {}
void CTIL_N(host_ps1_gpu_record)(uint32_t port, uint32_t w) { (void)port, (void)w; }

/* ---- guest memory, the wide space, compare-and-swap (one thread: no locks) ---- */

uint64_t CTIL_N(host_mem_hash)(uint32_t ea, uint32_t bytes)
{
	uint64_t h = 0xCBF29CE484222325ull;
	uint32_t i;
	for (i = 0; i < bytes; i++)
		h = (h ^ *CTIL_N(mem_at)((uint32_t)(ea + i))) * 0x100000001B3ull;
	return h;
}

void CTIL_N(host_wmem_reserve)(uint8_t bits)
{
	if (CTIL_N(wmem))
		return;
	if (bits > 30)
		dos_fatal("a wide guest space past 1 GiB", "CTIL_N(host_wmem_reserve)");
	dos_sys(DOS_X_REGION, DOS_WMEM_BASE, (1u << bits) + 4096u, 0, 0);
	CTIL_N(wmem) = (uint8_t *)(uintptr_t)DOS_WMEM_BASE;
}

void CTIL_N(host_cas_lock)(void) {}
void CTIL_N(host_cas_unlock)(void) {}
void CTIL_N(host_line_lock)(uint64_t ea) { (void)ea; }
void CTIL_N(host_line_unlock)(uint64_t ea) { (void)ea; }

uint8_t CTIL_N(host_wmem_cas128)(uint64_t ea, uint64_t oldlo, uint64_t oldhi, uint64_t newlo, uint64_t newhi)
{
	uint8_t r = CTIL_N(host_wmem_read64)(ea) == oldlo && CTIL_N(host_wmem_read64)(ea + 8) == oldhi;
	if (r) {
		CTIL_N(host_wmem_write64)(ea, newlo);
		CTIL_N(host_wmem_write64)(ea + 8, newhi);
	}
	return r;
}

/* ---- the thread machinery's host mode: none (a DOS build runs its guests' threads in turn,
 * XSPE_THREADS_HOST off) ---- */

int32_t CTIL_N(host_sched_start)(uint32_t slot)
{
	(void)slot;
	REFUSE("host threads");
	return -1;
}
void CTIL_N(host_sched_lock)(void) {}
void CTIL_N(host_sched_unlock)(void) {}
void CTIL_N(host_sched_wait)(uint32_t who, uint64_t usec)
{
	(void)who;
	CTIL_N(host_sleep_usec)(usec);
}
void CTIL_N(host_sched_signal)(uint32_t who) { (void)who; }
void CTIL_N(host_sched_broadcast)(void) {}
uint32_t CTIL_N(host_sched_self)(void) { return 64; }

/* ---- start-up ---- */

/* the entry the description defines with (define-entry ... "main" ...) */
void CTIL_N(main)(void);

/* the ELF's constructors (ctilrt.h's x87 set-up is one), in their order */
extern void (*__init_array_start[])(void);
extern void (*__init_array_end[])(void);

void dos_start(void);
void dos_start(void)
{
	void (**f)(void);
	/* the x87 at 53 bits of precision (the loader's FNINIT leaves 64): ctilrt.h's rounding
	 * needs it before any double operation */
	CTIL_N(fpu_init)();
	for (f = __init_array_start; f < __init_array_end; f++)
		(*f)();
	clock_hz = (uint32_t)dos_sys(DOS_X_CLOCKHZ, 0, 0, 0, 0);
	if (!clock_hz)
		clock_hz = 1193182;
	usec_start = usec_now();
	args_split();
	dos_sys(DOS_X_REGION, DOS_MEM_BASE, (uint32_t)CTIL_MEM_SIZE, 0, 0);
	CTIL_N(mem) = (uint8_t *)(uintptr_t)DOS_MEM_BASE;
	CTIL_N(main)();
	dos_exit(exit_status);
}

/* the ELF's entry: the loader leaves the stack 16 bytes below its top */
__asm__(".text\n"
	".globl _start\n"
	"_start:\n"
	"\tandl $-16, %esp\n"
	"\tcall dos_start\n"
	"\thlt\n");
