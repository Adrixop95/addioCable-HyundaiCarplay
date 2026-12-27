#!/bin/sh
# tests/flight-watch.sh - runs the shipped flight_watch.sh loop on a made-up unit for 63 s of its time:
# the telemetry row, a restarted AppProjection, a kernel alert, the radio reading after a drop - and how
# many programs it starts, because it runs all through every drive on two slow cores.
# Usage: tests/flight-watch.sh [flight_watch.sh]
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/scripts/flight_watch.sh}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
U=$TMP/u; P=$U/proc
mkdir -p "$U/bin" "$P/net" "$P/300/fd" "$P/302" "$U/sys/module/bcmdhd" "$U/sys/class/net/wlan0" "$U/run/iap2bt" \
	"$U/rw_data/om/iap2" "$U/log_data/backtrace" "$U/tmp" "$U/sbin"
echo "500.00 100.00" > "$P/uptime"; echo "1.50 1.00 1.00 2/300 999" > "$P/loadavg"; : > "$P/mounts"
printf 'cpu  1000 0 500 8000 500 0 0 0 0 0\ncpu0 1 0\ncpu1 1 0\nprocesses 1000\n' > "$P/stat"
printf 'MemTotal: 4000000 kB\nMemFree: 1000000 kB\nMemAvailable: 2600000 kB\nCached: 5 kB\n' > "$P/meminfo"
printf 'Inter-|\n face |\n wlan0: 1 2 3 7 0 0 0 0 9 10 11 8 0 0 0 0\n' > "$P/net/dev"
printf '  sl\n 1: a\n 2: b\n' > "$P/net/udp"; printf '  sl\n 1: a\n' > "$P/net/udp6"
conn() { printf '  sl  local rem st\n   0: 0000:1B58 0A00:C350 %s\n   1: 0100007F:1B58 0100007F:C351 01\n' "$1" > "$P/net/tcp"; }
conn 01
proc() { mkdir -p "$P/$1"; echo "$2" > "$P/$1/comm"; printf 'Name: x\nVmRSS:\t  %s kB\n' "$3" > "$P/$1/status"; echo "$1 ($2) S 1 1 1 0 -1 0 9 0 0 0 5 5 0 0 20 0 5 0 7 1000 10" > "$P/$1/stat"; }
proc 300 AppProjection 124000; proc $$ iap2bt 2700; proc 302 vbtd 900
: > "$P/300/fd/0"; : > "$P/300/fd/1"
echo $$ > "$U/run/iap2bt/pid"  # has to be alive: the loop asks with kill -0
echo up > "$U/sys/class/net/wlan0/operstate"
printf '1.0 tunnel_carplay start_sent\n2.0 receiver ok\n' > "$U/run/iap2bt/state"
echo '[    2.000] playout (102, 10.0 s): 0 below zero, glitches +0 (4 session), 0 jumps' > "$U/run/iap2bt/cpaac.log"
echo '[  1.0] 7 nav write(s) left out of 9' > "$U/run/iap2bt/hud-shim.log"
: > "$U/rw_data/om/iap2/diag"
echo 'kernel: boot' > "$U/dmesg"
# programs: every one counted; the unit's own ones are stand-ins
for c in awk grep sed tail head cat cut tr wc ls date mkdir mv cp basename chmod; do
	real=$(command -v "$c"); printf '#!/bin/sh\necho %s >> "%s/calls"\nexec %s "$@"\n' "$c" "$TMP" "$real" > "$U/bin/$c"
done
stub() { printf '#!/bin/sh\necho %s >> "%s/calls"\n%s\n' "$1" "$TMP" "$2" > "$U/bin/$1"; }
stub dmesg "/bin/cat '$U/dmesg'"
stub pidof "case \$1 in AppProjection) /bin/cat '$TMP/ap' ;; vbtd) echo 302 ;; esac; true"
stub wpa_cli "printf 'wpa_state=COMPLETED\nfreq=5745\n'"
stub ip "echo ' scope link'"; stub iw ""; stub chsmack ""; stub free ""; stub sync ""
echo 300 > "$TMP/ap"
cat > "$U/sbin/wl" <<EOS
#!/bin/sh
echo "\$*" >> "$TMP/wl.calls"
case "\$3" in
	assoclist) echo "assoclist 02:00:00:00:00:0A" ;;
	rssi) echo "-71" ;;
	sta_info) printf 'STA 02:00:00:00:00:0A:\n\t idle 1 seconds\n\t tx failures: 12\n\t rate of last tx pkt: 6000 kbps\n' ;;
