#!/bin/sh
# tests/hudshim-keys.sh - portable host unit test for libhudshim.so RX key hooks (Issues #80 / #81):
#   - SWRC 0x08 <-> 0x09 swap (short/long press & release) with valid XOR
#   - Split UART reads mid-frame (3 + 5 bytes) across EAGAIN
#   - FrontPannel MAP (0x15), NAV (0x16), MEDIA (0x12), Console Star (0x17) and SWRC MODE (0x07), Wheel Star (0x02) suppression + FIFO notify
#   - SWRC PTT/Voice (0x01) passes through untouched even when MODE (0x07) is intercepted
#   - Never returns 0 EOF when a frame is suppressed on O_NONBLOCK
#   - "off"/empty mode files and hudshim.off disable hooks; non-key CAN payloads pass byte-identical
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/third_party/ioniq5-mods/iap2-bridge/hudshim/hudshim.c}
CC=${CC:-cc}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

awk '/^static int mode_file_active/ { on = 1 } on { print }' "$SRC" > "$TMP/rx.inc"
for sym in 'mode_file_active(' 'rx_cfg_get(' 'hwkey_send(' 'hwkey_take(' 'rx_process_locked(' 'ssize_t read('; do
	grep -qF "$sym" "$TMP/rx.inc" || fail "could not extract $sym from $SRC"
done

cat > "$TMP/t.c" <<'EOF'
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MAX_BUF 4096
#define RX_SWRC_SWAP      1
#define RX_MAP_INT        2
#define RX_MODE_INT       4
#define RX_NAV_INT        8
#define RX_MEDIA_INT      16
#define RX_STAR_PANEL_INT 32
#define RX_STAR_WHEEL_INT 64
#define EXPORT

static int active = 1;
static dev_t tty_rdev = 42;
static unsigned long swrc_swapped, map_dropped, nav_dropped, media_dropped, mode_dropped;
static unsigned long star_panel_dropped, star_wheel_dropped;
static const char *shim_off_path = "hudshim.off";
static const char *swrc_swap_a_path = "swrc_swap_a";
static const char *swrc_swap_b_path = "swrc_swap_b";
static const char *mapkey_mode_path = "mapkey_mode";
static const char *navkey_mode_path = "navkey_mode";
static const char *mediakey_mode_path = "mediakey_mode";
static const char *modekey_mode_path = "modekey_mode";
static const char *starkey_mode_path = "starkey_mode";
static const char *wheelkey_mode_path = "wheelkey_mode";
static const char *hwkey_fifo_path = "hwkey.fifo";
static uint64_t rx_cfg_cache_ms = 0;
static volatile int rx_lock;
static uint8_t rx_in[MAX_BUF];
static size_t rx_in_len;
static uint8_t rx_out[MAX_BUF];
static size_t rx_out_pos, rx_out_len;

static void lg(const char *fmt, ...) { (void)fmt; }
static uint64_t mono_ms_now(void) {
    static uint64_t t = 1000;
    return ++t;
}
static int st_path(const char *p, struct stat *st) { return stat(p, st); }
static int st_fd(int fd, struct stat *st) {
    (void)fd;
    memset(st, 0, sizeof *st);
    st->st_mode = S_IFCHR | 0600;
    st->st_rdev = tty_rdev;
    return 0;
}
static int shim_off(void) {
    struct stat st;
    return st_path(shim_off_path, &st) == 0;
}

/* Mock UART byte queue fed in explicit chunks so we can test split reads & EAGAIN precisely */
static struct {
    uint8_t data[256];
    size_t len;
    int err; /* if > 0, return -1 with errno = err instead of reading data */
} q[64];
static size_t q_head, q_tail;
static void q_reset(void) { q_head = q_tail = 0; rx_in_len = rx_out_pos = rx_out_len = 0; }
static void q_push(const uint8_t *b, size_t n) {
    memcpy(q[q_tail].data, b, n);
    q[q_tail].len = n;
    q[q_tail].err = 0;
    q_tail++;
}
static void q_push_err(int err) {
    q[q_tail].len = 0;
    q[q_tail].err = err;
    q_tail++;
}
static ssize_t raw_read(int fd, void *b, size_t n) {
    (void)fd;
    if (q_head >= q_tail) { errno = EAGAIN; return -1; }
    if (q[q_head].err) {
        int e = q[q_head++].err;
        errno = e;
        return -1;
    }
    size_t take = q[q_head].len < n ? q[q_head].len : n;
    memcpy(b, q[q_head].data, take);
    if (take < q[q_head].len) {
        memmove(q[q_head].data, q[q_head].data + take, q[q_head].len - take);
        q[q_head].len -= take;
    } else {
        q_head++;
    }
    return (ssize_t)take;
}

