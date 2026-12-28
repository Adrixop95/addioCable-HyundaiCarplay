#!/bin/bash
# desk test of libhudshim.so's write() interposer and frame filter (host build): a pty stands in for
# the micom UART, test/fake_mm.c (named micommanager_userspace) for micommanager.
set -eu
D=$(cd "$(dirname "$0")/.." && pwd)
W=${1:-$(mktemp -d)}; mkdir -p "$W"; rm -f "$W"/*
gcc -shared -fPIC -O2 -Wall -Wextra -fvisibility=hidden -Wl,-soname,libhudshim_host.so \
  -DSHIM_TTY="\"$W/tty\"" -DSHIM_FLAG="\"$W/flag\"" -DSHIM_LOG="\"$W/shim.log\"" \
  -o "$W/libhudshim_host.so" "$D/hudshim.c" -ldl
gcc -O2 -Wall -o "$W/micommanager_userspace" "$D/test/fake_mm.c" -L"$W" -Wl,--no-as-needed -lhudshim_host -Wl,-rpath,"$W"
readelf -dW "$W/micommanager_userspace" | grep NEEDED | head -1 | grep -q libhudshim_host || { echo "FAIL shim not first"; exit 1; }
python3 -I - "$W" <<'PY'
import os, sys, subprocess, tty, time, select
w = sys.argv[1]
m, s = os.openpty(); tty.setraw(s)
os.symlink(os.ttyname(s), w + "/tty")
p = subprocess.Popen([w + "/micommanager_userspace", w + "/tty", w + "/flag"])
got = b""
while True:
    r, _, _ = select.select([m], [], [], 1.0)
    if r:
        got += os.read(m, 4096)
    elif p.poll() is not None:
        break
def fr(op, id, d):
    b = bytes([0xAA, 4, op, 0x0B if op == 0 else 2 + 1 + len(d) + 1, id >> 8, id & 255, 8 if op == 0 else len(d)]) + d + (b"\0" if op == 3 else b"")
    x = 0
    for c in b: x ^= c
    return b + bytes([x])
nav1 = fr(0, 0x4CC, bytes([8, 0, 0, 0x1e, 0, 0, 0, 0])); oth = fr(0, 0x4D8, bytes.fromhex("ff13ffff7fffffff"))
nav2 = fr(0, 0x4E8, bytes.fromhex("ffffff1effff6000")); txt = fr(3, 0x6E7, b"\xF0\0\0")
free = nav1 + oth + nav2 + oth + txt + b"hello"
own = oth + oth + b"hello"
ok = got == free + own
print("PASS" if ok else "FAIL", "without the flag everything goes through, with it the nav frames are left out")
if not ok:
    print("expected", (free + own).hex()); print("got     ", got.hex())
log = open(w + "/shim.log").read()
print(log)
for want in ("loaded into micommanager_userspace", "CarPlay guides", "not whole micom frames"):
    print("PASS" if want in log else "FAIL", "log:", want)
if not (ok and all(x in log for x in ("loaded into micommanager_userspace", "CarPlay guides"))):
    sys.exit(1)
PY

# Issue #66: HV battery preconditioning cancel filter (0x04ED / 0x00C7)
mkdir -p "$W/pc"
cat > "$W/pc/precond_mm.c" <<'EOF'
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>
#include <utime.h>
#include <time.h>

static void frame(uint8_t *f, size_t *n, uint16_t id, const uint8_t d[8]) {
    size_t k = 0;
    f[k++] = 0xAA; f[k++] = 0x04; f[k++] = 0x00; f[k++] = 0x0B;
    f[k++] = id >> 8; f[k++] = id & 0xFF; f[k++] = 8;
    memcpy(f + k, d, 8); k += 8;
    uint8_t x = 0;
    for (size_t i = 0; i < k; i++) x ^= f[i];
    f[k++] = x;
    *n = k;
}

static void burst(int fd) {
    uint8_t f_ed[32], f_c7[32], f_eb[32], f_645[32], f_cc[32], mix[64];
    size_t ned, nc7, neb, n645, ncc;
    const uint8_t d1[8] = {0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08};
    const uint8_t d2[8] = {0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80};
    const uint8_t d3[8] = {0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00, 0x11};
    const uint8_t d4[8] = {0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99};
    const uint8_t d5[8] = {0x08, 0x00, 0x00, 0x1e, 0x00, 0x00, 0x00, 0x00};
    frame(f_ed, &ned, 0x04ED, d1);
    frame(f_c7, &nc7, 0x00C7, d2);
    frame(f_eb, &neb, 0x04EB, d3);
    frame(f_645, &n645, 0x0645, d4);
    frame(f_cc, &ncc, 0x04CC, d5);
    /* Write 0x04ED + 0x04EB in one write, then 0x00C7, 0x0645, 0x04CC individually */
    memcpy(mix, f_ed, ned);
    memcpy(mix + ned, f_eb, neb);
    (void)!write(fd, mix, ned + neb);
    (void)!write(fd, f_c7, nc7);
    (void)!write(fd, f_645, n645);
    (void)!write(fd, f_cc, ncc);
}