esac
EOS
# the loop's clock: each sleep is one round, and things happen between them
cat > "$U/bin/sleep" <<EOS
#!/bin/sh
n=\$((\$(/bin/cat "$TMP/n" 2>/dev/null || echo 0) + 1)); echo \$n > "$TMP/n"
[ -f "$TMP/events" ] && . "$TMP/events"
[ \$n -le 21 ] || kill "\$PPID"
exit 0
EOS
chmod +x "$U"/bin/* "$U/sbin/wl"
sed -e "s|/proc/|$P/|g; s|^PROC=.*|PROC=$P|; s|/sys/|$U/sys/|g; s|/rw_data|$U/rw_data|g; s|/run/|$U/run/|g; s|/var$U/run|$U/var/run|g" \
	-e "s|/tmp/flight_watch|$U/tmp/fw|g; s|/log_data|$U/log_data|g; s|/usr/sbin/wl|$U/sbin/wl|g; s|^PATH=.*|PATH=\"$U/bin:$PATH\"|" "$SRC" > "$TMP/fw.sh"
go() { rm -rf "$TMP/n" "$TMP/calls" "$TMP/wl.calls" "$U/tmp/fw" "$U/rw_data/om/flight-recorder.log"; sh "$TMP/fw.sh" > "$TMP/out" 2>&1 || true; }
T=$U/tmp/fw/telemetry.tsv; F=$U/rw_data/om/flight-recorder.log

# --- 1. a quiet minute while CarPlay runs ---
go
[ "$(wc -l < "$T")" -eq 8 ] || fail "$(wc -l < "$T") lines of telemetry, want a header and 7 rows: $(cat "$TMP/out")"
[ "$(awk -F'\t' '{ print NF }' "$T" | sort -u)" = 28 ] || fail "columns: $(tail -1 "$T")"
row=$(tail -1 "$T" | cut -f2- | tr '\t' ' ')
want="500.00 1.50 - - 2600000 300 124000 2 $$ 2700 0 0 5745 - - - - - - 7 8 1 3 4 0 7 2.0_receiver_ok"
[ "$row" = "$want" ] || { echo "got:  $row"; fail "want: $want"; }
[ "$(grep -c EVENT= "$F")" -eq 1 ] || fail "events in a quiet minute: $(grep EVENT= "$F")"
[ ! -s "$TMP/wl.calls" ] || fail "the radio was asked while all was well: $(cat "$TMP/wl.calls")"
calls=$(awk '/sleep/ { n++ } END { print NR }' "$TMP/calls")
[ "${COUNT_ONLY:-0}" = 0 ] || { echo "$calls programs started: $(sort "$TMP/calls" | uniq -c | sort -nr | awk '{ printf "%s %s, ", $2, $1 }')"; exit 0; }
[ "$calls" -lt 330 ] || fail "$calls programs started in 63 s: $(sort "$TMP/calls" | uniq -c | sort -nr | head -8 | tr '\n' ' ')"

# --- 2. AppProjection restarts, then a kernel alert, then the connection closes ---
cat > "$TMP/events" <<EOS
case \$n in
	4) mv "$P/300" "$P/gone"; mkdir "$P/310"; echo AppProjection > "$P/310/comm"; echo 310 > "$TMP/ap" ;;
	7) echo '[ 9.0] event WLC_E_DEAUTH(5)' >> "$U/dmesg" ;;
	12) printf '  sl  local rem st\n' > "$P/net/tcp" ;;
esac
EOS
go
grep -q 'EVENT=APP_PROJECTION_RESTART | AppProjection PID changed 300 -> 310' "$F" || fail "restart not seen: $(grep EVENT= "$F")"
grep -q 'EVENT=KERNEL_ALERT | \[ 9.0\] event WLC_E_DEAUTH' "$F" || fail "kernel alert not seen: $(grep EVENT= "$F")"
grep -q 'EVENT=AIRPLAY_TCP_CLOSED .*radio: phone at -71 dBm; .*tx failures: 12' "$F" || fail "no radio reading at the drop: $(grep EVENT= "$F")"
! grep 'radio:' "$F" | grep -qi '02:00:00:00:00:0A' || fail "the phone's address is in the reading"
[ "$(cut -f15 "$T" | grep -c '^-71$')" -eq 1 ] || fail "signal column: $(cut -f15 "$T" | tr '\n' ' ')"

# --- 3. without diagnostics the radio is never asked ---
mv "$P/gone" "$P/300"; echo 300 > "$TMP/ap"; conn 01; rm -f "$U/rw_data/om/iap2/diag"
go
grep -q AIRPLAY_TCP_CLOSED "$F" || fail "no event with diagnostics off"
! grep -qE 'assoclist|rssi|sta_info' "$TMP/wl.calls" 2>/dev/null || fail "phone's signal asked for with diagnostics off"
echo "flight-watch: ok ($calls programs in 63 s)"
