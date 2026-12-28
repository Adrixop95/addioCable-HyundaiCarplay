#!/bin/sh
# tests/cp-overlap.sh - shipped code of vendor/cpaac.c: the end of an old session leaves the streams of the new one alone;
# an ALSA error does not get into the smoothed delay; the mode for the next start does not touch the audio of this session.
# Usage: tests/cp-overlap.sh [cpaac.c]
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/vendor/cpaac.c}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
part() { awk -v a="$1" -v b="$2" 'index($0, a) == 1 && !/\);$/ { on = 1 } on && b != "" && index($0, b) == 1 { exit } on { print } on && b == "" && /}$/ && !/^\t/ { exit }' "$SRC"; }
{ part 'static int is_aa_only_mode' ''; part 'static int disabled' ''; part 'static int audio_disabled' ''; } > "$TMP/mode.inc"
{ part 'enum { DS_IAP' 'struct ds '; part 'static volatile unsigned g_ds_gen' 'static unsigned long g_ds_in'; part 'static struct vs_tx' 'static int g_vs_up'
  part 'static unsigned g_vs_session' ''; part 'static int ds_shutdown_session' ''; } > "$TMP/ds.inc"
{ part '#define MAX_DLY_SLOTS' 'static int pcm_rate_scale_for'; part 'EXPORT int snd_pcm_delay' ''; part 'EXPORT long snd_pcm_delay' ''; } > "$TMP/delay.inc"
grep -q '^static int ds_shutdown_session' "$TMP/ds.inc" && grep -q 'snd_pcm_delay(void' "$TMP/delay.inc" && grep -q 'int disabled' "$TMP/mode.inc" || { echo "FAIL: could not take the code out of $SRC"; exit 1; }
grep -q 'audio_disabled' "$TMP/mode.inc" || echo '#define audio_disabled disabled' >> "$TMP/mode.inc"
echo 'int snd_pcm_delay(void *p, long *d) { extern int alsa_rc; extern long alsa_delay; if (alsa_rc == 0) *d = alsa_delay; return alsa_rc; }' > "$TMP/alsa.c"
cat > "$TMP/t.c" <<'E3'
#define _GNU_SOURCE
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#define EXPORT
#define DELAY_DEFAULT_MS 500
#define IAP_STREAM_UUID ""
#define VS_UUID_NORMAL ""
#define VS_UUID_HIGH ""
#define UISYNC_UUID ""
#define OFF_FLAG "off"
#define MODE_FILE "mode"
static int active = 1;
static int cpaac_carplay_session_active(void) { return active; }
#include "mode.inc"
#include "ds.inc"
static double now = 1000;
static double mono_ms(void) { return now; }
static void hot_cfg_get(int *off, int *a, int *b, long *c, long *d, long *ema) { *off = 0; *ema = 500; }
static int pcm_rate_scale_for(void *p, unsigned *a, unsigned *b) { return 0; }
extern int snd_pcm_delay(void *, long *);
int alsa_rc; long alsa_delay = 1440;
static void *next(const char *n) { return (void *)snd_pcm_delay; }
#define snd_pcm_delay hook
#include "delay.inc"
static int bad;
#define CHECK(c, m) do { int ok_ = !!(c); printf("%s: %s\n", ok_ ? "ok" : "FAIL", m); bad |= !ok_; } while (0)
static int open_(int fd) { char c; return recv(fd, &c, 1, MSG_DONTWAIT | MSG_PEEK) != 0; }
static void put(const char *s) { FILE *f = fopen("mode", "w"); fputs(s, f); fclose(f); }
int main(void) {
	int A, B, s[2], t[2]; unsigned tag;
	socketpair(AF_UNIX, SOCK_STREAM, 0, s);
	g_ds_owner[DS_UISYNC] = &A; g_ds_owner[DS_IAP] = g_ds_owner[DS_VS0] = g_ds_owner[DS_VS1] = &B; g_ds_cfd = s[0]; tag = g_vs_session;
	ds_shutdown_session(&A);
	CHECK(open_(s[1]) && g_ds_cfd == s[0], "the old session ends: the iAP stream of the new one stays");
	CHECK(g_vs_session == tag && g_ds_owner[DS_VS0] == &B && !g_ds_owner[DS_UISYNC], "and so does its vehicle state");
	ds_shutdown_session(&A);
	CHECK(g_vs_session == tag, "a second end changes nothing");
	g_ds_owner[DS_UISYNC] = &B;
	ds_shutdown_session(&B);
	CHECK(!open_(s[1]) && g_ds_cfd < 0 && g_vs_session == tag + 1, "its own end closes both");
	socketpair(AF_UNIX, SOCK_STREAM, 0, t); g_ds_owner[DS_IAP] = &A; g_ds_cfd = t[0];
	ds_shutdown_session(NULL);
	CHECK(!open_(t[1]) && g_vs_session == tag + 2, "all sessions");

	long d = 0; void *pcm = &A;
	for (int i = 0; i < 200; i++) now += 10, hook(pcm, &d);
	CHECK(d == 1440, "steady delay");
	alsa_rc = -32; d = 0x7f1234567890; now += 10;
	CHECK((int)hook(pcm, &d) == -32 && d == 0x7f1234567890, "an ALSA error passes through");
	alsa_rc = 0; now += 10; hook(pcm, &d);
	CHECK(d == 1440, "and the next delay is right");

	put("both\n"); CHECK(!audio_disabled(), "mode both");
	put("aa\n"); CHECK(!audio_disabled() && disabled(), "mode aa during a CarPlay session: its audio goes on");
	active = 0; CHECK(audio_disabled(), "mode aa without one");
	active = 1; close(open("off", O_CREAT | O_WRONLY, 0600)); CHECK(audio_disabled(), "cpaac.off always counts");
	return bad;
}
E3
${CC:-cc} -std=gnu11 -w -I"$TMP" -o "$TMP/t" "$TMP/t.c" "$TMP/alsa.c" -lpthread -lm
cd "$TMP" && ./t > out || { cat out; echo "cp-overlap: FAILED"; exit 1; }
echo "cp-overlap: ok"
