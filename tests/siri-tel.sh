#!/bin/sh
# tests/siri-tel.sh - Regression tests for:
#   1. Opt-in EV6 Meridian Siri Telephony audio routing workaround (ioniqApp#215):
#      - C ABI test for qt5_am_try_remap_siri_source() + telephony-call collision guard
#      - USB control markers siri-tel-on / siri-tel-off & boot sync (default OFF)
#      - Exported symbols + zero-fstat check on built libcpaac.so when present
#   2. Fail-closed post-uninstall verification (#248)
#   3. Combined-stamp deduplication order before USB_EXPORT_LOCK (ioniqApp#201)
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# ---- 1. Boot sync & marker wiring (default OFF) ----
grep -q 'cpaac\.siri_tel' "$ROOT/templates/iap2_bridge.sh.in" || fail "missing cpaac.siri_tel boot sync in templates/iap2_bridge.sh.in"
grep -q 'siri-tel-on' "$ROOT/usb-control/payload.sh" || fail "missing siri-tel-on in usb-control/payload.sh"
grep -q 'siri-tel-off' "$ROOT/usb-control/payload.sh" || fail "missing siri-tel-off in usb-control/payload.sh"

# Test live siri-tel-on / siri-tel-off marker execution on isolated dirs
USB1="$TMP/usb1"; OM1="$TMP/om1"; RUN1="$TMP/run1"
mkdir -p "$USB1" "$OM1" "$RUN1"
: > "$USB1/siri-tel-on"
ADDIOCABLE_SIRI_OM_DIR="$OM1" ADDIOCABLE_SIRI_RUN_DIR="$RUN1" \
	/bin/sh "$ROOT/usb-control/payload.sh" "$USB1" >/dev/null 2>&1 || fail "siri-tel-on exited non-zero"
[ -f "$OM1/siri_tel" ] || fail "siri-tel-on did not create persistent siri_tel"
[ -f "$RUN1/cpaac.siri_tel" ] || fail "siri-tel-on did not create live cpaac.siri_tel"
[ ! -f "$USB1/siri-tel-on" ] || fail "siri-tel-on marker was not consumed"

: > "$USB1/siri-tel-off"
ADDIOCABLE_SIRI_OM_DIR="$OM1" ADDIOCABLE_SIRI_RUN_DIR="$RUN1" \
	/bin/sh "$ROOT/usb-control/payload.sh" "$USB1" >/dev/null 2>&1 || fail "siri-tel-off exited non-zero"
[ ! -f "$OM1/siri_tel" ] || fail "siri-tel-off left persistent siri_tel"
[ ! -f "$RUN1/cpaac.siri_tel" ] || fail "siri-tel-off left live cpaac.siri_tel"
[ ! -f "$USB1/siri-tel-off" ] || fail "siri-tel-off marker was not consumed"

# ---- 2. C ABI unit test for qt5_am_try_remap_siri_source() + real telephony guard ----
CC_BIN=""
if [ -n "${CC:-}" ] && command -v "$CC" >/dev/null 2>&1; then
	CC_BIN=$CC
elif command -v cc >/dev/null 2>&1; then
	CC_BIN=cc
elif command -v clang >/dev/null 2>&1; then
	CC_BIN=clang
fi

