#!/bin/sh
# tests/boot-wifi.sh - the Wi-Fi part of the start at boot: the driver loads while bootrun waits for
# Bluetooth, the AP is noticed quickly, and the firewall ends with the same rules as before.
# Runs the shipped code from the template.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/templates/iap2_bridge.sh.in}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
grab() { awk -v n="$1" 'index($0, n "(){") == 1 { on = 1 } on { print } on && /}$/ && (/^}/ || /^[a-z_]+\(\)\{.*}$/) { exit }' "$SRC"; }
for f in wait_ap ap_fw_up; do grab "$f"; done > "$TMP/fns.sh"
awk '/^bootrun\)/{b=1} b&&/^  _wifi_bg=""/{on=1} on{print} on&&/^  fi/{exit}' "$SRC" > "$TMP/early.sh"
awk '/^bootrun\)/{b=1} b&&/_wifi_bg" \] \|\| wait/{on=1} on{print} on&&/^  fi/{exit}' "$SRC" > "$TMP/late.sh"
sed "s|/sys/class/net/wlan0|$TMP/wlan0|g" "$TMP/early.sh" > "$TMP/e.sh"; sed "s|/sys/class/net/wlan0|$TMP/wlan0|g" "$TMP/late.sh" > "$TMP/l.sh"
grep -q load_wifi "$TMP/e.sh" && grep -q load_wifi "$TMP/l.sh" || fail "driver steps not found in bootrun"
# --- 0. a log line: clock, uptime at boot only, the text as it is; one process (date), and it eats no input ---
grab L > "$TMP/logline.sh"; . "$TMP/logline.sh"
LOG=$TMP/lines; UPTIME_FILE=$TMP/uptime; echo "6.57 9.10" > "$UPTIME_FILE"
date() { echo "$1" >> "$TMP/dates"; echo 10:00:06; }; sync() { echo x >> "$TMP/syncs"; }; cut() { fail "a process for the uptime"; }
UP=1; printf 'a\nb\n' | while read -r x; do L "ssid='My  Car' $x"; done
UP=""; L done
[ "$(cat "$LOG")" = "[10:00:06 up 6.57] ssid='My  Car' a
[10:00:06 up 6.57] ssid='My  Car' b
[10:00:06] done" ] || fail "log lines: $(cat "$LOG")"
[ "$(grep -c . "$TMP/dates")" = 3 ] && [ "$(grep -c . "$TMP/syncs")" = 1 ] || fail "processes per log line"
UP=1; UPTIME_FILE=$TMP/none; L x; [ "$(tail -n 1 "$LOG")" = "[10:00:06 up ] x" ] || fail "no uptime file"
unset -f date sync cut
L() { :; }
OM=$TMP/om; USB_WIFI=$TMP/usb-wifi; LOG=$TMP/log; mkdir -p "$OM/iap2"; : > "$LOG"
. "$TMP/fns.sh"

# --- 1. the driver: once, in the background; again if that failed; never with a USB adapter ---
oem_wifi_stop() { echo stop >> "$TMP/calls"; }
evict_oem_wifi() { echo evict >> "$TMP/calls"; }
load_wifi() { sleep 1; echo load >> "$TMP/calls"; [ -f "$TMP/bad" ] && rm -f "$TMP/bad" || : > "$TMP/wlan0"; }
AP_COUNTRY=DE
run() { rm -f "$TMP/wlan0"; : > "$TMP/calls"; . "$TMP/e.sh"; echo waited >> "$TMP/calls"; . "$TMP/l.sh"; tr '\n' ' ' < "$TMP/calls"; }
case "$(run)" in "stop waited load evict "|"waited stop load evict ") ;; *) fail "early load: $(cat "$TMP/calls")" ;; esac
: > "$TMP/bad"
case "$(run)" in *"load evict load ") ;; *) fail "failed early load is not repeated: $(cat "$TMP/calls")" ;; esac
mkdir "$USB_WIFI"; [ "$(run)" = "waited evict load " ] || fail "early load with the USB package installed"; rmdir "$USB_WIFI"

