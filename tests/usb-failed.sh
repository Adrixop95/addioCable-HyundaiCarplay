#!/bin/sh
# usb_wifi_failed: when a connected adapter did not start, log it and show one pop-up per boot
# (IONIQ Tools' pop-up when installed); stay silent when no adapter is connected.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/usb-wifi" "$tmp/run" "$tmp/om" "$tmp/ioniqapp/bin"
awk '/^(usb_wifi_failed|usb_kernel_lines|driver_popup)\(\)\{/ {f=1} f {print} f && /^\}/ {f=0}' templates/iap2_bridge.sh.in |
    sed "s|/rw_data/ioniqapp/bin/ioniq-popup.sh|$tmp/ioniqapp/bin/ioniq-popup.sh|g" > "$tmp/fn.sh"
grep -q '^usb_wifi_failed' "$tmp/fn.sh"
cat > "$tmp/usb-wifi/usb-wifi.sh" <<EOF
case "\$1" in present) test -f "$tmp/adapter" ;; *) exit 2 ;; esac
EOF
cat > "$tmp/ioniqapp/bin/ioniq-popup.sh" <<EOF
echo "popup: \$1 | \$2" >> "$tmp/popups"
EOF
chmod +x "$tmp/ioniqapp/bin/ioniq-popup.sh"
run(){
    USB_WIFI="$tmp/usb-wifi" R="$tmp/run" OM="$tmp/om" LOG="$tmp/log" sh -c "L(){ echo \"\$*\" >> '$tmp/log'; }; . '$tmp/fn.sh'; usb_wifi_failed"
    sleep 1
}
# No adapter: nothing logged, no pop-up.
run
[ ! -e "$tmp/log" ] && [ ! -e "$tmp/popups" ]
# Adapter connected but not started: one log line and one pop-up.
touch "$tmp/adapter"
run
grep -q 'did not start' "$tmp/log"
[ "$(grep -c 'Wi-Fi adapter did not start' "$tmp/popups")" -eq 1 ]
grep -q 'USB hub' "$tmp/popups"
# Again in the same boot: logged, but no second pop-up.
run
[ "$(grep -c 'did not start' "$tmp/log")" -eq 2 ]
[ "$(grep -c 'Wi-Fi adapter did not start' "$tmp/popups")" -eq 1 ]
# ap_on_air rejects a wedged USB chip whose iw channel (2412 MHz) disagrees with wpa_cli freq=5180.
awk '/^ap_on_air\(\)\{/ {f=1} f {print} f && /^\}/ {f=0}' templates/iap2_bridge.sh.in > "$tmp/ap_fn.sh"
grep -q '^ap_on_air' "$tmp/ap_fn.sh"
USB_WIFI="$tmp/usb-wifi" sh -c '
  wpa_st(){ printf "mode=AP\nwpa_state=COMPLETED\nfreq=5180\n"; }
  iw(){ printf "Interface wlan0\n\ttype AP\n\tchannel 36 (5180 MHz), width: 20 MHz\n"; }
  . "'"$tmp/ap_fn.sh"'"
  ap_on_air
'
if USB_WIFI="$tmp/usb-wifi" sh -c '
  wpa_st(){ printf "mode=AP\nwpa_state=COMPLETED\nfreq=5180\n"; }
  iw(){ printf "Interface wlan0\n\ttype AP\n\tchannel 1 (2412 MHz), width: 20 MHz\n"; }
  . "'"$tmp/ap_fn.sh"'"
  ap_on_air
'; then
    echo "ap_on_air accepted mismatched USB Wi-Fi frequency" >&2
    exit 1
fi
# EV6 260820 vbtd-63 standalone USB-WiFi-Probe (no iap2/iap2bt on stick, ioniqApp#61):
# PREFLIGHT_PROBE_ONLY=1 passes on known 260820 sha without iap2/iap2bt, while normal deploy
# (unset PREFLIGHT_PROBE_ONLY on real-car empty ROOT) still fails closed if iap2/iap2bt is absent.
pr="$tmp/probe-ev6"
mkdir -p "$pr/bin" "$pr/scripts" "$pr/iap2/usb-wifi" "$pr/app/bin" "$pr/app/lib" "$pr/rw_data" "$pr/tmp"
pr=$(cd "$pr" && pwd -P)
cp scripts/preflight.sh "$pr/scripts/"
cp scripts/probe-usb-wifi.sh "$pr/payload.sh"
cat > "$pr/iap2/usb-wifi/usb-wifi.sh" <<'SH'
#!/bin/sh
case "$1" in
  verify|check) echo "verified 2357:012e 88x2bu"; exit 0 ;;
  status) echo "2357:012e 88x2bu"; exit 0 ;;
  *) exit 0 ;;
esac
SH
touch "$pr/app/bin/vbtd-51" "$pr/app/bin/vbtd-63" "$pr/app/lib/libCarPlayAppFramework.so"
ln -s "$pr/app/bin/vbtd-63" "$pr/tmp/vbtd"
cat > "$pr/bin/sha256sum" <<'SH'
#!/bin/sh
case "$1" in
  */vbtd-51) echo "36276845dce4d3ff0e7236d30b6e011762f57a3333e22708b37ada248b630b16" ;;
  */vbtd-63) echo "8de06ef7039c7d48c824419df20448e328525ef50f3ecd34b3bd348cbd5ae75b" ;;
  */libCarPlayAppFramework.so) echo "ac95ce65edf575d278f8d89ba4b7d054da28b623d83ccc6c745d489288fd1793" ;;
  *) echo "0000000000000000000000000000000000000000000000000000000000000000" ;;
esac
SH
chmod +x "$pr/bin/sha256sum"
PATH="$pr/bin:$PATH" ROOT_PREFIX="$pr" sh "$pr/payload.sh" "$pr"
grep -q 'vbtd-63: known 260820 sha verified (probe-only; ELF anchor check runs on install)' "$pr/USB-WIFI.log"
grep -q 'OK: supported' "$pr/USB-WIFI.log"
! grep -q 'Installation refused' "$pr/USB-WIFI.log"
sed 's/elif \[ -z "\$ROOT" \] || \[ -f "\$_iap2bt" \]; then/elif true; then/' "$pr/scripts/preflight.sh" > "$pr/scripts/preflight-realcar.sh"
if PATH="$pr/bin:$PATH" ROOT_PREFIX="$pr" sh "$pr/scripts/preflight-realcar.sh" > "$pr/deploy.out" 2>&1; then
    echo "deploy preflight without iap2bt unexpectedly succeeded on EV6 260820" >&2
    exit 1
fi
grep -q 'iap2bt missing on USB stick for vbtd-63 verify' "$pr/deploy.out"
PATH="$pr/bin:$PATH" ROOT_PREFIX="$pr" PREFLIGHT_PROBE_ONLY=1 sh "$pr/scripts/preflight-realcar.sh" > "$pr/probe.out" 2>&1
grep -q 'OK: supported' "$pr/probe.out"
echo "USB adapter failure message checks passed"