if [ -n "$CC_BIN" ]; then
	awk '
		/QDBusMessagePrivate:/ { start_next = 1; next }
		start_next && /^typedef struct \{/ { on = 1; start_next = 0 }
		on { print }
		on && /^static int qt5_dbus_parse_navi_route_guide/ { exit }
	' "$ROOT/vendor/cpaac.c" | sed '$d' > "$TMP/qt5_base.inc"

	awk '
		/^static int qt5_am_try_remap_siri_source\(/ { on = 1 }
		on { print }
		on && /^\}$/ { exit }
	' "$ROOT/vendor/cpaac.c" > "$TMP/qt5_am.inc"

	cat > "$TMP/test_siri_tel.c" <<'EOF'
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "qt5_base.inc"
#include "qt5_am.inc"

typedef struct {
	Qt5ArrayData hdr;
	uint16_t chars[128];
} FakeQStr;

static const Qt5ArrayData *mk_qstr(FakeQStr *dst, const char *ascii)
{
	size_t n = strlen(ascii);
	dst->hdr.ref = -1;
	dst->hdr.size = (int32_t)n;
	dst->hdr.alloc_flags = 0;
	dst->hdr._pad = 0;
	dst->hdr.offset = (ptrdiff_t)offsetof(FakeQStr, chars);
	for (size_t i = 0; i <= n; i++) dst->chars[i] = (uint16_t)(unsigned char)ascii[i];
	return &dst->hdr;
}

typedef struct {
	unsigned char d[0xc0];
} FakeDBusIfacePriv;

typedef struct {
	void *vptr;
	FakeDBusIfacePriv *d_ptr;
} FakeDBusIface;

static uint16_t g_seen_src = 0;
static void fake_async_call(void *iface, const void *method, const void *args, int siri_tel_on, int tel_active)
{
	Qt5Variant *v0 = NULL;
	uint16_t sink = 0;
	int is_manual = 0;
	const Qt5ListData *list = *(const Qt5ListData *const *)args;
	Qt5Variant *arg0 = (Qt5Variant *)list->array[list->begin];
	if (siri_tel_on && qt5_am_try_remap_siri_source(iface, method, args, &v0, &sink, &is_manual)) {
		if (!tel_active) {
			v0->u.us = 0x0132U;
			g_seen_src = arg0->u.us;
			v0->u.us = 0x0134U;
			return;
		}
	}
	g_seen_src = arg0->u.us;
}

int main(void)
{
	FakeQStr qs_path, qs_iface, qs_other_path, qs_other_iface, qs_connect, qs_manual, qs_disc;
	const Qt5ArrayData *p_am = mk_qstr(&qs_path, "/org/genivi/audiomanager/commandinterface");
	const Qt5ArrayData *i_am = mk_qstr(&qs_iface, "org.genivi.audiomanager.commandinterface");
	const Qt5ArrayData *p_ot = mk_qstr(&qs_other_path, "/org/example/other");
	const Qt5ArrayData *i_ot = mk_qstr(&qs_other_iface, "org.example.other");
	const Qt5ArrayData *m_con = mk_qstr(&qs_connect, "Connect");
	const Qt5ArrayData *m_man = mk_qstr(&qs_manual, "ManualConnect");
	const Qt5ArrayData *m_dis = mk_qstr(&qs_disc, "Disconnect");

	FakeDBusIfacePriv priv;
	memset(&priv, 0, sizeof priv);
	*(const void **)(priv.d + 0x88) = p_am;
	*(const void **)(priv.d + 0x90) = i_am;
	priv.d[0xbc] = 1;
	FakeDBusIface iface = {NULL, &priv};

	Qt5Variant v0 = {{0}, 0x24U, 0};
	Qt5Variant v1 = {{0}, 0x24U, 0};
	v0.u.us = 0x0134U;
	v1.u.us = 1U;
	struct {
		int32_t ref, alloc, begin, end;
		void *array[3];
	} list_data = {1, 3, 0, 2, {&v0, &v1, NULL}};
	const void *list_ptr = &list_data;

	/* 1. Default OFF: 0x0134 stays 0x0134 */
	fake_async_call(&iface, &m_con, &list_ptr, 0, 0);
	assert(g_seen_src == 0x0134U);
	assert(v0.u.us == 0x0134U);

	/* 2. Opt-in ON, no active call: Connect remaps 0x0134 -> 0x0132 and restores 0x0134 */
	fake_async_call(&iface, &m_con, &list_ptr, 1, 0);
	assert(g_seen_src == 0x0132U);
	assert(v0.u.us == 0x0134U);

	/* 3. ManualConnect remaps 0x0134 -> 0x0132 and restores 0x0134 */
	fake_async_call(&iface, &m_man, &list_ptr, 1, 0);
	assert(g_seen_src == 0x0132U);
	assert(v0.u.us == 0x0134U);

	/* 4. Active real telephony call: guard preserves 0x0134 */
	fake_async_call(&iface, &m_con, &list_ptr, 1, 1);
	assert(g_seen_src == 0x0134U);
	assert(v0.u.us == 0x0134U);

	/* 5. Real telephony 0x0132 untouched */
	v0.u.us = 0x0132U;
	fake_async_call(&iface, &m_con, &list_ptr, 1, 0);
	assert(g_seen_src == 0x0132U);

	/* 6. Disconnect(mainConnectionID) untouched */
	v0.u.us = 0x0134U;
	list_data.end = 1;
	fake_async_call(&iface, &m_dis, &list_ptr, 1, 0);
	assert(g_seen_src == 0x0134U);

	/* 7. Unrelated D-Bus interface untouched */
	list_data.end = 2;
	*(const void **)(priv.d + 0x88) = p_ot;
	*(const void **)(priv.d + 0x90) = i_ot;
	fake_async_call(&iface, &m_con, &list_ptr, 1, 0);
	assert(g_seen_src == 0x0134U);

	return 0;
}
EOF
	"$CC_BIN" -Wall -Wextra -Werror -I"$TMP" "$TMP/test_siri_tel.c" -o "$TMP/test_siri_tel" || fail "failed to compile siri-tel C harness"
	"$TMP/test_siri_tel" || fail "siri-tel C harness assertions failed"
fi

# ---- 3. Built libcpaac.so ELF symbol + zero-fstat check (when built) ----
SHIM="$ROOT/build/iap2-bridge/out/cpaac-sock/libcpaac.so"
if [ -f "$SHIM" ]; then
	NM_BIN=""
	for cand in llvm-nm /opt/homebrew/opt/llvm/bin/llvm-nm nm; do
		if command -v "$cand" >/dev/null 2>&1; then NM_BIN=$cand; break; fi
	done
	if [ -n "$NM_BIN" ]; then
		"$NM_BIN" -D --defined-only "$SHIM" | grep -q ' _AudioStreamSetProperty$' || fail "libcpaac.so missing _AudioStreamSetProperty"
		"$NM_BIN" -D --defined-only "$SHIM" | grep -q ' AudioStreamStop$' || fail "libcpaac.so missing AudioStreamStop"
		"$NM_BIN" -D --defined-only "$SHIM" | grep -q ' _ZN22QDBusAbstractInterface25asyncCallWithArgumentListERK7QStringRK5QListI8QVariantE$' \
			|| fail "libcpaac.so missing QDBusAbstractInterface::asyncCallWithArgumentList hook"
		if "$NM_BIN" -D -u "$SHIM" | grep -Eq ' fstat(@|$)'; then
			fail "libcpaac.so has forbidden glibc 2.25 direct fstat undefined symbol"
		fi
	fi
fi

# ---- 4. Fail-closed post-uninstall verification (#248) ----
USB_U_OK="$TMP/usb_u_ok"; SYS_OK="$TMP/sys_ok"; OM_OK="$TMP/om_ok"
mkdir -p "$USB_U_OK" "$SYS_OK/multi-user.target.wants" "$OM_OK/iap2"
: > "$SYS_OK/om-iap2-boot.service"
: > "$SYS_OK/multi-user.target.wants/om-iap2-boot.service"
: > "$SYS_OK/om-hudshim-early.service"
: > "$SYS_OK/multi-user.target.wants/om-hudshim-early.service"
: > "$OM_OK/iap2/iap2_bridge.sh"
: > "$USB_U_OK/uninstall-carplay"
ADDIOCABLE_UNINSTALL_SYS_DIR="$SYS_OK" ADDIOCABLE_UNINSTALL_OM_DIR="$OM_OK" \
	/bin/sh "$ROOT/usb-control/payload.sh" "$USB_U_OK" >/dev/null 2>&1 || fail "clean uninstall should exit 0"
[ -f "$USB_U_OK/UNINSTALLED.txt" ] || fail "clean uninstall did not write UNINSTALLED.txt"
[ ! -e "$USB_U_OK/UNINSTALL-FAILED.txt" ] || fail "clean uninstall wrote UNINSTALL-FAILED.txt"
[ ! -e "$OM_OK/iap2" ] || fail "clean uninstall left om/iap2"

# Simulated read-only failure: chmod 555 on sys dir prevents deleting unit file -> must fail closed!
USB_U_BAD="$TMP/usb_u_bad"; SYS_BAD="$TMP/sys_bad"; OM_BAD="$TMP/om_bad"
mkdir -p "$USB_U_BAD" "$SYS_BAD/multi-user.target.wants" "$OM_BAD/iap2"
: > "$SYS_BAD/om-iap2-boot.service"
: > "$USB_U_BAD/uninstall-carplay"
chmod 555 "$SYS_BAD"
if ADDIOCABLE_UNINSTALL_SYS_DIR="$SYS_BAD" ADDIOCABLE_UNINSTALL_OM_DIR="$OM_BAD" \
	/bin/sh "$ROOT/usb-control/payload.sh" "$USB_U_BAD" >/dev/null 2>&1; then
	chmod 755 "$SYS_BAD"
	fail "uninstall succeeded despite surviving autostart unit file"
fi
chmod 755 "$SYS_BAD"
[ -f "$USB_U_BAD/UNINSTALL-FAILED.txt" ] || fail "failed uninstall did not write UNINSTALL-FAILED.txt"
[ ! -e "$USB_U_BAD/UNINSTALLED.txt" ] || fail "failed uninstall must NOT write UNINSTALLED.txt"
[ -f "$USB_U_BAD/uninstall-carplay" ] || fail "failed uninstall must keep uninstall marker for retry"

# ---- 5. Combined-stamp checked BEFORE creating USB_EXPORT_LOCK (ioniqApp#201) ----
USB_C="$TMP/usb_c"; LOCK_C="$TMP/export.lock"; STAMP_C="$TMP/combined.ts"
mkdir -p "$USB_C"
: > "$USB_C/collect"
date +%s > "$STAMP_C"
USB_EXPORT_LOCK="$LOCK_C" IONIQAPP_COMBINED_STAMP="$STAMP_C" \
	/bin/sh "$ROOT/usb-control/payload.sh" "$USB_C" >/dev/null 2>&1 || fail "deduped collect exited non-zero"
[ ! -e "$LOCK_C" ] || fail "deduped collect must not create USB_EXPORT_LOCK"
grep -q 'skipped duplicate addioCable collect_logs.sh' "$USB_C/CONTROL.log" || fail "missing dedup log entry"

echo "siri-tel + uninstall-verify + combined-stamp: ok"
