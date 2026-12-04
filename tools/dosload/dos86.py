#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""dos86.py: run an xspe DOS program (an i386 ELF for XSPE.COM) in 86Box, headless.

  dos86.py --out DIR --loader XSPE.COM --prog PROG.ELF [--data FILE]... [--machine 486|p5]
           [--mem KIB] [--voodoo] [--timeout S] [--env NAME=VALUE]... [--shots S] [--regs S] [-- ARGS...]

The disks, after [OPTN64] dos/mkdisks.sh and dos/run86.py (commit 75bdb30), made under
$XSPE_DOS_CACHE (default ~/.cache/xspe-dos), never in the tree:
  boot.img  FreeDOS 1.4 Lite (the zip $FREEDOS_ZIP, default ~/mb/FD14-LiteUSB.zip) without its
            packages, free space zeroed, made once: FDAUTO.BAT runs C:\\RUN\\RUN.BAT, then powers
            off. DIR/boot.img is the run's copy: C:\\RUN holds XSPE.COM, PROG.ELF, RUN.BAT.
  data.img  FAT32 with a CHS partition (old BIOSes: no LBA, at most 1024 cylinders), each --data
            file once by its path's hash (D:\\F<hash>.<ext>), added under a lock; read only by
            guests. In ARGS, @1, @2 ... name the --data files as the guest sees them.
