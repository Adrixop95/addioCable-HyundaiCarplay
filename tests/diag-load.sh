#!/bin/sh
# tests/diag-load.sh - what the heavy diagnostics cost: they go off after some starts, and the collector does not convert
# the car's finished logs again and again. No line may be missing or twice. Runs the shipped functions.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/templates/iap2_bridge.sh.in}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
for f in diag_count dlt_keeper; do
	F=$f awk 'index($0, ENVIRON["F"] "(){") == 1 { on = 1 } on { print } on && /^}/ { exit }' "$SRC" > "$TMP/$f"
	[ -s "$TMP/$f" ] || fail "$f not found"
done
OM=$TMP/om; R=$TMP/run; mkdir -p "$OM/iap2" "$R" "$TMP/dlt" "$TMP/bin"
L() { echo "$*" >> "$TMP/log"; }
eval "$(grep '^DIAG_STARTS=' "$SRC")"
. "$TMP/diag_count"

# --- off by itself ---
diag_count; [ ! -e "$OM/iap2/diag" ] || fail "turned on by the count"
: > "$OM/iap2/diag"; i=0
while [ $i -lt "$DIAG_STARTS" ]; do i=$((i + 1)); diag_count; [ -f "$OM/iap2/diag" ] || fail "off at start $i"; done
diag_count; [ ! -e "$OM/iap2/diag" ] && grep -q 'OFF by itself' "$TMP/log" || fail "still on after $DIAG_STARTS starts"
: > "$OM/iap2/diag"; diag_count; [ "$(cat "$OM/iap2/diag")" = 1 ] || fail "diag-on again must count anew"
echo garbage > "$OM/iap2/diag"; diag_count; [ "$(cat "$OM/iap2/diag")" = 1 ] || fail "unreadable count"

# --- the collector: stand-ins for dlt-convert (a line per message) and for the pause (writes the next messages, then stops) ---
printf '#!/bin/sh\necho "${2##*/}" >> "%s/calls"\ncat "$2"\n' "$TMP" > "$TMP/bin/dlt-convert"; chmod +x "$TMP/bin/dlt-convert"
PATH=$TMP/bin:$PATH; export PATH
msg() { echo "$1 2026/12/30 10:00:0$1 $2 text"; }
round=0
sleep() {
	round=$((round + 1))
	case $round in
	1) msg 1 new1 >> "$TMP/dlt/b.dlt" ;;
	2) msg 2 new2 >> "$TMP/dlt/b.dlt" ;;
	3) ;;
	*) exit 0 ;;
	esac
}
ev_soc() { :; }; ap_sockets() { :; }; wav_copy() { :; }
DLTDIR=$TMP/dlt; DLTWAIT=0; DLTLIVE=$OM/live.log; CPAACLOG=$TMP/none; LOG=$TMP/log
msg 0 old0 > "$TMP/dlt/a.dlt"; msg 1 old1 >> "$TMP/dlt/a.dlt"; touch -t 202612300900 "$TMP/dlt/a.dlt"; msg 0 new0 > "$TMP/dlt/b.dlt"
. "$TMP/dlt_keeper"
( set +e; dlt_keeper )
[ "$(grep -oE '(old|new)[0-9]' "$DLTLIVE" | tr '\n' ' ')" = "old0 old1 new0 new1 new2 " ] || fail "lines: $(cat "$DLTLIVE")"
[ "$(grep -c '^a.dlt' "$TMP/calls")" = 1 ] || fail "a finished log was converted $(grep -c '^a.dlt' "$TMP/calls") times"
[ "$(grep -c '^b.dlt' "$TMP/calls")" = 3 ] || fail "the running log: $(grep -c '^b.dlt' "$TMP/calls") times"
echo "diag-load: ok"