int main(int argc, char **argv) {
    const char *tty = argv[1], *hud_flag = argv[2], *pc_flag = argv[3];
    int fd = open(tty, O_WRONLY | O_NOCTTY);
    if (fd < 0) { perror("open tty"); return 1; }
    struct termios tio;
    tcgetattr(fd, &tio); cfmakeraw(&tio); tcsetattr(fd, TCSANOW, &tio);
    /* Phase 1: om_precond_own fresh, om_hud_own absent -> drop 0x04ED & 0x00C7, pass 0x04EB/0x0645/0x04CC */
    unlink(hud_flag);
    FILE *f = fopen(pc_flag, "w"); fputs("1", f); fclose(f);
    burst(fd);
    /* Wait > 100 ms so precond_owned() 100 ms cache expires */
    usleep(150000);
    /* Phase 2: om_precond_own absent, om_hud_own fresh -> pass 0x04ED/0x00C7/0x04EB/0x0645, drop 0x04CC */
    unlink(pc_flag);
    f = fopen(hud_flag, "w"); fputs("1", f); fclose(f);
    burst(fd);
    usleep(150000);
    /* Phase 3: om_precond_own stale (> 10 s), om_hud_own fresh -> pass 0x04ED/0x00C7/0x04EB/0x0645, drop 0x04CC */
    f = fopen(pc_flag, "w"); fputs("1", f); fclose(f);
    struct utimbuf ut;
    ut.actime = ut.modtime = time(NULL) - 20;
    utime(pc_flag, &ut);
    burst(fd);
    (void)argc;
    return 0;
}
EOF
gcc -O2 -Wall -o "$W/pc/micommanager_userspace" "$W/pc/precond_mm.c" -L"$W" -Wl,--no-as-needed -lhudshim_host -Wl,-rpath,"$W"
: > "$W/shim.log"
python3 -I - "$W" <<'PY'
import os, sys, subprocess, tty, select
w = sys.argv[1]
m, s = os.openpty(); tty.setraw(s)
os.unlink(w + "/tty")
os.symlink(os.ttyname(s), w + "/tty")
env = os.environ.copy()
env["OM_HUDSHIM_TEST"] = "1"
env["OM_PRECOND_FLAG"] = w + "/precond_flag"
p = subprocess.Popen([w + "/pc/micommanager_userspace", w + "/tty", w + "/flag", w + "/precond_flag"], env=env)
got = b""
while True:
    r, _, _ = select.select([m], [], [], 1.0)
    if r:
        got += os.read(m, 4096)
    elif p.poll() is not None:
        break
def fr(id, d):
    b = bytes([0xAA, 4, 0, 0x0B, id >> 8, id & 255, 8]) + d
    x = 0
    for c in b: x ^= c
    return b + bytes([x])
f_ed  = fr(0x04ED, bytes([0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08]))
f_c7  = fr(0x00C7, bytes([0x10, 0x20, 0x30, 0x40, 0x50, 0x60, 0x70, 0x80]))
f_eb  = fr(0x04EB, bytes([0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00, 0x11]))
f_645 = fr(0x0645, bytes([0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99]))
f_cc  = fr(0x04CC, bytes([0x08, 0x00, 0x00, 0x1e, 0x00, 0x00, 0x00, 0x00]))
# Phase 1: precond fresh, hud absent -> 0x04ED & 0x00C7 dropped; 0x04EB, 0x0645, 0x04CC pass
p1 = f_eb + f_645 + f_cc
# Phase 2: precond absent, hud fresh -> 0x04ED, 0x04EB, 0x00C7, 0x0645 pass; 0x04CC dropped
p2 = f_ed + f_eb + f_c7 + f_645
# Phase 3: precond stale (>10s), hud fresh -> 0x04ED, 0x04EB, 0x00C7, 0x0645 pass; 0x04CC dropped
p3 = f_ed + f_eb + f_c7 + f_645
exp = p1 + p2 + p3
ok = (got == exp)
print("PASS" if ok else "FAIL", "precond filter: fresh drops 0x04ED/0x00C7, absent/stale passes them even when hud_own is fresh")
if not ok:
    print("expected", exp.hex())
    print("got     ", got.hex())
