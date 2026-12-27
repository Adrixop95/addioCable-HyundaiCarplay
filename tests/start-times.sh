#!/bin/sh
# The "Start times" section of the bug report: one line per boot, in seconds since power-on, from logs that
# are complete, cut off, empty or damaged, and with a clock that jumps. All values are made up.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"; printf '#!/bin/sh\n' > "$tmp/bin/date"; printf '#!/bin/sh\n' > "$tmp/bin/dmesg"; chmod +x "$tmp/bin/date" "$tmp/bin/dmesg"	# no date from this machine
export PATH="$tmp/bin:$PATH"
om="$tmp/om"; run="$tmp/run"; h="$om/history"
fail(){ echo "FAIL: $*"; cat "$tmp/out"; exit 1; }
new(){ rm -rf "$om" "$run"; mkdir -p "$om" "$run" "$h/prev-1/last-session" "$h/prev-2" "$h/prev-3"; }
start_times(){ COLLECT_RW_OM="$om" COLLECT_RUN_DIR="$run" sh scripts/collect_logs.sh --overview > "$tmp/out" 2>&1 || fail "exit code"; }
has(){ grep -qxF -- "$1" "$tmp/out" || fail "missing: $1"; }
boots(){ [ "$(grep -c '^boot ' "$tmp/out")" -eq "$1" ] || fail "not $1 boots"; }
boot_log(){  # HH:MM pid: the clock is set between the 1st and the 2nd line
    cat <<LOG
[00:00:06 up 6.50] ==== start at boot: early part (before AppProjection and vbtd start)  build 0123abcd ====
  own smack label: _
[$1:10 up 10.50] bootrun: waiting for vbtd and the session bus
[$1:12 up 12.04] Wi-Fi driver loaded, wlan0 present
[$1:12 up 11.98] vbtd runs the patched image from its first start
[$1:13 up 13.00] iap2bt started, pid $2
[$1:20 up 20.16] AP on air from the saved config: ctl=ok mode=AP ssid='Secret-Car' ch=149
[$1:47 up 47.00] AP on air: ctl=ok mode=AP ssid='Secret-Car' ch=149
LOG
}
bt_log(){  # pid
    cat <<LOG
[    0.000] iap2bt 0.1.0 mode=run conf=/x/iap2bt.conf pid=$1 uid=0 smack=Some("_")
[    3.700] phone Bluetooth connected (/dev_AA_BB_CC_DD_EE_FF) 3.4 s after ListenSPP - car-side ConnectSPP in 1 s unless it opens SPP first
[   16.200] ConnectSPP(00000000-DECA-FADE-DECA-DEAFDECACAFE, iAP2) on /dev_AA_BB_CC_DD_EE_FF: Ok(0)
[   19.600] tunnel: CarPlay session started - iAP2 session T1 inside it
[  398.900] ConnectSPP(00000000-DECA-FADE-DECA-DEAFDECACAFE, iAP2) on /dev_AA_BB_CC_DD_EE_FF: Ok(7)
LOG
}

