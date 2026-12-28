#!/bin/sh
# tests/ap-restore.sh - IONIQ Tools could not join a home network and asks for the hotspot back: iap2bt, which it has
# stopped (and whose pid file it removed), must run again too, once. Runs the shipped code from the template.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/templates/iap2_bridge.sh.in}
TMP=$(mktemp -d)
trap 'kill "${live:-}" 2>/dev/null || true; rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
for f in bootrun_running start_iap2bt iap2bt_back usb_radio_changed ap_keeper; do
	awk -v n="$f" 'index($0, n "(){") == 1 { on = 1 } on { print } on && /^}/ { exit }' "$SRC"
done > "$TMP/fns.sh"
awk '/^ap-restore\)/ { on = 1; next } on && /^  exit 0/ { exit } on { print }' "$SRC" > "$TMP/restore.sh"
[ -s "$TMP/restore.sh" ] || fail "no ap-restore in $SRC"

R=$TMP/run; B=$TMP/b; CONF=$TMP/conf; BLOG=$TMP/blog; APLOG=$TMP/log; LOG=$APLOG; USB_WIFI=$TMP/none; AP_COUNTRY=DK
mkdir -p "$R" "$B"
printf '#!/bin/sh\necho x >> "%s"\n' "$TMP/started" > "$B/iap2bt"; chmod +x "$B/iap2bt"
for f in cap_log ultra_repair_hint sta_pids evict_oem_wifi load_wifi ap_finish ap_up ensure_ll6 start_vs dhcp_up; do eval "$f() { :; }"; done
L() { echo "$*" >> "$TMP/log"; }
ap_brief() { echo up; }; ap_on_air() { return 0; }; ap_up_saved() { return 0; }; dhcp_listening() { return 0; }
proj_streaming() { return 1; }
hudshim_up() { rm -f "$R/hudshim.off"; }
setsid() { "$@"; }
. "$TMP/fns.sh"
sleep 300 2>/dev/null & live=$!

restore() { # restore <number of starts> <what>: ap-restore, then one round of the keeper
	rm -f "$TMP/started"; : > "$TMP/started"; : > "$R/hudshim.off"
	(	set +e		# like the script itself
		. "$TMP/restore.sh"
		wait
		n=0; sleep() { n=$((n + 1)); [ "$n" -le 1 ] || { wait; exit 0; }; }
		ap_keeper )
	[ "$(grep -c x "$TMP/started" || true)" = "$1" ] || fail "$2: $(grep -c x "$TMP/started" || true) starts of iap2bt, not $1"
}

echo ssid=x > "$CONF"
rm -f "$R/pid"; echo $live > "$R/dhcpd.pid"
# iap2bt of the test ends at once: what is checked here is ap-restore, so the keeper sees a process that lives
start_iap2bt_real=$(awk '/^start_iap2bt\(\)/ { on = 1 } on { print } on && /^}/ { exit }' "$TMP/fns.sh")
eval "$start_iap2bt_real
start_real() $(printf '%s\n' "$start_iap2bt_real" | sed '1s/^start_iap2bt()//')
start_iap2bt() { start_real; echo $live > \"\$R/pid\"; }"
restore 1 "iap2bt was stopped"
[ ! -e "$R/hudshim.off" ] || fail "the cluster filter stays off"
echo $live > "$R/pid"; restore 0 "iap2bt still runs"
rm -f "$R/pid"; echo $live > "$R/bootrun.pid"; restore 0 "bootrun starts it"
[ -e "$R/hudshim.off" ] || fail "bootrun decides about the cluster filter itself"
rm -f "$R/bootrun.pid" "$R/pid" "$CONF"; restore 0 "no configuration yet"
echo "ap-restore.sh: OK"
