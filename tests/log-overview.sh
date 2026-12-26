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
new(){ rm -rf "$om" "$run" "$fw" "$tmp/dmesg.txt"; mkdir -p "$om" "$run" "$fw" "$h/prev-1/last-session" "$h/prev-2/last-session"; }
overview(){ COLLECT_RW_OM="$om" COLLECT_RUN_DIR="$run" COLLECT_FLIGHT_DIR="$fw" sh scripts/collect_logs.sh --overview > "$tmp/out" 2>&1 || fail "exit code"; }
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

# Crashes: in both the kernel log and the flight recorder, but listed once; nothing else of the line is shown.
new
boot_log 13:00 46 > "$om/iap2-bridge-boot.log"
SEG='[ 7606.805426] mediamanager[4048]: segfault at 0 ip 00007feb3da511c7 error 4 in libsecret.so'
printf '%s\n[ 7700.000000] Out of memory: Kill process 77 (Secret) score 9\n[ 7800.000000] Secret $(x)[1]: segfault at 0\n' "$SEG" > "$tmp/dmesg.txt"
printf '[2026-12-26 15:07:08 | up 7616.48s] EVENT=KERNEL_ALERT | %s\n' "$SEG" > "$om/flight-recorder.log"
overview; problems 2
has '- 2026-12-26 15:07  mediamanager crashed (7607 s after power-on)'
grep -q '^- .*  a program was killed, the unit was out of memory (7700 s after power-on)$' "$tmp/out" || fail "out of memory"
! grep -qiE 'secret|AA_BB|0123abcd|7feb' "$tmp/out" || fail "private data"

# Nothing there, and damaged logs.
new; overview; problems 0; has none
head -c 20000 /dev/urandom > "$om/iap2bt.log"; cp "$om/iap2bt.log" "$run/cpaac.log"; cp "$om/iap2bt.log" "$fw/cpu-top.log"; cp "$om/iap2bt.log" "$om/flight-recorder.log"
dd if=/dev/zero of="$om/iap2-bridge-boot.log" bs=1024 count=64 2>/dev/null
overview; problems 0
echo "log-overview: ok"
