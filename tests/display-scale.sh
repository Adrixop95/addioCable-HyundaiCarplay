#!/bin/sh
# tests/display-scale.sh - the display scale (scale.conf) at boot: staged for the shim, unless the owner has set a size.
# What the shim does with it is in tests/display-layout.sh. Runs the shipped code of the template.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=${1:-$ROOT/templates/iap2_bridge.sh.in}
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
OM=$TMP/om; R=$TMP/run; STICK=$TMP/stick
mkdir -p "$OM/iap2" "$R" "$STICK"
{ awk '/^stage_scale\(\)\{/ { on = 1 } on { print } on && /^}/ { exit }' "$SRC"
  echo 'stage() {'
  awk '/^  rm -f "\$R\/cpaac.display"/ { print } /^  dsrc=""/ { on = 1 } /^  # CarPlay.s rounded display corners/ { exit } on { print }' "$SRC"
  echo '}'; } > "$TMP/fns.sh"
L() { echo "$*" >> "$TMP/log"; }
usb_mounts() { echo "$STICK"; }
chsmack() { :; }
refresh_vbt_name() { _vbt_name=$CAR; }
CAR=Elantra
. "$TMP/fns.sh"
now() { : > "$TMP/log"; stage; for f in display scale; do [ ! -e "$R/cpaac.$f" ] || tr '\n' ' ' < "$R/cpaac.$f"; echo "/"; done | tr -d '\n'; }

[ "$(now)" = 'n5=292 n6=110 //' ] || fail "nothing set: $(now)"
printf 'classic=120\nultra=150\n' > "$OM/iap2/scale.conf"
[ "$(now)" = 'n5=292 n6=110 /classic=120 ultra=150 /' ] || fail "scale: $(now)"
CAR=Inster; [ "$(now)" = '/classic=120 ultra=150 /' ] || fail "Inster: $(now)"; CAR=Elantra
: > "$OM/iap2/display_stock"
[ "$(now)" = '//' ] || fail "with display-stock: $(now)"
grep -q 'display scale: not used, .*display_stock sets the size' "$TMP/log" || fail "display-stock: no line in the log"
rm "$OM/iap2/display_stock"
echo n5=243 > "$OM/iap2/display.conf"
[ "$(now)" = 'n5=243 //' ] || fail "with the owner's display.conf: $(now)"
echo aa_dpi=160 > "$OM/iap2/display.conf"   # Android Auto only, no size
[ "$(now)" = 'aa_dpi=160 /classic=120 ultra=150 /' ] || fail "with aa_dpi only: $(now)"
rm "$OM/iap2/display.conf"; echo n5=0 > "$STICK/iap2_display.conf"
[ "$(now)" = 'n5=0 //' ] || fail "with a display.conf on the stick: $(now)"
rm "$STICK/iap2_display.conf"; : > "$OM/iap2/scale.conf"
[ "$(now)" = 'n5=292 n6=110 //' ] || fail "an old scale is kept: $(now)"
echo "display-scale: ok"
