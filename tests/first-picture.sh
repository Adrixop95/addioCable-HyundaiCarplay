#!/bin/sh
# tests/first-picture.sh - the shim logs when the first video of the main screen arrives and how much came
# after it, from the kernel's byte count, without reading the stream.
# Runs the shipped code of vendor/cpaac.c over a real local TCP connection.
# Usage: tests/first-picture.sh [cpaac.c]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/vendor/cpaac.c}
CC=${CC:-cc}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; cat "$TMP/out" 2>/dev/null || true; exit 1; }

awk '/^\/\* ---- the first picture ----/ { on = 1 } /^\/\* dataPort of the main screen stream/ { exit } on { print }' "$SRC" > "$TMP/pic.inc"
grep -q 'pic_watch' "$TMP/pic.inc" || fail "could not take the code out of $SRC"

cat > "$TMP/pic.c" <<'EOF2'
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <dirent.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>
static int old_kernel;
#ifndef __linux__	/* no Linux tcp_info here: nobody reads the socket, so what waits in it is what arrived */
#undef TCP_INFO
#define TCP_INFO 11
#define PIC_FD_DIR "/dev/fd"
#endif
static int my_getsockopt(int fd, int lvl, int opt, void *v, socklen_t *n)
{
#ifdef __linux__
	int rc = getsockopt(fd, lvl, opt, v, n);
#else
	int waiting = 0, rc = ioctl(fd, FIONREAD, &waiting);
	uint64_t b = (uint64_t)waiting;
	(void)lvl, (void)opt;
	memcpy((char *)v + 128, &b, 8);
#endif
	if (old_kernel) *n = 104;
	return rc;
}
#define getsockopt my_getsockopt
#define PIC_WAIT_MS 1500.0
static double mono_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
static void L(const char *f, ...) { va_list a; va_start(a, f); vprintf(f, a); va_end(a); putchar('\n'); fflush(stdout); }
#include "pic.inc"

static int lfd, port, phone, car;
static void stream(int family)
{
	struct sockaddr_in6 a6 = {.sin6_family = AF_INET6, .sin6_addr = IN6ADDR_LOOPBACK_INIT};
	struct sockaddr_in a4 = {.sin_family = AF_INET};
	a4.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	struct sockaddr *a = family == AF_INET6 ? (void *)&a6 : (void *)&a4;
	socklen_t n = family == AF_INET6 ? sizeof a6 : sizeof a4;
	lfd = socket(family, SOCK_STREAM, 0);
	if (bind(lfd, a, n) || listen(lfd, 1) || getsockname(lfd, a, &n)) exit(2);
	port = ntohs(family == AF_INET6 ? a6.sin6_port : a4.sin_port);
	pic_watch(port);
	usleep(300000);
	phone = socket(family, SOCK_STREAM, 0);
	if (connect(phone, a, n)) exit(2);
	car = accept(lfd, NULL, NULL);
}
static void send_kb(int kb) { static char b[1024]; while (kb--) if (write(phone, b, sizeof b) != sizeof b) exit(2); }
int main(void)
{
	pic_watch(0);			/* a reply without a main screen */
	puts("-- video"); fflush(stdout);
	stream(AF_INET6);
	usleep(500000);
	send_kb(20);
	usleep(1500000);
	send_kb(30);
	usleep(2000000);
	close(car);			/* the session ends */
	usleep(400000);
	puts("-- ipv4"); fflush(stdout);
	stream(AF_INET);
	send_kb(1);
	usleep(400000);
	puts("-- silent"); fflush(stdout);
	stream(AF_INET6);
	usleep(1900000);
	puts("-- old"); fflush(stdout);
	old_kernel = 1;
	stream(AF_INET6);
	usleep(400000);
	return 0;
}
EOF2
"$CC" -std=gnu11 -Wall -Werror -I "$TMP" -o "$TMP/pic" "$TMP/pic.c" -lpthread 2>"$TMP/out" || fail "compile"
"$TMP/pic" > "$TMP/out" || fail "exit code"
part() { awk -v a="-- $1" '$0 == a { on = 1; next } /^-- / { on = 0 } on' "$TMP/out"; }
part video | grep -qE '^picture: first video from the phone, (0\.[89]|1\.[0-9]) s after its screen stream was set up$' || fail "first video"
part video | grep -qx 'picture: video received: 20 kB in 1 s, 50 kB in 3 s' || fail "amount"
[ "$(part video | wc -l)" -eq 2 ] || fail "extra lines"
part ipv4 | grep -q '^picture: first video from the phone' || fail "IPv4"
part silent | grep -qx 'picture: no video from the phone in 2 s' || fail "no video"
[ "$(part old | grep -c '^picture: this kernel does not count')" -eq 1 ] || fail "old kernel"
echo "first-picture: ok"
