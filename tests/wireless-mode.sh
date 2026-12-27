#!/bin/sh
# set_wireless_mode: the file is written whole, and only real changes are noted, with who made them.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/iap2"
awk '/^(set_wireless_mode|open_smack)\(\) \{/ {f=1} f {print} f && /^\}/ {f=0}' usb-control/payload.sh > "$tmp/fn.sh"
grep -q '^set_wireless_mode' "$tmp/fn.sh"
chsmack(){ :; }   # only the car has it
WMODE_DIR="$tmp"; . "$tmp/fn.sh"
log="$tmp/mode-changes.log"
set_wireless_mode both "the first install"
set_wireless_mode both "a marker on the USB stick"
set_wireless_mode aa "a marker on the USB stick"
[ "$(cat "$tmp/iap2/mode.conf")" = "mode=aa" ]
[ "$(wc -l < "$log" | tr -d ' ')" -eq 2 ]
grep -q 'none -> both by the first install$' "$log"
grep -q 'both -> aa by a marker on the USB stick$' "$log"
i=0; while [ $i -lt 40 ]; do set_wireless_mode both x; set_wireless_mode aa x; i=$((i+1)); done
[ "$(wc -l < "$log" | tr -d ' ')" -eq 50 ]
[ ! -e "$tmp/iap2/mode.conf.new" ]
echo "wireless mode: ok"
