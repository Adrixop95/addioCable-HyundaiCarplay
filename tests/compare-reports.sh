#!/bin/sh
# tests/compare-reports.sh - scripts/compare_reports.py on two made-up reports that share a boot.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail(){ echo "FAIL: $*"; cat "$tmp/out"; exit 1; }
has(){ grep -qxF -- "$1" "$tmp/out" || fail "missing: $1"; }
compare(){ python3 scripts/compare_reports.py "$tmp/$1" "$tmp/$2" > "$tmp/raw" 2>&1 || { cp "$tmp/raw" "$tmp/out"; return 1; }; sed 's/  */ /g; s/^ //; s/ $//' "$tmp/raw" > "$tmp/out"; }
boot(){ echo "boot $1  bridge 6.5  driver 12.0  hotspot $2  phone on Bluetooth 16.7  phone dialled 21.0  session $3 (CarPlay)  $4audio $5  addioCable $6"; }

cat > "$tmp/old" <<LOG
== Problems found (newest boot first) ==
- 2026-12-26 10:00  CarPlay was gone for 65.0 s (from 1340 s)
- 2026-12-26 09:00  CarPlay was gone for 11 min (from 200 s)
- 2026-12-26 09:00  the start of CarPlay stalled at 53 s: the phone never asked to start CarPlay
Only known patterns are searched, so "none" does not prove that all was well.

== Start times (seconds since power-on, newest boot first) ==
$(boot '2026-12-26 10:00' 20.0 30.0 '' 50.0 v1.2.64)
$(boot '2026-12-26 09:00' 22.0 34.0 '' - v1.2.64)
- = not in the logs, or later than 15 minutes. audio = first sound played over CarPlay

== Drives (newest first) ==
drive 2026-12-26 10:00  CarPlay for 60 min, interrupted 1x for 65.0 s in all  logs reach 61 min
drive 2026-12-26 09:00  CarPlay for 60 min, interrupted 2x for 12 min in all  logs reach 80 min

=== addioCable Diagnostic Summary ===
LOG
cat > "$tmp/new" <<LOG
== Problems found (newest boot first) ==
- 2026-12-27 11:00  CarPlay was gone for 8.4 s (from 119 s)
- 2026-12-27 08:00  AppNavi was stopped by the system 48 s after power-on, as it does with an app that takes over 10 s to start
- 2026-12-26 10:00  CarPlay was gone for 65.0 s (from 1340 s)

== Start times (seconds since power-on, newest boot first) ==
$(boot '2026-12-27 11:00' 18.0 25.0 'picture 27.5  ' 45.0 v1.2.66)
$(boot '2026-12-27 08:00' 18.0 27.0 'picture -  ' - v1.2.66)
$(boot '2026-12-26 10:00' 20.0 30.0 '' 50.0 v1.2.64)

== Drives (newest first) ==
drive 2026-12-27 11:00  CarPlay for 120 min, interrupted 1x for 8.4 s in all  logs reach 121 min
drive 2026-12-27 08:00  no session  logs reach 3 min
drive 2026-12-26 10:00  CarPlay for 60 min, interrupted 1x for 65.0 s in all  logs reach 61 min

=== addioCable Diagnostic Summary ===
LOG
compare old new || fail "exit code"
has 'old: 2 boots, addioCable v1.2.64'
has 'new: 2 boots, addioCable v1.2.66'
has 'hotspot 21.0 (2) 18.0 (2) -3.0'
has 'session 32.0 (2) 26.0 (2) -6.0'
has 'picture - 27.5 (1)'
has 'old: 120 min connected, interrupted 3x, 1.5 per hour'
has 'new: 120 min connected, interrupted 1x, 0.5 per hour'
has '2 -> 1 CarPlay was gone for N'
has '1 -> 0 the start of CarPlay stalled at N [gone]'
has '0 -> 1 AppNavi was stopped by the system N after power-on [new]'

if compare old old; then fail "the same report twice"; fi
echo 'nothing here' > "$tmp/empty"; if compare old empty; then fail "a file without start times"; fi
head -c 5000 /dev/urandom > "$tmp/bin"; if compare bin new; then fail "a damaged file"; fi
if grep -q Traceback "$tmp/out"; then fail "traceback"; fi
echo "compare-reports: ok"
