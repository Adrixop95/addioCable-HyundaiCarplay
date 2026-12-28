#!/bin/sh
# tests/radio.sh - the markers vs-radio, vs-radio-read and vs-radio-off.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'chmod 755 "$tmp/rw/om/iap2" 2>/dev/null; rm -rf "$tmp"' EXIT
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

# storage that cannot be written: what was allowed stays as it was, the log says so, the marker waits for the next try
if [ "$(id -u)" != 0 ]; then
	O=$tmp/rw/om/iap2; mkdir -p "$tmp/t/iap2bt"
	printf '#!/bin/sh\necho "$1" >> "%s/calls"\n' "$tmp" > "$O/iap2_bridge.sh"; : > "$O/vs_listen"
	for c in 'vs-radio-off vs_radio all' 'vs-radio-read vs_radio all' 'vs-radio vs_radio read' 'cmd-off vs_cmd all' 'cmd-temp vs_cmd all'; do
		set -- $c
		echo "$3" > "$O/$2"; echo "$3" > "$tmp/t/iap2bt/vs-cmd"; : > "$tmp/usb/$1"; : > "$tmp/usb/CONTROL.log"; rm -f "$tmp/calls" "$tmp/usb/$1.done"
		chmod 555 "$O"; run; chmod 755 "$O"
		[ "$(cat "$O/$2")" = "$3" ] || fail "$1, not writable: $2 is now $(cat "$O/$2")"
		grep -q "$1: \|vs-radio: NOT saved" "$tmp/usb/CONTROL.log" && grep -q 'NOT saved' "$tmp/usb/CONTROL.log" || fail "$1, not writable: the log says $(cat "$tmp/usb/CONTROL.log")"
		[ -f "$tmp/usb/$1" ] && [ ! -f "$tmp/usb/$1.done" ] || fail "$1, not writable: marker used up"
		[ ! -s "$tmp/calls" ] || fail "$1, not writable: restarted"
		[ "$1" != cmd-off ] || [ ! -f "$tmp/t/iap2bt/vs-cmd" ] || fail "cmd-off: commands still go to the car now"
		run
		case $1 in *-off) [ ! -e "$O/$2" ] ;; *-read) [ "$(cat "$O/$2")" = read ] ;; cmd-temp) [ "$(cat "$O/$2")" = temp ] ;; *) [ "$(cat "$O/$2")" = all ] ;; esac || fail "$1, writable again: $2"
		[ -f "$tmp/usb/$1.done" ] || fail "$1, writable again: marker still there"
	done
	rm -f "$O/iap2_bridge.sh" "$O/vs_listen" "$O/vs_radio" "$O/vs_cmd"
fi
[ -z "$(find "$tmp/rw/om/iap2" -name '*.new')" ] || fail "half a file left behind"

# a language marker changes the language of IONIQ Tools and nothing else in its settings
mkdir -p "$tmp/rw/ioniqapp"; printf 'LANG_MODE=auto\nVEHICLE=other\nLANG=de\nDETECTED_LANG=de\nBRAND=kia\nSERVICE_KM=15000\nDRIVE_LOG=1\n' > "$tmp/rw/ioniqapp/settings.conf"
: > "$tmp/usb/lang-pl"; run
[ "$(LC_ALL=C sort "$tmp/rw/ioniqapp/settings.conf" | tr '\n' ' ')" = 'BRAND=kia DETECTED_LANG=de DRIVE_LOG=1 LANG=pl LANG_MODE=pl SERVICE_KM=15000 VEHICLE=other ' ] || fail "lang-pl: $(cat "$tmp/rw/ioniqapp/settings.conf")"
rm "$tmp/rw/ioniqapp/settings.conf"; : > "$tmp/usb/lang-pl"; run
[ "$(head -n 1 "$tmp/rw/ioniqapp/settings.conf")" = LANG=pl ] || fail "lang-pl without settings"

# the uninstall stick: the payload of another tool does not know the marker, so it is replaced, with a copy
if command -v bash >/dev/null 2>&1; then
	mkdir "$tmp/stick"; echo '# other tool' > "$tmp/stick/payload.sh"
	bash ./install.sh --uninstall --allow-dir "$tmp/stick" > "$tmp/out" 2>&1 || fail "uninstall stick: $(tail -3 "$tmp/out")"
	grep -q uninstall-carplay "$tmp/stick/payload.sh" && [ -f "$tmp/stick/uninstall-carplay" ] || fail "the uninstall stick cannot uninstall"
	grep -q 'other tool' "$tmp/stick/payload.sh.before-carplay" || fail "the other payload.sh is lost"
fi

[ ! -e "$tmp/reboots" ] || fail "restarted the unit"
echo "radio: ok"