86Box (~/86Box/build/src/86Box with [OPTN64] dos/86box.patch, which this tree's 86Box has) runs
offscreen as its manager socket's server: ESC every 4 s in the first minute (a fresh machine's
BIOS stops at a CMOS prompt), a screenshot every --shots s, the CPU's registers into
DIR/con.txt every --regs s. The guest's port 0xE9 goes to
DIR/con.txt (XSPECON=1); the loader writes the program's exit code to port 0xEA (XSPEEXIT=1),
which ends 86Box with that status. The exit status: the program's, 124 for a timeout.
The x87 is 86Box's SoftFloat one (fpu_softfloat = 1): with its default x87, case 4 of
tests/lower/x87.lisp (a 64-bit FILD then a store to single) came out rounded twice (5F000000). Machines: 486 (Intel Classic/PCI i420TX, i486DX2-66, no TSC, a Cirrus GD5430 PCI; 16 MiB unless
--mem), p5 (Intel TC430HX, Pentium 200, the board's video; 64 MiB unless --mem). --voodoo adds a
3dfx Voodoo2 (86Box's voodoo_2) on PCI.
"""
import argparse, hashlib, os, shutil, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
CACHE = os.environ.get('XSPE_DOS_CACHE', os.path.expanduser('~/.cache/xspe-dos'))
FREEDOS_ZIP = os.environ.get('FREEDOS_ZIP', os.path.expanduser('~/mb/FD14-LiteUSB.zip'))
BOX = os.environ.get('XSPE_86BOX', os.path.expanduser('~/86Box/build/src/86Box'))
ROMS = os.environ.get('XSPE_86BOX_ROMS', os.path.expanduser('~/86Box-roms'))
DATA_SECTORS = 1000 * 16 * 63           # 1000 cylinders, 16 heads, 63 sectors (~492 MiB)
MENV = dict(os.environ, MTOOLS_SKIP_CHECK='1')


def mt(*cmd, **kw):
    subprocess.run(list(cmd), check=True, env=MENV, **kw)


def chs(lba):
    c, r = divmod(lba, 16 * 63)
    h, s = divmod(r, 63)
    return bytes([h, ((c >> 2) & 0xC0) | (s + 1), c & 0xFF])


def boot_base():
    """the FreeDOS boot disk, made once"""
    b = os.path.join(CACHE, 'boot.img')
    if os.path.exists(b):
        return b
    t = tempfile.mkdtemp(dir=CACHE)
    mt('unzip', '-o', '-q', '-d', t, FREEDOS_ZIP, 'FD14LITE.img')
    img = os.path.join(t, 'FD14LITE.img') + '@@32256'
    mt('mdeltree', '-i', img, '::/PACKAGES')
    mt('mdel', '-i', img, '::/SETUP.BAT')
    auto = os.path.join(t, 'fdauto.bat')
    with open(auto, 'wb') as f:
        f.write(b'@echo off\r\nSET DOSDIR=\\FREEDOS\r\nSET PATH=%DOSDIR%\\BIN\r\nC:\r\nCD \\RUN\r\n'
                b'CALL RUN.BAT\r\nC:\r\nFDAPM POWEROFF\r\n')
    mt('mcopy', '-o', '-i', img, auto, '::/FDAUTO.BAT')
    out = subprocess.run(['mdir', '-i', img, '::/'], env=MENV, capture_output=True, text=True).stdout
    free = int([l for l in out.splitlines() if 'bytes free' in l][0].split('bytes free')[0].replace(' ', ''))
    zero = os.path.join(t, 'zero')
    with open(zero, 'wb') as f:
        f.truncate((free // 65536 - 1) * 65536)
    mt('mcopy', '-i', img, zero, '::/ZERO.BIN')
    mt('mdel', '-i', img, '::/ZERO.BIN')
    os.replace(os.path.join(t, 'FD14LITE.img'), b)
    shutil.rmtree(t)
    return b


def data_disk(files):
    """the data disk, with FILES on it once each; their guest names"""
    d = os.path.join(CACHE, 'data.img')
    names = []
    for f in files:
        ext = os.path.splitext(f)[1][1:4].upper() or 'BIN'
        names.append('F%s.%s' % (hashlib.md5(os.path.realpath(f).encode()).hexdigest()[:7].upper(), ext))
    script = ['set -e']
    script.append('if [ ! -f "%s" ]; then truncate -s %d "%s.new"; python3 "%s" --mbr "%s.new";'
                  ' mformat -i "%s.new@@1048576" -F -T %d -H 2048 -h 16 -s 63 -v DATA ::; mv "%s.new" "%s"; fi'
                  % (d, DATA_SECTORS * 512, d, os.path.abspath(__file__), d, d, DATA_SECTORS - 2048, d, d))
    for f, n in zip(files, names):
        script.append('mdir -b -i "%s@@1048576" ::/%s >/dev/null 2>&1 || mcopy -i "%s@@1048576" "%s" ::/%s'
                      % (d, n, d, os.path.realpath(f), n))
    mt('lockf', '-k', os.path.join(CACHE, 'data.lock'), 'sh', '-c', '\n'.join(script))
    return d, ['D:\\' + n for n in names]


def write_mbr(path):
    e = b'\0' + chs(2048) + bytes([0x0B]) + chs(DATA_SECTORS - 1) + \
        (2048).to_bytes(4, 'little') + (DATA_SECTORS - 2048).to_bytes(4, 'little')
    with open(path, 'r+b') as f:
        f.seek(446)
        f.write(e)
        f.seek(510)
        f.write(b'\x55\xaa')


def main():
    if len(sys.argv) == 3 and sys.argv[1] == '--mbr':
        write_mbr(sys.argv[2])
        return 0
    ap = argparse.ArgumentParser()
    ap.add_argument('--out', required=True)
    ap.add_argument('--loader', required=True)
    ap.add_argument('--prog', required=True)
    ap.add_argument('--data', action='append', default=[])
    ap.add_argument('--machine', default='486')
    ap.add_argument('--mem', type=int)
    ap.add_argument('--voodoo', action='store_true')
    ap.add_argument('--timeout', type=float, default=1800)
    ap.add_argument('--shots', type=float, default=0)
    ap.add_argument('--regs', type=float, default=0)
    ap.add_argument('--env', action='append', default=[])
    ap.add_argument('args', nargs='*')
    a = ap.parse_args()
    os.makedirs(CACHE, exist_ok=True)
    out = os.path.abspath(a.out)
    vm = os.path.join(out, 'vm')
    shutil.rmtree(vm, ignore_errors=True)
    os.makedirs(vm)
    base = boot_base()
    data, dnames = data_disk(a.data)
    args = []
    for x in a.args:
        for i, n in enumerate(dnames):
            x = x.replace('@%d' % (i + 1), n)
        args.append(x)
    boot = os.path.join(out, 'boot.img')
    shutil.copyfile(base, boot)
    img = boot + '@@32256'
    mt('mmd', '-i', img, '::/RUN')
    mt('mcopy', '-i', img, a.loader, '::/RUN/XSPE.COM')
    mt('mcopy', '-i', img, a.prog, '::/RUN/PROG.ELF')
    bat = os.path.join(out, 'run.bat')
    with open(bat, 'wb') as f:
        for e in ['XSPECON=1', 'XSPEEXIT=1'] + a.env:
            f.write(b'SET %s\r\n' % e.encode())
        line = 'XSPE PROG.ELF %s' % ' '.join(args)
        if len(line) > 126:
            sys.exit('dos86.py: the command line passes 126 bytes: ' + line)
        f.write(line.encode() + b'\r\n')
    mt('mcopy', '-i', img, bat, '::/RUN/RUN.BAT')
    if a.machine == '486':
        machine, family, speed, multi, mem, gfx = 'alfredo', 'i486dx2', 66666666, 2, 16384, 'cl_gd5430_pci'
    elif a.machine == 'p5':
        machine, family, speed, multi, mem, gfx = 'tc430hx', 'pentium_p54c', 200000000, 3, 65536, 'internal'
    else:
        sys.exit('dos86.py: --machine 486 or p5')
    mem = a.mem or mem
    with open(os.path.join(vm, '86box.cfg'), 'w') as f:
        f.write('[General]\nconfirm_exit = 0\nconfirm_reset = 0\nconfirm_save = 0\nvid_renderer = qt_software\n\n'
                '[Machine]\nmachine = %s\ncpu_family = %s\ncpu_speed = %d\ncpu_multi = %d\ncpu_use_dynarec = 1\n'
                'fpu_type = internal\nfpu_softfloat = 1\nmem_size = %d\ntime_sync = disabled\n\n'
                '[Video]\ngfxcard = %s\n%s\n'
                '[Storage controllers]\nhdc = internal\n\n'
                '[Hard disks]\nhdd_01_parameters = 63, 16, 65, 0, ide\nhdd_01_fn = %s\nhdd_01_ide_channel = 0:0\n'
                'hdd_02_parameters = 63, 16, 1000, 0, ide\nhdd_02_fn = %s\nhdd_02_ide_channel = 0:1\n\n%s'
                % (machine, family, speed, multi, mem, gfx, 'voodoo = 1\n' if a.voodoo else '', boot, data,
                   '[3Dfx Voodoo Graphics]\ntype = voodoo_2\n' if a.voodoo else ''))
    con = os.path.join(out, 'con.txt')
    if os.path.exists(con):
        os.unlink(con)
    sock = os.path.join(vm, 'mgr.sock')
    srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    srv.bind(sock)
    srv.listen(1)
    env = dict(os.environ, QT_QPA_PLATFORM='offscreen', O64_DEBUGCON=con, O64_EXITPORT='1',
               **{'86BOX_MANAGER_SOCKET': sock})
    log = open(os.path.join(vm, 'run86.log'), 'w')
    p = subprocess.Popen([BOX, '-P', vm, '-R', ROMS, '-N', '-L', os.path.join(vm, '86box.log')],
                         env=env, stdout=log, stderr=subprocess.STDOUT)
    srv.settimeout(120)                 # (86Box can be slow to start)
    try:
        c, _ = srv.accept()
    except socket.timeout:
        c = None
    keys = [t for t in range(4, 61, 4)]
    t0 = time.time()
    nshot = a.shots
    nregs = a.regs
    rc = 124
    try:
        while time.time() - t0 < a.timeout:
            if p.poll() is not None:
                rc = p.returncode
                break
            now = time.time() - t0
            if c and keys and now >= keys[0]:
                keys.pop(0)
                c.sendall(b'key 01\n')
            if c and a.shots and now >= nshot:
                c.sendall(b'screenshot\n')
                nshot += a.shots
            if c and a.regs and now >= nregs:
                c.sendall(b'regs\n')
                nregs += a.regs
            time.sleep(0.25)
    finally:
        if p.poll() is None:
            if c:
                try:
                    c.sendall(b'screenshot\n')
                    time.sleep(2)
                except OSError:
                    pass
            p.send_signal(1)            # (86Box ignores SIGTERM)
            try:
                p.wait(10)
            except subprocess.TimeoutExpired:
                p.kill()
                p.wait()
        srv.close()
        os.unlink(sock)
    print('dos86: status %d after %.0f s' % (rc, time.time() - t0))
    return rc


if __name__ == '__main__':
    sys.exit(main())
