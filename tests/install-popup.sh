#!/bin/sh
# The messages on the screen during a USB install: when payload.sh sends which one, and what is in them.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
mkdir -p "$tmp/bin" "$tmp/t"
# dbus-send stand-in: decodes the message to "<ms> <title> | <body>"
cat > "$tmp/bin/dbus-send" <<EOF
#!/bin/sh
for a in "\$@"; do case "\$a" in array:byte:*) l=\${a#array:byte:} ;; esac; done
f=\$(echo "\$l" | awk -F, '{ t = \$21 + 256 * \$22; b = \$25 + 256 * \$26; if (NF != 40 + t + b) printf "BAD LENGTH "
	printf "%d ", \$17 + 256 * \$18; for (i = 41; i <= NF; i++) { if (i == 41 + t) printf " | "; printf "\\\\%03o", \$i } }')
printf "\$f\n" >> "$tmp/popups"
EOF
for c in mount systemctl chsmack; do printf '#!/bin/sh\nexit 0\n' > "$tmp/bin/$c"; done
command -v sha256sum > /dev/null || printf '#!/bin/sh\nexec shasum -a 256 "$@"\n' > "$tmp/bin/sha256sum"
chmod +x "$tmp"/bin/*
PATH=$tmp/bin:$PATH; export PATH
DBUS_SESSION_BUS_ADDRESS=test; export DBUS_SESSION_BUS_ADDRESS

# --- the texts, in each language ---
for l in en de fr it sv tr pl sk es; do
	mkdir -p "$tmp/om/iap2"; echo "LANG=$l" > "$tmp/om/iap2/lang.conf"; : > "$tmp/popups"
	for st in start "done" failed; do COLLECT_RW_OM="$tmp/om" sh scripts/collect_logs.sh --install-popup "$st" v1.2.65 "$tmp"; done
	[ "$(wc -l < "$tmp/popups")" -eq 3 ] || fail "$l: $(cat "$tmp/popups")"
	[ "$(grep -c 'addioCable v1.2.65' "$tmp/popups")" -eq 3 ] || fail "$l: no version: $(cat "$tmp/popups")"
	! grep -q 'BAD LENGTH' "$tmp/popups" || fail "$l: wrong lengths"
	head -n 1 "$tmp/popups" | grep -q '^60000 ' || fail "$l: how long: $(head -n 1 "$tmp/popups")"
	[ "$l" = en ] || ! grep -q 'screen' "$tmp/popups" || fail "$l: English text"
done
grep -q '^60000 Instalando addioCable v1.2.65 | No toque nada' "$tmp/popups" || fail "text: $(cat "$tmp/popups")"

# --- when payload.sh sends them (its restart of the unit is replaced: this must never restart a computer) ---
sed -e "s|/tmp/|$tmp/t/|g; s|/rw_data|$tmp/rw|g; s|/etc/systemd|$tmp/etc|g; s|/run/|$tmp/t/|g" \
	-e 's|^reboot_hu() {$|reboot_hu() { echo reboot >> "'"$tmp"'/popups"; return 0|' usb-control/payload.sh > "$tmp/payload.sh"
grep -q '^reboot_hu() { echo reboot' "$tmp/payload.sh" || fail "reboot_hu not replaced"
stick() {	# <preflight status>
	rm -rf "${tmp:?}/usb" "${tmp:?}/rw"; mkdir -p "$tmp/usb/iap2" "$tmp/usb/scripts" "$tmp/rw"; : > "$tmp/popups"
	cp "$tmp/payload.sh" "$tmp/usb/payload.sh"; echo "exit $1" > "$tmp/usb/scripts/preflight.sh"
	echo 'ADDIO_VERSION=v1.2.65   # x' > "$tmp/usb/iap2/iap2_bridge.sh"
	: > "$tmp/usb/iap2/iap2bt"; : > "$tmp/usb/iap2/libcpaac.so"; : > "$tmp/usb/deploy"
	cp scripts/collect_logs.sh "$tmp/usb/iap2/"
	( cd "$tmp/usb/iap2" && sha256sum iap2_bridge.sh iap2bt libcpaac.so > "$tmp/sums" && mv "$tmp/sums" SHA256SUMS )
}
seen() { sleep 1; sed 's/ |.*//; s/^[0-9]* //' "$tmp/popups" | LC_ALL=C sort | tr '\n' ';'; }
run() { st=0; env "$@" sh "$tmp/usb/payload.sh" "$tmp/usb" > "$tmp/out" 2>&1 || st=$?; }

stick 0; run A=1
[ $st -eq 0 ] || fail "install: $(cat "$tmp/out" "$tmp/usb/CONTROL.log")"
got=$(seen)
[ "$got" = "Installing addioCable v1.2.65;Installing addioCable v1.2.65;addioCable v1.2.65 installed;reboot;" ] || fail "install: $got"

stick 1; run A=1; got=$(seen)
[ $st -eq 1 ] && [ "$got" = "Installing addioCable v1.2.65;addioCable v1.2.65 was not installed;" ] || fail "refused: $st $got"

# a damaged file on the stick
stick 0; echo x >> "$tmp/usb/iap2/iap2bt"; run A=1; got=$(seen)
case "$st $got" in "1 "*"was not installed;") ;; *) fail "bad file: $st $got" ;; esac

# run by IONIQ Tools, which says itself that it starts and what was left out
stick 1; run IONIQAIO_FROM_IQ=1; got=$(seen)
[ $st -eq 1 ] && [ -z "$got" ] || fail "from IONIQ Tools, refused: $st $got"
stick 0; run IONIQAIO_FROM_IQ=1; got=$(seen)
[ "$got" = "Installing addioCable v1.2.65;addioCable v1.2.65 installed;reboot;" ] || fail "from IONIQ Tools: $got"

# no marker: nothing on the screen
stick 0; mv "$tmp/usb/deploy" "$tmp/usb/deploy.done"; run A=1; got=$(seen)
[ -z "$got" ] || fail "without a marker: $got"
echo "install-popup: ok"