/* Route SYS_read / SYS_write directly to libc read()/write() under test harness */
static ssize_t host_read(int fd, void *b, size_t n) { return read(fd, b, n); }
static ssize_t host_write(int fd, const void *b, size_t n) { return write(fd, b, n); }
#define SYS_read 1
#define SYS_write 2
static long fake_syscall(int num, int fd, void *buf, size_t n) {
    return num == SYS_read ? (long)host_read(fd, buf, n) : (long)host_write(fd, buf, n);
}
#define syscall(num, fd, buf, n) fake_syscall((num), (fd), (void *)(buf), (n))
#define read shim_read
#include "rx.inc"
#undef read
#undef syscall

static size_t mkframe(uint8_t *out, uint8_t cat, uint8_t op, const uint8_t *pl, size_t plen) {
    out[0] = 0xAA; out[1] = cat; out[2] = op; out[3] = (uint8_t)plen;
    memcpy(out + 4, pl, plen);
    uint8_t x = 0;
    for (size_t i = 0; i < plen + 4; i++) x ^= out[i];
    out[plen + 4] = x;
    return plen + 5;
}
static int xor_ok(const uint8_t *b, size_t n) {
    uint8_t x = 0;
    for (size_t i = 0; i < n; i++) x ^= b[i];
    return x == 0;
}
static void wr_file(const char *p, const char *s) {
    FILE *f = fopen(p, "w");
    fputs(s, f);
    fclose(f);
}
static size_t drain_fifo(int rfd, char *out, size_t max) {
    size_t tot = 0;
    for (;;) {
        ssize_t r = host_read(rfd, out + tot, max - 1 - tot);
        if (r <= 0) break;
        tot += (size_t)r;
    }
    out[tot] = '\0';
    return tot;
}

#define CHECK(c, m) do { if (!(c)) { fprintf(stderr, "FAIL: %s\n", m); exit(1); } } while (0)

