#!/bin/sh
# tests/screen-wanted.sh - when ApplicationManager waits for CarPlay and AppProjection never asks the phone for
# the screen, the shim asks: once per request, 3 times at most, and not when something else is wanted, the stock
# app has asked itself, the camera has the screen or the session is wired.
# Runs the shipped code of vendor/cpaac.c on log lines from a car (CN7, 260820).
# Usage: tests/screen-wanted.sh [cpaac.c]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/vendor/cpaac.c}
CC=${CC:-cc}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }

{
	awk '/^#define NOREQUI_TAKE_FLAG/ { on = 1 } /^EXPORT int32_t _Z30/ { exit } on { print }' "$SRC"
	awk '/^\/\* ---- the screen that nobody asked the phone for ----/ { on = 1 } /^\/\* ---- end of the screen that nobody/ { exit } on { print }' "$SRC"
} > "$TMP/code.inc"
for w in 'poll_screen_wanted(' 'cpaac_reset_screen_take_state(' 'CpFrameworkModeChanges'; do
	grep -qF "$w" "$TMP/code.inc" || fail "could not take $w out of $SRC"
done

cat > "$TMP/t.c" <<'E2'
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#define CPAAC_RUNDIR "."
#define APPMGR_LOG "am.log"
static double clk = 1e6;
static double mono_ms(void) { return clk; }
static char last[400];
static int logs;
static void L(const char *f, ...) { va_list a; va_start(a, f); vsnprintf(last, sizeof last, f, a); va_end(a); logs++; puts(last); }
static pthread_mutex_t g_sess_mu = PTHREAD_MUTEX_INITIALIZER;
static void *g_cp_priv, *g_session;
static int wireless = 1, off;
static int disabled(void) { return off; }
static int session_is_wireless(void *s) { (void)s; return wireless; }
static int cms, uis, untake, audio, gets_screen;
static unsigned char priv[0x300];
#define CUR (*(int32_t *)(priv + 0x1f0))
#define BORROW (*(int32_t *)(priv + 0x1e8))
static int32_t fake_cm(void *p, void *m) { (void)p; cms++; untake = *(int32_t *)m; audio = *(int32_t *)((char *)m + 0x30); return 0; }
static int32_t fake_ui(void *p, const char *u) { (void)p; uis += u && !*u; if (gets_screen) CUR = 1; return 0; }
static void *next(const char *n) { return strstr(n, "ChangeModes") ? (void *)fake_cm : strstr(n, "RequestUI") ? (void *)fake_ui : NULL; }
#include "code.inc"

#define CHECK(c, m) do { if (!(c)) { printf("FAIL: %s (asked %d/%d)\n", m, cms, uis); exit(1); } } while (0)
#define ROLL "LWP[4388]: XXXXXXXXX ResponseHandler::rollbackTransition [1][11][110] XXXXXXXXXXXX | (2026-12-27)19:18:27.994 \n"
#define SHOW(app, id) "LWP[4388]: requestShow AppId[" app "][" id "] reason[316] display[1] AvMode[76] Command[0] Temoral[0] UsingReturn[1] | (2026-12-27)19:18:18.062 \n"
#define CP SHOW("APP_CARPLAY", "110")
static void add(const char *s) { FILE *f = fopen("am.log", "a"); fputs(s, f); fclose(f); }
static void run(int s) { while (s--) { clk += 1000; poll_screen_wanted(); } }
static void fresh(void) { run(12); cms = uis = 0; CUR = 2; BORROW = 0; g_session = &wireless; wireless = 1; clk += 60000; cpaac_reset_screen_take_state(); }

int main(void)
{
	memcpy(priv + 0x240, &(void *){&wireless}, sizeof(void *));
	CUR = 2, g_session = &wireless, g_cp_priv = priv;

	run(3);
	CHECK(logs == 1 && strstr(last, "cannot open"), "no log yet: one line, not one per second");

	add(CP);
	run(5);
	CHECK(cms == 0, "a request from before the start was used");

	/* the car: a request, nothing asked, rollback and a new request every 10 s */
	gets_screen = 1;
	add(CP);
	run(1);
	CHECK(cms == 0, "asked at once, without giving the stock app its time");
	run(2);
	CHECK(cms == 1 && uis == 1 && untake == 2 && audio == 0, "the phone was not asked for the screen");
	CHECK(CUR == 1, "screen");
	run(3);
	CHECK(cms == 1, "asked again for the same request");

	/* a phone that does not take the screen: 3 times, then left alone (#74) */
	gets_screen = 0;
	fresh();
	for (int i = 0; i < 8; i++) { add(ROLL CP); run(10); }
	CHECK(cms == 3 && uis == 3, "the limit of 3");
	CUR = 1; run(1); CUR = 2;
	add(CP); run(4);
	CHECK(cms == 4, "the limit does not end when the phone had the screen");

	fresh(); add(CP); run(1); add(SHOW("APP_HOME", "11")); run(4);
	CHECK(cms == 0, "the driver went Home");
	fresh(); add(CP); run(1); add(ROLL); run(4);
	CHECK(cms == 0, "rolled back and not wanted again");
	fresh(); add(SHOW("APP_CAMERA", "12")); run(4);
	CHECK(cms == 0, "camera");
	fresh(); BORROW = 1; add(CP); run(4);
	CHECK(cms == 0, "the camera has borrowed the screen");
	fresh(); wireless = 0; add(CP); run(4);
	CHECK(cms == 0, "wired session");
	fresh(); g_session = NULL; add(CP); run(3); CHECK(cms == 0, "no session");
	g_session = &wireless; run(1);
	CHECK(cms == 1, "the session came a moment later");
	fresh(); add(CP); g_last_untake_or_requi_ms = clk + 400; run(4);
	CHECK(cms == 0, "the stock app has asked itself (a tap on the tile)");
	fresh(); off = 1; add(CP); run(4); off = 0;
	CHECK(cms == 0, "shim switched off");

	/* a line written in two parts, and a log that starts again */
	fresh(); add("LWP[4388]: requestShow AppId[APP_CARPLAY][11"); run(3);
	CHECK(cms == 0, "half a line");
	add("0] reason[316] display[1] AvMode[76]\n"); run(3);
	CHECK(cms == 1, "the second half");
	fresh(); fclose(fopen("am.log", "w")); run(1); add(CP); run(3);
	CHECK(cms == 1, "new log file");
	puts("PASS");
	return 0;
}
E2
$CC -std=gnu11 -O1 -Wall -Wextra -Wno-unused-function -o "$TMP/t" "$TMP/t.c" -lpthread
(cd "$TMP" && ./t) > "$TMP/out" || { cat "$TMP/out"; exit 1; }
grep -q '^PASS' "$TMP/out" || fail "test did not finish"
echo "PASS: the phone is asked for the screen when the car waits for CarPlay and nobody has asked"