# --- 2. wait_ap: quick to notice, same time limit, and an end when wpa_supplicant is gone ---
ap_pids() { echo 1; }
ap_on_air() { n=$((n + 1)); [ "$n" -ge "$need" ]; }
sleep() { echo "$1" >> "$TMP/slept"; }
n=0; need=3; : > "$TMP/slept"; wait_ap 15 || fail "wait_ap missed the AP"
[ "$(tr '\n' ' ' < "$TMP/slept")" = "0.25 0.25 " ] || fail "wait_ap waited $(cat "$TMP/slept")"
n=0; need=999; : > "$TMP/slept"; if wait_ap 15; then fail "wait_ap without an AP"; fi
[ "$(grep -c . "$TMP/slept")" = 60 ] || fail "wait_ap limit is not 15 s"
sleep() { case "$1" in *.*) return 1 ;; esac; echo "$1" >> "$TMP/slept"; }   # no fractions in this sleep
n=0; : > "$TMP/slept"; if wait_ap 15; then fail "wait_ap without an AP"; fi
[ "$(grep -c . "$TMP/slept")" = 15 ] || fail "wait_ap limit without fractional sleep"
sleep() { echo "$1" >> "$TMP/slept"; }
ap_pids() { :; }
n=0; : > "$TMP/slept"; if wait_ap 15; then fail "wait_ap without wpa_supplicant"; fi
[ "$(grep -c . "$TMP/slept")" = 12 ] || fail "wait_ap waits for a program that is gone: $(grep -c . "$TMP/slept")"
ap_pids() { [ "$n" -lt 9 ] || [ "$n" -gt 14 ] && echo 1; :; }    # restarted meanwhile
n=0; need=30; : > "$TMP/slept"; wait_ap 15 || fail "wait_ap gave up during a restart"
unset -f sleep ap_pids

# --- 3. firewall: same rules on a first and a repeated run, stale SSH rule removed ---
fw() {   # a small iptables: one rule per line, newest first (no `t`: ap_fw_up uses it)
	_ft=$TMP/$1; shift; touch "$_ft"; echo x >> "$TMP/fwcalls"
	op=$1; shift; shift
	case "$op" in
		-S) [ ! -f "$TMP/no_S" ] || return 2; sed 's/^/-A INPUT /' "$_ft" ;;
		-C) grep -qxF -- "$*" "$_ft" ;;
		-I) shift; { echo "$*"; cat "$_ft"; } > "$_ft.n"; mv "$_ft.n" "$_ft" ;;
		-D) k=$(grep -nxF -- "$*" "$_ft" | head -1 | cut -d: -f1); [ -n "$k" ] || return 1; sed "${k}d" "$_ft" > "$_ft.n"; mv "$_ft.n" "$_ft" ;;
	esac
}
iptables() { fw v4 "$@"; }
ip6tables() { fw v6 "$@"; }
AP_FW_DROP_PORTS="22 23 8787 8788 7099"
echo "-p tcp --dport 80 -j ACCEPT" > "$TMP/v4"
: > "$TMP/fwcalls"; ap_fw_up; first=$(grep -c . "$TMP/fwcalls")
for v in v4 v6; do
	[ "$(grep -c DROP "$TMP/$v")" = 6 ] || fail "$v: $(cat "$TMP/$v")"
	[ "$(grep -n 'wlan0 -j ACCEPT' "$TMP/$v" | cut -d: -f1)" = 7 ] || fail "$v: a management port is not blocked before ACCEPT"
done
cp "$TMP/v4" "$TMP/v4.first"
ap_fw_up; cmp -s "$TMP/v4" "$TMP/v4.first" || fail "a second run changed the rules"
: > "$OM/iap2/allow_ap_ssh"; ap_fw_up
if grep -q 2222 "$TMP/v4" "$TMP/v6"; then fail "old SSH rule kept"; fi
rm -f "$OM/iap2/allow_ap_ssh"; : > "$TMP/no_S"; ap_fw_up; cmp -s "$TMP/v4" "$TMP/v4.first" || fail "without -S"
# --- 4. the early part: vbtd is patched beside the shim and the screens, and all is done before bootrun starts ---
awk '/^boot\)/{b=1} b&&/^  \{ patch_vbtd/{on=1} on&&/setsid/{exit} on{print}' "$SRC" > "$TMP/part.sh"
grep -q '^  bt_ui_bind$' "$TMP/part.sh" || fail "vbtd and the screens not found in the early part"
patch_vbtd() { i=0; while [ ! -e "$TMP/screens" ] && [ $i -lt 5 ]; do sleep 1; i=$((i + 1)); done; [ ! -e "$TMP/screens" ] || echo together >> "$TMP/calls"; sleep 1; echo vbtd >> "$TMP/calls"; return "$rc"; }
audio_off_reason() { :; }; sha() { echo "$CPAAC_SHA"; }; CPAAC_SHA=x; [ -n "$CPAAC_SHA" ]
audio_bind() { echo shim >> "$TMP/calls"; }
popup_bind() { echo popup >> "$TMP/calls"; }
bt_ui_bind() { echo bt >> "$TMP/calls"; : > "$TMP/screens"; }
L() { echo "$*" >> "$TMP/calls"; }
for rc in 0 1; do
	rm -f "$TMP/screens"; : > "$TMP/calls"
	. "$TMP/part.sh"; echo end >> "$TMP/calls"
	want="shim popup bt together vbtd "; [ $rc = 0 ] || want="${want}vbtd patch step failed - bootrun tries again "
	[ "$(tr '\n' ' ' < "$TMP/calls")" = "${want}end " ] || fail "early part (vbtd $rc): $(cat "$TMP/calls")"
done
echo "boot-wifi: ok ($first firewall calls at boot)"