int main(void) {
    unlink("hwkey.fifo");
    CHECK(mkfifo("hwkey.fifo", 0644) == 0, "mkfifo");
    int fifo_rd = open("hwkey.fifo", O_RDONLY | O_NONBLOCK);
    CHECK(fifo_rd >= 0, "open fifo_rd");

    uint8_t f[32], f2[32], buf[256];
    char fbuf[128];

    /* 1. All flags off -> fast pass-through untouched */
    unlink("swrc_swap_a"); unlink("swrc_swap_b"); unlink("mapkey_mode"); unlink("navkey_mode"); unlink("mediakey_mode"); unlink("modekey_mode"); unlink("starkey_mode"); unlink("wheelkey_mode"); unlink("hudshim.off");
    q_reset();
    uint8_t pl_08[3] = {0x08, 0x01, 0x00};
    size_t n = mkframe(f, 0x83, 0x73, pl_08, 3);
    q_push(f, n);
    ssize_t r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n && memcmp(buf, f, n) == 0, "all off passes SWRC 0x08 untouched");

    /* 2. swrc_swap via /rw_data/ioniqapp/swrc_swap: swap 0x08<->0x09 across all status values (0x01..0x04) */
    wr_file("swrc_swap_a", "1\n");
    for (uint8_t st = 1; st <= 4; st++) {
        for (uint8_t k = 8; k <= 9; k++) {
            q_reset();
            uint8_t pl[3] = {k, st, 0x00};
            n = mkframe(f, 0x83, 0x73, pl, 3);
            q_push(f, n);
            r = shim_read(99, buf, sizeof buf);
            CHECK(r == (ssize_t)n && buf[4] == (k ^ 1) && buf[5] == st && xor_ok(buf, (size_t)r),
                  "swrc_swap swaps 0x08<->0x09 with valid XOR for all statuses");
        }
    }
    /* Fallback swrc_swap_b (/rw_data/om/iap2/swrc_swap) also works */
    unlink("swrc_swap_a");
    wr_file("swrc_swap_b", "1\n");
    q_reset();
    n = mkframe(f, 0x83, 0x73, pl_08, 3);
    /* 3. Split UART read mid-frame (3 bytes, EAGAIN, then 5 bytes) */
    q_push(f, 3);
    q_push_err(EAGAIN);
    q_push(f + 3, n - 3);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == -1 && errno == EAGAIN, "partial 3-byte frame returns EAGAIN without EOF");
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n && buf[4] == 0x09 && xor_ok(buf, (size_t)r),
          "split 3+5 byte frame reassembled and swapped cleanly");

    /* 4. Independent MAP (0x15), NAV (0x16), MEDIA (0x12), and SWRC MODE (0x07) suppression + FIFO notify */
    wr_file("mapkey_mode", "carplay_maps\n");
    wr_file("navkey_mode", "carplay_home\n");
    wr_file("mediakey_mode", "carplay_nowplaying\n");
    wr_file("modekey_mode", "climate\n");
    q_reset();
    uint8_t m15_3b[3] = {0x15, 0x01, 0x00}; /* MAP */
    uint8_t m15_rel[3] = {0x15, 0x02, 0x00};
    uint8_t m16_2b[2] = {0x16, 0x01};       /* NAV */
    uint8_t m16_lng[2] = {0x16, 0x03};
    uint8_t m12_2b[2] = {0x12, 0x01};       /* MEDIA */
    uint8_t m12_rel[2] = {0x12, 0x02};
    uint8_t md_p[3] = {0x07, 0x01, 0x00};   /* SWRC MODE = 0x07 (0x1FA) */
    uint8_t md_r[3] = {0x07, 0x02, 0x00};
    q_push(f, mkframe(f, 0x83, 0x70, m15_3b, 3));
    q_push(f, mkframe(f, 0x83, 0x70, m15_rel, 3));
    q_push(f, mkframe(f, 0x83, 0x70, m16_2b, 2));
    q_push(f, mkframe(f, 0x83, 0x70, m16_lng, 2));
    q_push(f, mkframe(f, 0x83, 0x70, m12_2b, 2));
    q_push(f, mkframe(f, 0x83, 0x70, m12_rel, 2));
    q_push(f, mkframe(f, 0x83, 0x73, md_p, 3));
    q_push(f, mkframe(f, 0x83, 0x73, md_r, 3));
    r = shim_read(99, buf, sizeof buf);
    /* All frames dropped -> must return -1/EAGAIN, NEVER 0 EOF! */
    CHECK(r == -1 && errno == EAGAIN, "suppressed key frames never return 0 EOF");
    drain_fifo(fifo_rd, fbuf, sizeof fbuf);
    CHECK(strcmp(fbuf, "map\nnav\nmedia\nmode\n") == 0, "FIFO received exact press-only map/nav/media/mode events");

    /* 4a. SWRC PTT/Voice (0x01) must pass through untouched even while modekey_mode is active! */
    q_reset();
    uint8_t ptt_p[3] = {0x01, 0x01, 0x00};
    size_t n_ptt = mkframe(f, 0x83, 0x73, ptt_p, 3);
    q_push(f, n_ptt);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_ptt && memcmp(buf, f, n_ptt) == 0, "SWRC PTT/Voice (0x01) passes untouched when MODE (0x07) is intercepted");
    drain_fifo(fifo_rd, fbuf, sizeof fbuf);
    CHECK(fbuf[0] == '\0', "SWRC PTT/Voice (0x01) emits no FIFO event");

    /* 4b. Independent gating: turning off mapkey_mode passes MAP (0x15) while NAV (0x16) & MEDIA (0x12) stay intercepted */
    wr_file("mapkey_mode", "off\n");
    q_reset();
    size_t n_m15 = mkframe(f, 0x83, 0x70, m15_3b, 3);
    q_push(f, n_m15);
    q_push(f2, mkframe(f2, 0x83, 0x70, m16_2b, 2));
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_m15 && memcmp(buf, f, n_m15) == 0, "mapkey_mode=off passes MAP (0x15) untouched");
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == -1 && errno == EAGAIN, "NAV (0x16) still intercepted while mapkey_mode=off");
    drain_fifo(fifo_rd, fbuf, sizeof fbuf);
    CHECK(strcmp(fbuf, "nav\n") == 0, "FIFO received nav while map passed through");

    /* 4c. Console Star (0x17) and Wheel Star (0x02) pass untouched when starkey_mode/wheelkey_mode are absent/off,
     * and are suppressed + emit "panel\n" / "wheel\n" when owned by IONIQ Tools. */
    uint8_t star_p[3] = {0x17, 0x01, 0x00};
    uint8_t star_r[3] = {0x17, 0x02, 0x00};
    uint8_t wstar_p[3] = {0x02, 0x01, 0x00};
    uint8_t wstar_r[3] = {0x02, 0x02, 0x00};
    q_reset();
    size_t n_wstar = mkframe(f, 0x83, 0x73, wstar_p, 3);
    q_push(f, n_wstar);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_wstar && memcmp(buf, f, n_wstar) == 0, "SWRC Wheel Star (0x02) passes untouched when wheelkey_mode absent");

    wr_file("starkey_mode", "carplay\n");
    wr_file("wheelkey_mode", "control\n");
    q_reset();
    q_push(f, mkframe(f, 0x83, 0x70, star_p, 3));
    q_push(f, mkframe(f, 0x83, 0x70, star_r, 3));
    q_push(f, mkframe(f, 0x83, 0x73, wstar_p, 3));
    q_push(f, mkframe(f, 0x83, 0x73, wstar_r, 3));
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == -1 && errno == EAGAIN, "suppressed Star frames never return 0 EOF");
    drain_fifo(fifo_rd, fbuf, sizeof fbuf);
    CHECK(strcmp(fbuf, "panel\nwheel\n") == 0, "FIFO received press-only panel/wheel events when Star modes active");
    wr_file("starkey_mode", "off\n");
    wr_file("wheelkey_mode", "off\n");

    /* 5. Non-key CAN RX frame containing fake AA 83 73 03 08 01 00 inside payload passes byte-identical */
    q_reset();
    uint8_t can_pl[8] = {0x01, 0x23, 0xAA, 0x83, 0x73, 0x03, 0x08, 0x01};
    size_t n_can = mkframe(f, 0x84, 0x01, can_pl, 8);
    uint8_t star_pl[3] = {0x17, 0x01, 0x00};
    size_t n_star = mkframe(f2, 0x83, 0x70, star_pl, 3);
    q_push(f, n_can);
    q_push(f2, n_star);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_can && memcmp(buf, f, n_can) == 0, "CAN RX payload with embedded AA 83 73 passes untouched");
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_star && memcmp(buf, f2, n_star) == 0, "FrontPannel Star (0x17) passes untouched");

    /* 6. "off" / empty mode files and hudshim.off disable hooks */
    wr_file("mediakey_mode", "off\n");
    wr_file("navkey_mode", "  \n");
    wr_file("modekey_mode", "  \n");
    q_reset();
    size_t n_m12 = mkframe(f, 0x83, 0x70, m12_2b, 2);
    q_push(f, n_m12);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_m12 && memcmp(buf, f, n_m12) == 0, "mediakey_mode=off passes MEDIA (0x12) untouched");

    wr_file("mapkey_mode", "carplay_maps\n");
    wr_file("hudshim.off", "1\n");
    q_reset();
    n = mkframe(f, 0x83, 0x73, pl_08, 3);
    q_push(f, n);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n && memcmp(buf, f, n) == 0, "hudshim.off disables all RX hooks");

    /* 7. Nobody reads the FIFO (before the watcher runs, or after it died): the key stays with the car. The release
     * goes where the press went, also when the watcher comes or goes in between. */
    unlink("hudshim.off");
    wr_file("mapkey_mode", "off\n");
    wr_file("starkey_mode", "carplay\n");
    size_t n_p = mkframe(f, 0x83, 0x70, star_p, 3), n_r = mkframe(f2, 0x83, 0x70, star_r, 3);
    close(fifo_rd);
    q_reset();
    q_push(f, n_p);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_p && memcmp(buf, f, n_p) == 0, "press with no reader reaches the car");
    fifo_rd = open("hwkey.fifo", O_RDONLY | O_NONBLOCK);
    q_push(f2, n_r);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_r && memcmp(buf, f2, n_r) == 0, "its release reaches the car too, although a reader is there now");
    q_push(f, n_p);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == -1 && errno == EAGAIN, "the next press is taken");
    drain_fifo(fifo_rd, fbuf, sizeof fbuf);
    CHECK(strcmp(fbuf, "panel\n") == 0, "and handed over once");
    close(fifo_rd);
    q_push(f2, n_r);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == -1 && errno == EAGAIN, "no release without its press for the car");
    unlink("hwkey.fifo");
    q_push(f, n_p);
    r = shim_read(99, buf, sizeof buf);
    CHECK(r == (ssize_t)n_p, "no FIFO at all: the press reaches the car");
    puts("PASS");
    return 0;
}
EOF

$CC -std=gnu11 -O1 -Wall -Wextra -Wno-unused-function -o "$TMP/t" "$TMP/t.c"
(cd "$TMP" && ./t) || fail "hudshim RX key unit test failed"
echo "PASS: hudshim RX key hooks (SWRC swap, split reads, MAP/NAV/MODE intercept + FIFO, CAN safety)"
