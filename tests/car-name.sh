#!/bin/sh
# vbt_name: the car's name is remembered, so a boot that still shows LG's placeholder uses the real one.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
OM="$tmp/om"; VBT_CONF="$tmp/vbt.json"; mkdir -p "$OM/iap2"
awk '/^vbt_name\(\)\{/ {f=1} f {print} f && /^\}/ {f=0}' templates/iap2_bridge.sh.in > "$tmp/fn.sh"
grep -q '^vbt_name' "$tmp/fn.sh"
. "$tmp/fn.sh"
car(){ printf '{ "Default Device Name" : "%s", "Device Name" : "" }\n' "$1" > "$VBT_CONF"; }
is(){ [ "$(vbt_name)" = "$1" ] || { echo "FAIL: '$(vbt_name)', not '$1' ($2)"; exit 1; }; }
car Soul; is "" "placeholder, name never seen"
car Elantra; is Elantra "real name"
car Soul; is Elantra "placeholder later"
car ""; is Elantra "empty"
rm "$VBT_CONF"; is Elantra "file not there yet"
car "IONIQ 6"; is "IONIQ 6" "another real name wins"
car Soul; is "IONIQ 6" "and is remembered"
echo "car name: ok"
