#!/bin/sh
# tests/radio.sh - the markers vs-radio, vs-radio-read and vs-radio-off.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
mkdir -p "$tmp/bin" "$tmp/t" "$tmp/rw/om/iap2" "$tmp/usb/scripts"
for c in mount systemctl chsmack; do printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/$c"; done
chmod +x "$tmp"/bin/*
PATH=$tmp/bin:$PATH; export PATH
DBUS_SESSION_BUS_ADDRESS=test; export DBUS_SESSION_BUS_ADDRESS
sed -e "s|/tmp/|$tmp/t/|g; s|/rw_data|$tmp/rw|g; s|/etc/systemd|$tmp/etc|g; s|/run/|$tmp/t/|g" \
	-e 's|^reboot_hu() {$|reboot_hu() { echo reboot >> "'"$tmp"'/reboots"; return 0|' usb-control/payload.sh > "$tmp/usb/payload.sh"
grep -q '^reboot_hu() { echo reboot' "$tmp/usb/payload.sh" || fail "reboot_hu not replaced"
run() { sh "$tmp/usb/payload.sh" "$tmp/usb" > "$tmp/out" 2>&1 || fail "payload: $(tail -5 "$tmp/out")"; }

: > "$tmp/usb/vs-radio"; run
[ "$(cat "$tmp/rw/om/iap2/vs_radio")" = all ] && [ -f "$tmp/usb/vs-radio.done" ] || fail "vs-radio: $(cat "$tmp/out")"
: > "$tmp/usb/vs-radio-read"; run
[ "$(cat "$tmp/rw/om/iap2/vs_radio")" = read ] && [ -f "$tmp/usb/vs-radio-read.done" ] || fail "vs-radio-read"
: > "$tmp/usb/vs-radio-off"; run
[ ! -f "$tmp/rw/om/iap2/vs_radio" ] && [ ! -f "$tmp/usb/vs-radio-off" ] || fail "vs-radio-off"

# vs-radio combined with another standalone control marker (e.g. cmd-all or lang-de) must run both
: > "$tmp/usb/vs-radio"; : > "$tmp/usb/cmd-all"; run
[ "$(cat "$tmp/rw/om/iap2/vs_radio")" = all ] && [ -f "$tmp/usb/vs-radio.done" ] || fail "vs-radio + cmd-all: radio skipped"
[ "$(cat "$tmp/rw/om/iap2/vs_cmd")" = all ] && [ -f "$tmp/usb/cmd-all.done" ] || fail "vs-radio + cmd-all: cmd-all dropped"
: > "$tmp/usb/vs-radio-read"; : > "$tmp/usb/lang-de"; run
[ "$(cat "$tmp/rw/om/iap2/vs_radio")" = read ] && [ -f "$tmp/usb/vs-radio-read.done" ] || fail "vs-radio-read + lang-de: radio skipped"
grep -q '^de$' "$tmp/rw/om/iap2/lang.conf" && [ -f "$tmp/usb/lang-de.done" ] || fail "vs-radio-read + lang-de: lang-de dropped"

[ ! -e "$tmp/reboots" ] || fail "restarted the unit"
echo "radio: ok"