# A normal boot, and an earlier one that the flight recorder saved with its shim log.
new
boot_log 18:31 4100 > "$om/iap2-bridge-boot.log"; bt_log 4100 > "$om/iap2bt.log"
printf '[   19.976] cpaac loaded into pid 4492 (/app/bin/AppProjection)\n[   32.555] session command "startSession" (via PlatformControl)\n[   35.200] picture: first video from the phone, 1.4 s after its screen stream was set up\n[   39.000] picture: first video from the phone, 0.2 s after its screen stream was set up\n[   44.100] stream: 1 packets, 960 frames out, 0 silent\n[   60.000] stream: 2000 packets, 1 frames out, 0 silent\n' > "$run/cpaac.log"
boot_log 09:05 4200 > "$h/prev-1/iap2-bridge-boot.log"; bt_log 4200 > "$h/prev-1/iap2bt.log"
cp "$h/prev-1"/*.log "$h/prev-1/last-session/"
echo '[   50.000] stream: 1 packets, 960 frames out, 0 silent' > "$h/prev-1/last-session/cpaac.log"
printf '2026-12-26 09:15:00\n600.10\n' > "$h/prev-1/last-session/saved_at.txt"
printf 'x\n[2026-12-26 18:32:00 | up 60.02s] EVENT=WATCH_START | y\n' > "$om/flight-recorder.log"
start_times; boots 2
has 'boot 2026-12-26 18:31  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth 16.7  phone dialled 29.2  session 32.6 (CarPlay)  picture 35.2  audio 44.1'
has 'boot 2026-12-26 09:05  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth 16.7  phone dialled 29.2  session 32.6 (CarPlay)  picture -  audio 50.0'
grep '^boot ' "$tmp/out" | head -n 1 | grep -q ' 18:31 ' || fail "newest boot is not first"
! grep -qE 'Secret|AA_BB|0123abcd' "$tmp/out" || fail "private data"

# Two boots in one log: iap2bt.log belongs to the one with its pid. The second has no Wi-Fi.
new
{ boot_log 08:10 4100; boot_log 12:20 5100 | grep -v -e 'AP on air' -e 'Wi-Fi driver'; } > "$om/iap2-bridge-boot.log"
bt_log 5100 > "$om/iap2bt.log"
start_times; boots 2
has 'boot 12:20  bridge 6.5  driver -  hotspot -  phone on Bluetooth 16.7  phone dialled 29.2  session 32.6 (CarPlay)  picture -  audio -'
has 'boot 08:10  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session -  picture -  audio -'

# iap2bt.log without its start: no guess, but the boot log has the milestones to 0.1 s. The first session
# ended at once and iap2bt.log of the other boot shows Android Auto.
new
{ boot_log 07:00 4100; echo '[07:00:55 up 55.00] bootrun done - iap2bt milestones so far: 0.0 start 0.3 listen_ok iAP2 3.6 phone_bt_connected 17.3 connect_after_bt 24.6 tunnel_start 31.0 tunnel_start '; } > "$om/iap2-bridge-boot.log"
echo '[ 100.000] ConnectSPP(x, iAP2) on /dev: Ok(0)' > "$om/iap2bt.log"
boot_log 06:00 4300 > "$h/prev-1/iap2-bridge-boot.log"
printf '[    0.000] iap2bt 0.1.0 mode=run conf=x pid=4300 uid=0\n[   30.000] Android Auto wireless projection active (:5288)\n' > "$h/prev-1/iap2bt.log"
boot_log 05:00 4400 > "$h/prev-2/iap2-bridge-boot.log"
{ bt_log 4400; echo '[   26.000] tunnel: CarPlay session started - iAP2 session T2 inside it'; } > "$h/prev-2/iap2bt.log"
start_times; boots 3
has 'boot 07:00  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth 16.6  phone dialled 30.3  session 37.6 (CarPlay)  picture -  audio -'
has 'boot 06:00  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session 43.0 (Android Auto)  picture -  audio -'
has 'boot 05:00  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth 16.7  phone dialled 29.2  session 32.6 (CarPlay, again at 39.0)  picture -  audio -'

# The phone comes after the car gave up dialling, and connects by itself (addioCable #34). When the car dialled,
# the channel that opens is its own.
new
boot_log 17:50 4100 > "$om/iap2-bridge-boot.log"; boot_log 16:00 4200 > "$h/prev-1/iap2-bridge-boot.log"
came='starting iAP2 session #1 (new connection on channel 11)'
printf '[    0.000] iap2bt 0.1.0 mode=run conf=x pid=4100 uid=0\n[   46.049] connect_early window (45 s) expired without active BT peer\n[   57.757] %s\n[   63.400] tunnel: CarPlay session started - iAP2 session T1 inside it\n' "$came" > "$om/iap2bt.log"
{ bt_log 4200 | sed -n 1,3p; echo "[   16.500] $came"; echo '[   19.600] tunnel: CarPlay session started - iAP2 session T1 inside it'; } > "$h/prev-1/iap2bt.log"
start_times; boots 2
has 'boot 17:50  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session 76.4 (CarPlay)  picture -  audio -  phone connected by itself 70.8'
has 'boot 16:00  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth 16.7  phone dialled 29.2  session 32.6 (CarPlay)  picture -  audio -'

# The clock jumps back an hour in the middle, and was never set in the boot before.
new
{ boot_log 18:31 4100 | sed '$d'; echo "[17:31:47 up 47.00] came up: start at boot OK (trial reset)"; } > "$om/iap2-bridge-boot.log"
bt_log 4100 > "$om/iap2bt.log"
boot_log 00:00 4200 > "$h/prev-1/iap2-bridge-boot.log"
start_times; boots 2
has 'boot 17:31  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth 16.7  phone dialled 29.2  session 32.6 (CarPlay)  picture -  audio -'
has 'boot (clock not set)  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session -  picture -  audio -'

# No logs, empty logs, and logs a power cut filled with zeros.
new; start_times; boots 0; has 'no boot log found'
: > "$om/iap2-bridge-boot.log"; : > "$om/iap2bt.log"; : > "$run/cpaac.log"; : > "$om/flight-recorder.log"
start_times; boots 0; has 'no boot log found'
dd if=/dev/zero of="$om/iap2-bridge-boot.log" bs=1024 count=64 2>/dev/null
head -c 20000 /dev/urandom > "$om/iap2bt.log"; cp "$om/iap2bt.log" "$run/cpaac.log"
boot_log 10:00 4100 > "$h/prev-1/iap2-bridge-boot.log"
start_times; has 'boot 10:00  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session -  picture -  audio -'

# The version of each boot, once the boot script logs it; anything else in that place is not shown.
new
boot_log 18:31 4100 | sed '1s/ ====$/  version v1.2.3-beta1 ====/' > "$om/iap2-bridge-boot.log"
boot_log 09:05 4200 | sed '1s/ ====$/  version $(x) ====/' > "$h/prev-1/iap2-bridge-boot.log"
start_times; boots 2
has 'boot 18:31  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session -  picture -  audio -  addioCable v1.2.3-beta1'
has 'boot 09:05  bridge 6.5  driver 12.0  hotspot 20.2  phone on Bluetooth -  phone dialled -  session -  picture -  audio -'

# INSTALL.log names the release on the stick and the one before it, also when the car is refused.
mkdir -p "$tmp/stick/scripts" "$tmp/stick/iap2" "$tmp/root/rw_data/om/iap2"; cp scripts/preflight.sh "$tmp/stick/scripts/"
echo 'ADDIO_VERSION=v1.2.4   # x' > "$tmp/stick/iap2/iap2_bridge.sh"
versions(){ ROOT_PREFIX="$tmp/root" SKIP_WIFI=1 sh "$tmp/stick/scripts/preflight.sh" > "$tmp/out" 2>&1 || true; has "addioCable: v1.2.4 on the stick, $1 installed before"; }
versions none
echo '#!/bin/sh' > "$tmp/root/rw_data/om/iap2/iap2_bridge.sh"; versions "not recorded"
echo 'ADDIO_VERSION=v1.2.3-beta1   # x' > "$tmp/root/rw_data/om/iap2/iap2_bridge.sh"; versions v1.2.3-beta1

# Guard against BusyBox 1.23.2 (glibc 2.25) `awk -v` SIGABRT crash on real Gen5W_L units.
for f in scripts/collect_logs.sh scripts/preflight.sh scripts/usb-*.sh templates/iap2_bridge.sh.in usb-control/payload.sh; do
    [ -f "$f" ] || continue
    if sed '/^[[:space:]]*#/d' "$f" | grep -Eq '(^|[[:space:];|&])awk[[:space:]]+-v([[:space:]]|$)'; then
        fail "forbidden 'awk -v' in on-car script $f (use ENVIRON[...] instead)"
    fi
done
echo "start-times: ok"