log = open(w + "/shim.log").read()
has_ed_log = "precond: dropped AppNavi cancel frame 16 bytes: aa 04 00 0b 04 ed" in log
has_c7_log = "precond: dropped AppNavi cancel frame 16 bytes: aa 04 00 0b 00 c7" in log
print("PASS" if has_ed_log else "FAIL", "log: 0x04ED drop hex logged")
print("PASS" if has_c7_log else "FAIL", "log: 0x00C7 drop hex logged")
if not (ok and has_ed_log and has_c7_log):
    print(log)
    sys.exit(1)
PY

# Issues #80 / #81: RX read() interposer (SWRC 0x08<->0x09 swap, MAP/NAV & MODE intercept + FIFO, split reads, non-blocking never-EOF)
mkdir -p "$W/rx"
cat > "$W/rx/rx_mm.c" <<'EOF'
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <termios.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    int fd = open(argv[1], O_RDONLY | O_NOCTTY | O_NONBLOCK);
    if (fd < 0) { perror("open tty"); return 1; }
    struct termios tio;
    if (tcgetattr(fd, &tio) == 0) { cfmakeraw(&tio); tcsetattr(fd, TCSANOW, &tio); }
    int out = open(argv[2], O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (out < 0) { perror("open out"); return 1; }
    uint8_t buf[1024];
    int eof_zero = 0;
    for (int spins = 0; spins < 80; spins++) {
        ssize_t n = read(fd, buf, sizeof buf);
        if (n > 0) {
            (void)!write(out, buf, (size_t)n);
            spins = 0;
        } else if (n == 0) {
            eof_zero++;
            break;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            usleep(10000);
        } else {
            perror("read");
            return 1;
        }
    }
    close(out);
    close(fd);
    /* Return 3 if a suppressed frame ever falsely returned 0 EOF on O_NONBLOCK */
    return eof_zero ? 3 : 0;
}
EOF
gcc -O2 -Wall -o "$W/rx/micommanager_userspace" "$W/rx/rx_mm.c" -L"$W" -Wl,--no-as-needed -lhudshim_host -Wl,-rpath,"$W"
python3 -I - "$W" <<'PY'
import os, sys, subprocess, tty, time, errno

w = sys.argv[1]
def frame(cat, op, payload):
    b = bytes([0xAA, cat, op, len(payload)]) + bytes(payload)
    x = 0
    for c in b: x ^= c
    return b + bytes([x])

fifo_path = w + "/rx/hwkey.fifo"
if os.path.exists(fifo_path): os.unlink(fifo_path)
os.mkfifo(fifo_path, 0o644)
fifo_rd = os.open(fifo_path, os.O_RDONLY | os.O_NONBLOCK)

m, s = os.openpty(); tty.setraw(m); tty.setraw(s)
os.unlink(w + "/tty")
os.symlink(os.ttyname(s), w + "/tty")

swap_f = w + "/rx/swrc_swap"
map_f = w + "/rx/mapkey_mode"
nav_f = w + "/rx/navkey_mode"
media_f = w + "/rx/mediakey_mode"
mode_f = w + "/rx/modekey_mode"
star_f = w + "/rx/starkey_mode"
wheel_f = w + "/rx/wheelkey_mode"
off_f = w + "/rx/hudshim.off"
out_f = w + "/rx/out.bin"

with open(swap_f, "w") as f: f.write("1\n")
with open(map_f, "w") as f: f.write("carplay_maps\n")
with open(nav_f, "w") as f: f.write("carplay_home\n")
with open(media_f, "w") as f: f.write("carplay_nowplaying\n")
with open(mode_f, "w") as f: f.write("climate\n")
with open(star_f, "w") as f: f.write("carplay\n")
with open(wheel_f, "w") as f: f.write("control\n")

