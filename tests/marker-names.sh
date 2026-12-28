#!/bin/sh
# Every marker of payload.sh also works with ".txt" at the end, which Windows adds and hides
# (addioCable#34: diag-on.txt did nothing).
set -eu
cd "$(dirname "$0")/.."
P=usb-control/payload.sh
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }
usb_root=$t/stick; mkdir "$usb_root"
log() { echo "$*" >> "$t/log"; }
eval "$(sed -n '/^MARKERS=/p; /^plain_markers()/,/^}/p' $P)"
[ -n "${MARKERS:-}" ] || fail "no list of markers in $P"
grep -q '^plain_markers$' $P || fail "plain_markers is not called"

# Each name that the script looks up on the stick has to be in the list
for m in $(grep -oE '\[ -f "\$usb_root/[a-z0-9-]+" \]' $P | sed 's/.*root\///; s/".*//' | sort -u) \
    $(grep -oE 'has_marker [a-z0-9-]+' $P | cut -d' ' -f2 | sort -u); do
    case "$m" in flight-off|flight-box|sinon-busybox|busybox|uninstall*) continue ;; esac   # recorder, tools, own lookup
    case " $MARKERS " in *" $m "*) ;; *) fail "$m is missing in MARKERS" ;; esac
done

: > "$usb_root/diag-on.txt"; : > "$usb_root/Vs-Radio.TXT"; : > "$usb_root/flight-off.txt"
echo mine > "$usb_root/notes.txt"; echo log > "$usb_root/addioCable-bugreport.txt"
: > "$usb_root/dock-bottom"; echo keep > "$usb_root/dock-bottom.txt"
plain_markers
for m in diag-on vs-radio flight-off notes.txt addioCable-bugreport.txt dock-bottom dock-bottom.txt; do
    [ -f "$usb_root/$m" ] || fail "$m is missing: $(ls "$usb_root")"
done
[ ! -e "$usb_root/diag-on.txt" ] || fail "diag-on.txt is still there"
[ ! -s "$usb_root/dock-bottom" ] || fail "a marker that is there was overwritten"
echo "marker-names: ok"
