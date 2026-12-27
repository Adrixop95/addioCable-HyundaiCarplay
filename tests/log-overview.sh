#!/bin/sh
# The "Problems found" and "Drives" sections of the bug report, from made-up logs of good and bad drives.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
printf '#!/bin/sh\n' > "$tmp/bin/date"
printf '#!/bin/sh\ncat "%s/dmesg.txt" 2>/dev/null\n' "$tmp" > "$tmp/bin/dmesg"
chmod +x "$tmp/bin/date" "$tmp/bin/dmesg"
export PATH="$tmp/bin:$PATH" LC_ALL=C
om="$tmp/om"; run="$tmp/run"; fw="$tmp/fw"; h="$om/history"
fail(){ echo "FAIL: $*"; cat "$tmp/out"; exit 1; }
new(){ rm -rf "$om" "$run" "$fw" "$tmp/ld" "$tmp/dmesg.txt"; mkdir -p "$om" "$run" "$fw" "$h/prev-1/last-session" "$h/prev-2/last-session"; }
overview(){ COLLECT_LOG_DATA="$tmp/ld" COLLECT_RW_OM="$om" COLLECT_RUN_DIR="$run" COLLECT_FLIGHT_DIR="$fw" sh scripts/collect_logs.sh --overview > "$tmp/out" 2>&1 || fail "exit code"; }
has(){ grep -qxF -- "$1" "$tmp/out" || fail "missing: $1"; }
problems(){ [ "$(grep -c '^- [^=]' "$tmp/out")" -eq "$1" ] || fail "not $1 problems"; }
boot_log(){  # HH:MM pid
    cat <<LOG
[$1:06 up 6.00] ==== start at boot: early part (before AppProjection and vbtd start)  build 0123abcd ====
[$1:10 up 10.00] iap2bt started, pid $2
[$1:20 up 20.00] AP on air from the saved config: ctl=ok mode=AP ssid='Secret-Car' ch=149
LOG
}
bt_log(){  # pid, then: time text, ...
    echo "[    0.000] iap2bt 0.1.0 mode=run conf=/x/iap2bt.conf pid=$1 uid=0"; shift
    echo '[    5.000] phone Bluetooth connected (/dev_AA_BB_CC_DD_EE_FF) 3.4 s after ListenSPP'
    while [ $# -gt 0 ]; do printf '[%9.3f] %s\n' "$1" "$2"; shift 2; done
}
ON='tunnel: CarPlay session started - iAP2 session T1 inside it'; OFF='tunnel: CarPlay session ended - closing iAP2 session T1'

# A good drive of 2 hours. "problems 0" also proves that the note about gaps is not counted.
new
boot_log 10:00 41 > "$om/iap2-bridge-boot.log"
bt_log 41 20 "$ON" 1200 'tunnel iAP2 <- 0x5001 (15 bytes)' 7220 "$OFF" 7225 'ConnectSPP(x, iAP2) on /dev: Ok(7)' > "$om/iap2bt.log"
printf '[  100.000] stream: 1 packets, 960 frames out, 0 silent\n[ 2000.000] AudioConverterDispose: 640 packets, 614400 frames out, 3 silent, 0 decode misses\n[ 2001.000] AudioConverterDispose: microphone, 9 Opus packets (7 silent), avg 1 bytes\n' > "$run/cpaac.log"
printf '[up 151] 96 s: CPU 95%% of 2 cores busy, percent of one core: iap2bt 62 AppNavi 16\n[up 236] 85 s: CPU 92%% of 2 cores busy, percent of one core: iap2bt 69 AppNavi 13\nx\n' > "$fw/cpu-top.log"
overview; problems 0; has none
has 'drive 10:00  CarPlay for 120 min, no interruption  audio: 1 streams, 0 bad packets  CPU up to 95% busy, iap2bt up to 69% of a core  logs reach 121 min'

# The cluster filter: only when it is installed and wanted, with the reason from its own log.
mkdir -p "$om/iap2"; echo x > "$om/iap2/libhudshim.so"; overview; problems 0
: > "$om/iap2/autostart"
filter(){ overview; problems 1; has "- 10:00  the cluster filter is not active ($1): the compass of the built-in navigation can blink over the turn arrows"; }
filter 'it was never started'
echo '[10:00:05 up 5.08] hudshim early: shim bound over /usr/lib/libdlt.so.2.17.0 before micommanager starts (waiter pid 3013)' > "$om/iap2-hudshim.log"
filter 'micommanager did not take it'
echo '[10:00:06 up 6.55] hudshim early: ON - micommanager_userspace pid 3041 mapped the shim (bind removed)' >> "$om/iap2-hudshim.log"
overview; problems 0
echo '[10:00:05 up 5.08] hudshim early: the last 2 boots with the filter did not fully come up - left stock' > "$om/iap2-hudshim.log"
filter 'the last boots with it did not fully come up'
echo '[10:00:05 up 5.08] hudshim early: unsupported libdlt sha (0123abcd) - left stock' > "$om/iap2-hudshim.log"
filter 'the libdlt of this firmware is not known'
: > "$om/iap2/nohudshim"; overview; problems 0

# Interrupted, a session that ended at once, bad audio. The flight recorder's copies count only once.
new
boot_log 11:00 42 > "$h/prev-1/iap2-bridge-boot.log"
bt_log 42 20 "$ON" 20.5 "$OFF" 30 "$ON" 1330 "$OFF" 1395 "$ON" 1995 "$OFF" > "$h/prev-1/iap2bt.log"
cp "$h/prev-1/"*.log "$h/prev-1/last-session/"
echo '[ 1500.000] AudioConverterDispose: 640 packets, 614400 frames out, 0 silent, 4 decode misses' > "$h/prev-1/last-session/cpaac.log"
cp "$h/prev-1/last-session/"* "$h/prev-2/last-session/"
overview; problems 3
has '- 11:00  a CarPlay session ended after 0.5 s (at 30.5 s)'
has '- 11:00  CarPlay was gone for 65.0 s (from 1340 s)'
has '- 11:00  4 audio packets could not be decoded'
has 'drive 11:00  CarPlay for 32 min, interrupted 1x for 65.0 s in all  audio: 1 streams, 4 bad packets  logs reach 33 min'

# The sound runs dry again and again, without the flight recorder (addioCable #34). A break can have two lines,
# a late read of the car is no missing packet, and two breaks are not worth a line.
new
boot_log 11:30 47 > "$om/iap2-bridge-boot.log"; bt_log 47 20 "$ON" 420 "$OFF" > "$om/iap2bt.log"
glitch(){ printf '[%9.3f] audio glitch: count %s, margin %s ms, newest packet %s ms ago, read gap 19.6 ms (prev 0.4), 0 jumps and longest decode 0.4 ms in this window\n' "$@" >> "$run/cpaac.log"; }
glitch 100 '0 -> 1' 300 40; glitch 151.4 '1 -> 2' -10 1070; glitch 153.3 '2 -> 3' 764 290; glitch 225.6 '3 -> 4' -4 700
overview; problems 0
glitch 300.9 '4 -> 5' -8 690; glitch 303.5 '5 -> 6' -2 700; glitch 372.7 '6 -> 7' -1 710
overview; problems 1
has '- 11:30  the sound stopped for a moment 4 times (first at 151 s, about every 74 s): no audio packets from the phone for up to 1.1 s, so it was the phone or the radio link'
glitch 390 '7 -> 8' -20 4200; overview; problems 2
has '- 11:30  no audio packets from the phone for 4.2 s (at 390 s)'
glitch 400 '8 -> 9' -5 900; overview
has '- 11:30  the sound stopped for a moment 5 times (first at 151 s): no audio packets from the phone for up to 1.1 s, so it was the phone or the radio link'

# No hotspot; a hotspot at the second try; a phone that is there without a session; the bridge kept off.
new
boot_log 12:00 43 | sed '$d' > "$om/iap2-bridge-boot.log"
printf "[12:00:50 up 50.60] the saved AP config did not come up: ctl=NONE\n[12:01:36 up 96.70] 5 GHz AP on 5745 MHz (owner) did not come up: ctl=NONE\n[12:02:42 up 161.80] AP FAILED to come up: ctl=NONE - the phone cannot join Wi-Fi\n" >> "$om/iap2-bridge-boot.log"
bt_log 43 300 'x' > "$om/iap2bt.log"
boot_log 11:00 44 | sed '$d' > "$h/prev-1/iap2-bridge-boot.log"
printf "[11:00:50 up 50.60] the saved AP config did not come up: ctl=NONE\n[11:01:10 up 70.00] AP on air on 5 GHz: ctl=ok\n" >> "$h/prev-1/iap2-bridge-boot.log"
bt_log 44 90 'Android Auto wireless projection active (:5288)' 690 'x' > "$h/prev-1/iap2bt.log"
boot_log 10:00 45 > "$h/prev-2/iap2-bridge-boot.log"; bt_log 45 95 'x' > "$h/prev-2/iap2bt.log"
mkdir -p "$h/prev-3"; echo '[09:00:06 up 6.00] the last 2 boots did not come up (all cut short) - starting stock this time. Start in the Owner menu' > "$h/prev-3/iap2-bridge-boot.log"
overview; problems 4
has '- 12:00  the hotspot never came up: 3 tries failed, the first at 50.6 s'
has '- 11:00  the hotspot came up only at 70.0 s, after 1 failed try'
has '- 10:00  the phone was on Bluetooth, but no CarPlay or Android Auto session started in 90.0 s'
has '- 09:00  addioCable stayed off, because the boots before did not come up'
has 'drive 12:00  no session  logs reach 5 min'
has 'drive 11:00  Android Auto for 10 min, no interruption, still on at the end of the log  logs reach 12 min'

# Android Auto only with an iPhone; a start that stalled; CarPlay Ultra not offered, late, and refused.
new
boot_log 12:00 43 > "$om/iap2-bridge-boot.log"
echo '[12:00:21 up 21.00] wireless mode: aa (/run/iap2bt/mode)' >> "$om/iap2-bridge-boot.log"
bt_log 43 95 'x' > "$om/iap2bt.log"
boot_log 11:00 44 > "$h/prev-1/iap2-bridge-boot.log"
bt_log 44 53.3 'iAP2 session #1 stalled (45.0 s, start_sent=false) without Wi-Fi tunnel - closing to allow retry' 60 'x' > "$h/prev-1/iap2bt.log"
boot_log 10:00 45 > "$h/prev-2/iap2-bridge-boot.log"
bt_log 45 13 "$ON" 109 "$OFF" > "$h/prev-2/iap2bt.log"
cp "$h/prev-2/"*.log "$h/prev-2/last-session/"
printf '%s\n' '[   20.000] ultra: phone SETUP did not offer uiSync (existing Classic pairing) - using Classic vehicleStateProtocol' \
    '[   23.000] session command "startSession" (via PlatformControl)' \
    '[  118.400] uiSync: SETUP offered but CarPlay Ultra is off - left to the SDK' > "$h/prev-2/last-session/cpaac.log"
overview; problems 5
has '- 12:00  the phone was on Bluetooth, but no CarPlay or Android Auto session started in 90.0 s: the wireless mode was Android Auto only, an iPhone gets no CarPlay in it'
has '- 11:00  the start of CarPlay stalled at 63 s: the phone never asked to start CarPlay'
has '- 10:00  CarPlay Ultra was chosen, but the iPhone did not offer it: on the iPhone use Forget This Car, then pair again with mobile data on'
has '- 10:00  the iPhone asked for the CarPlay Ultra stream only 95 s after the session started'
has '- 10:00  the CarPlay Ultra stream was refused at 118 s, because Ultra was off by then: the phone may end the session'
# A quick start of Ultra is no problem.
new
boot_log 10:00 45 > "$om/iap2-bridge-boot.log"; bt_log 45 13 "$ON" 109 "$OFF" > "$om/iap2bt.log"
printf '%s\n' '[   23.000] enabledFeatures: [iAPChannel, altScreen, uiSync] added to the session SETUP reply' \
    '[   24.000] uiSync: SETUP answered - listening on port 1 (seed 2)' > "$run/cpaac.log"
overview; problems 0

# Crashes: in both the kernel log and the flight recorder, but listed once; nothing else of the line is shown.
new
boot_log 13:00 46 > "$om/iap2-bridge-boot.log"
SEG='[ 7606.805426] mediamanager[4048]: segfault at 0 ip 00007feb3da511c7 error 4 in libsecret.so'
printf '%s\n[ 7700.000000] Out of memory: Kill process 77 (Secret) score 9\n[ 7800.000000] Secret $(x)[1]: segfault at 0\n' "$SEG" > "$tmp/dmesg.txt"
printf '[2026-12-26 15:07:08 | up 7616.48s] EVENT=KERNEL_ALERT | %s\n' "$SEG" > "$om/flight-recorder.log"
overview; problems 2
has '- 2026-12-26 15:07  mediamanager crashed (7607 s after power-on), a stock program for USB music, not part of CarPlay'
grep -q '^- .*  a program was killed, the unit was out of memory (7700 s after power-on)$' "$tmp/out" || fail "out of memory"
! grep -qiE 'secret|AA_BB|0123abcd|7feb' "$tmp/out" || fail "private data"

# A car that needs a USB Wi-Fi adapter: none there, one that does not start, one that is lost while driving.
new
mkdir -p "$om/iap2/usb-wifi/etc"; echo '2357:0138 88x2bu rtl88x2bu' > "$om/iap2/usb-wifi/etc/usb-wifi"
echo '[00:00:15 up 25s] waiting for one supported adapter (sees: none) at 0s' > "$om/iap2-usb-watch.log"
overview; problems 1; has '- (clock not set)  no supported USB Wi-Fi adapter was found, wireless needs one in this car'
echo '[14:00:25 up 25s] waiting for one supported adapter (sees: none) at 0s' > "$om/iap2-usb-watch.log"
echo '[14:01:25 up 85s] no adapter: told the driver on the screen (once per install)' >> "$om/iap2-usb-watch.log"
echo '[14:01:30 up 90s] stopped watching at 90s - stock services unchanged' >> "$om/iap2-usb-watch.log"
overview; problems 1; has '- 14:00  no supported USB Wi-Fi adapter was found, wireless needs one in this car'
echo '[14:01:25 up 85s] supported adapter present at 60s - starting' >> "$om/iap2-usb-watch.log"
overview; problems 0
boot_log 14:00 47 > "$om/iap2-bridge-boot.log"
echo '[14:00:30 up 30.00] USB Wi-Fi: the adapter is connected but did not start - unplug it' >> "$om/iap2-bridge-boot.log"
cat > "$tmp/dmesg.txt" <<'LOG'
[    3.100000] usb 1-1.1: New USB device found, idVendor=0781, idProduct=5581
[    3.200000] usb 1-1.2: New USB device found, idVendor=2357, idProduct=0138
[  500.000000] usb 1-1.1: USB disconnect, device number 3
LOG
overview; problems 1; has '- 14:00  the USB Wi-Fi adapter is connected, but did not start'
echo '[  812.400000] usb 1-1.2: USB disconnect, device number 4' >> "$tmp/dmesg.txt"
overview; problems 2; has '- 14:00  the USB Wi-Fi adapter was disconnected 812 s after power-on'

# Gaps in the audio. The phone leaving is none, and neither is a short one.
glitch(){  # date and time, uptime, age of the newest packet in ms, CPU
    printf '[%s | up %s.50s] NOTE=GLITCH_LINES | load 1 1 1\n' "$1" "$2"
    printf '  [%5s.000] audio glitch: count 1 -> 2, margin -9 ms, newest packet %s ms ago, read gap 10.0 ms (prev 10.0), 0 jumps\n' "$2" "$3"
    printf '  [up %s] 60 s: CPU %s%% of 2 cores busy, percent of one core: iap2bt 9\n' "$2" "$4"
}
new
{ glitch '2026-12-26 09:10:00' 600 4000 90; glitch '2026-12-26 09:10:01' 601 5000 90; glitch '2026-12-26 09:12:00' 720 400 20
  glitch '2026-12-26 10:05:00' 300 3500 12; glitch '2026-12-26 10:06:40' 400 6200 18
  glitch '2026-12-26 11:05:00' 200 8000 18
  echo '[2026-12-26 11:05:09 | up 209.00s] EVENT=KERNEL_ALERT | [  205.000000] CFG80211-ERROR) wl_notify_connect_status_ap : event WLC_E_DEAUTH(5) status 0 reason 4'
  glitch '2026-12-26 12:03:00' 100 3300 40; glitch '2026-12-26 12:08:00' 400 9000 40
  echo '[2026-12-26 12:08:20 | up 420.00s] EVENT=WIFI_STA_DISASSOC | Wi-Fi disassociated'
} > "$om/flight-recorder.log"
overview; problems 3
has '- 2026-12-26 12:03  no audio packets from the phone for 3.3 s (at 100 s), CPU 40% busy'
has '- 2026-12-26 10:06  no audio packets from the phone for 6.2 s (at 400 s), the longest of 2 such gaps, CPU 18% busy: it was the phone or the radio link, not a busy unit'
has '- 2026-12-26 09:10  no audio packets from the phone for 5.0 s (at 601 s), CPU 90% busy'

# Apps that ApplicationManager saw ending: only those of the listed boots, on the same day.
new
boot_log 10:00 46 > "$om/iap2-bridge-boot.log"; bt_log 46 20 "$ON" 1200 "$OFF" > "$om/iap2bt.log"
printf '[2026-12-26 10:01:00 | up 60.00s] EVENT=WATCH_START | y\n' > "$om/flight-recorder.log"
mkdir -p "$tmp/ld/backtrace"
app_end(){ echo "APPM_LWP[3901]: XXXXXXXXXX Registration::deregistration() a_nSigNum[$1] a_strName[$2] XXXXXXXXXX | time ($3)$4.005 "; }
{
  app_end 15 AppProjection 2026-12-26 10:00:30; app_end 15 AppProjection 2026-12-26 10:00:40; app_end 15 AppProjection 2026-12-26 10:00:51
  app_end 11 AppHomeScreen 2026-12-26 10:10:00
  app_end 15 AppNavi 2026-12-25 10:00:40; app_end 15 AppNavi 2026-12-26 09:59:00; app_end 15 AppNavi 2026-12-26 20:00:00; echo 'a_nSigNum[15] a_strName['
} > "$tmp/ld/backtrace/AppManager_deregister.txt"
overview; problems 2
has '- 2026-12-26 10:00  AppProjection was stopped by the system 3 times, first 30 s after power-on, as it does with an app that takes over 10 s to start: CarPlay and Android Auto end with it'
has '- 2026-12-26 10:00  AppHomeScreen crashed (signal 11) 600 s after power-on'

# The car wanted CarPlay in front, but got no picture: lines from a car, and other rollbacks and days.
new
boot_log 10:00 46 > "$om/iap2-bridge-boot.log"; bt_log 46 20 "$ON" 1200 "$OFF" > "$om/iap2bt.log"
printf '[2026-12-26 10:01:00 | up 60.00s] EVENT=WATCH_START | y\n' > "$om/flight-recorder.log"
mkdir -p "$tmp/ld/backtrace"
back(){ echo "LWP[4388]: XXXXXXXXX ResponseHandler::rollbackTransition [1][11][$1] XXXXXXXXXXXX | ($2)$3.994 "; }
{
  back 110 2026-12-25 10:01:00; back 110 2026-12-26 10:01:00; back 110 2026-12-26 10:01:10; back 110 2026-12-26 10:06:00
  back 17 2026-12-26 10:07:00; echo 'rollbackTransition [1][11][110] XX'
} > "$tmp/ld/backtrace/AppManager_info.txt"
overview; problems 1
has '- 2026-12-26 10:00  the car could not show CarPlay / Android Auto 3 times, at 60 s to 360 s after power-on: no picture came within 10 s, and the screen went back'

# The same with everything around it, in order: requests of the car, taps, and what the shim did and saw.
show(){ echo "LWP[4388]: requestShow AppId[$1][$2] reason[$3] display[1] AvMode[76] Command[0] Temoral[0] | (2026-12-26)$4.062 "; }
mkdir -p "$tmp/iq/logs"
{
  show APP_HOME 11 12 10:00:50; show APP_CARPLAY 110 316 10:01:00; back 110 2026-12-26 10:01:10; show APP_CARPLAY 110 316 10:01:10
  back 110 2026-12-26 10:01:20; show APP_CARPLAY 110 316 10:01:20; back 110 2026-12-26 10:01:30; show APP_CARPLAY 110 41 10:02:00
  echo 'requestShow AppId[APP_X][1] reason[1] display[2] | (2026-12-26)10:02:01.000'; echo 'requestShow AppId['
} > "$tmp/ld/backtrace/AppManager_info.txt"
{ echo '(2026-12-26)10:01:15 tap 9'; echo '(2026-12-26)10:01:16 tap 9; x'; } > "$tmp/iq/logs/carplay-taps.log"
cat > "$run/cpaac.log" <<'LOG'
[  120.010] screen: the car asks the phone for its picture (the screen is with the car)
[  124.200] screen watch: the car has waited 4.0 s for CarPlay, the phone did not answer AppProjection - asked the phone (request 1, try 1): Untake -> 0, RequestUI -> 0
[  124.300] picture: first video from the phone, 0.1 s after its screen stream was set up
[  124.500] screen: now with the phone
LOG
export COLLECT_IQ_DIR="$tmp/iq"; overview; unset COLLECT_IQ_DIR
sed -n '/^== CarPlay requests in order/,/^$/p' "$tmp/out" > "$tmp/order"
cat > "$tmp/want" <<'LOG'
== CarPlay requests in order (seconds since power-on, newest boot first) ==
start 2026-12-26 10:00
    50.0  the car wants Home in front, reason 12
    60.0  the car wants CarPlay in front, reason 316 (star button)
    70.0  no picture within 10 s, the car gave up, asked again and gave up 2 more times until 90 s
    75.0  tap on the CarPlay tile, but Home stayed
   120.0  the car wants CarPlay in front, reason 41 (as from its tile)
   120.0  the car asks the phone for its picture
   124.2  addioCable asks the phone for its picture, because no answer came
   124.3  first video from the phone
   124.5  the screen is now with the phone

LOG
diff "$tmp/want" "$tmp/order" || fail "requests in order"

# Nothing there, and damaged logs.
new; overview; problems 0; has none
head -c 20000 /dev/urandom > "$om/iap2bt.log"; cp "$om/iap2bt.log" "$run/cpaac.log"; cp "$om/iap2bt.log" "$fw/cpu-top.log"; cp "$om/iap2bt.log" "$om/flight-recorder.log"
mkdir -p "$tmp/ld/backtrace"; cp "$om/iap2bt.log" "$tmp/ld/backtrace/AppManager_deregister.txt"
dd if=/dev/zero of="$om/iap2-bridge-boot.log" bs=1024 count=64 2>/dev/null
overview; problems 0
echo "log-overview: ok"