env = os.environ.copy()
env["OM_HUDSHIM_TEST"] = "1"
env["OM_SWRC_SWAP"] = swap_f
env["OM_MAPKEY_MODE"] = map_f
env["OM_NAVKEY_MODE"] = nav_f
env["OM_MEDIAKEY_MODE"] = media_f
env["OM_MODEKEY_MODE"] = mode_f
env["OM_STARKEY_MODE"] = star_f
env["OM_WHEELKEY_MODE"] = wheel_f
env["OM_HWKEY_FIFO"] = fifo_path
env["OM_SHIM_OFF"] = off_f
env["OM_HUDSHIM_CACHE_MS"] = "0"

p = subprocess.Popen([w + "/rx/micommanager_userspace", w + "/tty", out_f], env=env)
time.sleep(0.05)

# 1) Split SWRC 0x08 press (3 + 5 bytes) -> must reassemble and swap to 0x09!
f_sw08_p = frame(0x83, 0x73, [0x08, 0x01, 0x00])
f_sw09_p = frame(0x83, 0x73, [0x09, 0x01, 0x00])
f_sw09_l = frame(0x83, 0x73, [0x09, 0x03, 0x00])
f_sw08_l = frame(0x83, 0x73, [0x08, 0x03, 0x00])
os.write(m, f_sw08_p[:3]); time.sleep(0.03); os.write(m, f_sw08_p[3:])
os.write(m, f_sw09_l)
# 2) Suppressed MAP (0x15), NAV (0x16), MEDIA (0x12), MODE (0x07), Console Star (0x17), Wheel Star (0x02) press + release
os.write(m, frame(0x83, 0x70, [0x15, 0x01, 0x00]))  # MAP -> "map\n"
os.write(m, frame(0x83, 0x70, [0x15, 0x02, 0x00]))  # release dropped, no fifo
os.write(m, frame(0x83, 0x70, [0x16, 0x01]))        # NAV -> "nav\n"
os.write(m, frame(0x83, 0x70, [0x16, 0x02]))        # release dropped, no fifo
os.write(m, frame(0x83, 0x70, [0x12, 0x01]))        # MEDIA -> "media\n"
os.write(m, frame(0x83, 0x70, [0x12, 0x02]))        # release dropped, no fifo
os.write(m, frame(0x83, 0x73, [0x07, 0x01, 0x00]))  # MODE (0x07 = 0x1FA) -> "mode\n"
os.write(m, frame(0x83, 0x73, [0x07, 0x02, 0x00]))  # release dropped, no fifo
os.write(m, frame(0x83, 0x70, [0x17, 0x01, 0x00]))  # Console Star -> "panel\n"
os.write(m, frame(0x83, 0x70, [0x17, 0x02, 0x00]))  # release dropped, no fifo
os.write(m, frame(0x83, 0x73, [0x02, 0x01, 0x00]))  # Wheel Star -> "wheel\n"
os.write(m, frame(0x83, 0x73, [0x02, 0x02, 0x00]))  # release dropped, no fifo
# 3) Non-key CAN frame + SWRC PTT/Voice (0x01) must pass untouched!
f_can = frame(0x84, 0x01, [0x01, 0x23, 0xAA, 0x83, 0x73, 0x03, 0x08, 0x01])
f_ptt = frame(0x83, 0x73, [0x01, 0x01, 0x00])
os.write(m, f_can + f_ptt)

rc = p.wait(timeout=5)
got = open(out_f, "rb").read()
fifo_got = b""
while True:
    try:
        chunk = os.read(fifo_rd, 256)
        if not chunk: break
        fifo_got += chunk
    except OSError as e:
        if e.errno in (errno.EAGAIN, errno.EWOULDBLOCK): break
        raise
os.close(fifo_rd); os.close(m); os.close(s)

exp_out = f_sw09_p + f_sw08_l + f_can + f_ptt
exp_fifo = b"map\nnav\nmedia\nmode\npanel\nwheel\n"
ok = (rc == 0 and got == exp_out and fifo_got == exp_fifo)
print("PASS" if ok else "FAIL", "RX pty read(): split swap 0x08<->0x09, MAP/NAV/MEDIA/MODE drop+FIFO, never-EOF, CAN payload safe")
if not ok:
    print("rc=", rc)
    print("exp_out ", exp_out.hex())
    print("got_out ", got.hex())
    print("exp_fifo", exp_fifo)
    print("got_fifo", fifo_got)
    sys.exit(1)
PY
