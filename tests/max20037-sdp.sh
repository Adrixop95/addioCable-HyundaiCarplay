#!/bin/sh
# tests/max20037-sdp.sh - verifies the experimental MAX20037 I2C SDP path is cleanly retired (#242)
# while deploy and max20037-sdp-off still remove any leftover /rw_data/om/iap2/max20037_sdp flag.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }

if grep -q 'max20037_sdp_apply' "$ROOT/templates/iap2_bridge.sh.in" "$ROOT/scripts/usb-projection.sh"; then
  fail "retired max20037_sdp_apply still present in runtime scripts"
fi
if grep -q 'i2cset' "$ROOT/templates/iap2_bridge.sh.in"; then
  fail "unexpected i2cset write left in templates/iap2_bridge.sh.in"
fi
if grep -Fq 'max20037-sdp-on' "$ROOT/usb-control/payload.sh"; then
  fail "retired max20037-sdp-on marker still present in usb-control/payload.sh"
fi
grep -Fq 'rm -f /rw_data/om/iap2/max20037_sdp' "$ROOT/usb-control/payload.sh" || \
  fail "missing leftover max20037_sdp cleanup in usb-control/payload.sh"
grep -Fq 'max20037-sdp-off' "$ROOT/usb-control/payload.sh" || \
  fail "missing max20037-sdp-off cleanup handler in usb-control/payload.sh"

echo "PASS: max20037-sdp (retired I2C write path, deploy & max20037-sdp-off leftover cleanup)"
