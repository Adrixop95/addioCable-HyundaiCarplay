#!/bin/sh
# ultra_repair_hint: when Ultra is chosen but the iPhone did not offer it (the shim leaves
# cpaac.ultra.repair), tell the driver once to pair it again, and again only after Ultra is chosen anew.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/run" "$tmp/om/iap2" "$tmp/bin"
awk '/^(ultra_repair_hint|driver_popup)\(\)\{/ {f=1} f {print} f && /^\}/ {f=0}' templates/iap2_bridge.sh.in |
    sed "s|/rw_data/ioniqapp/bin/ioniq-popup.sh|$tmp/bin/popup.sh|g" > "$tmp/fn.sh"
grep -q '^driver_popup' "$tmp/fn.sh"
printf 'echo "$1 | $2" >> "%s/popups"\n' "$tmp" > "$tmp/bin/popup.sh"
chmod +x "$tmp/bin/popup.sh"
run(){ R="$tmp/run" OM="$tmp/om" sh -c "L(){ echo \"\$*\" >> '$tmp/log'; }; . '$tmp/fn.sh'; ultra_repair_hint"; sleep 1; }
want(){ n=$(cat "$tmp/popups" 2>/dev/null | wc -l | tr -d ' '); [ "$n" -eq "$1" ] || { echo "FAIL: $2: $n pop-ups, not $1"; exit 1; }; }
run; want 0 "no flag"
: > "$tmp/run/cpaac.ultra.repair"
run; want 0 "Ultra is not chosen"
touch -t 202612270900 "$tmp/om/iap2/vs_ultra"
run; want 1 "Ultra chosen, not offered"
grep -q 'Forget This Car' "$tmp/popups"
grep -q 'did not offer it' "$tmp/log"
run; want 1 "told already"
touch -t 202612270900 "$tmp/om/iap2/ultra_repair_told"
touch -t 202612270930 "$tmp/om/iap2/vs_ultra"
run; want 2 "Ultra chosen again"
rm "$tmp/run/cpaac.ultra.repair"
touch -t 203001010000 "$tmp/om/iap2/vs_ultra"
run; want 2 "offered now"
# Unset pre-GPS clock (vs_ultra timestamp ahead of current system clock): must still fire only once
: > "$tmp/run/cpaac.ultra.repair"
touch -t 203501010000 "$tmp/om/iap2/vs_ultra"
run; want 3 "future vs_ultra (pre-GPS clock) fires once"
run; want 3 "pre-GPS clock must not re-fire on next keeper tick"
echo "ultra pairing hint: ok"
