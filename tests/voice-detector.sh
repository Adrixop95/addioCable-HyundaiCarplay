#!/bin/sh
# Optional host test. Dependencies and model are never part of a USB build.
set -eu
: "${SHERPA:?set SHERPA to the sherpa-onnx C API prefix}"
: "${MODEL:?set MODEL to the GigaSpeech 3.3M keyword model directory}"
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
ulimit -c 0
flags=$(pkg-config --cflags --libs speexdsp pocketsphinx opus)
# shellcheck disable=SC2086
${CC:-cc} -std=c11 -O2 -UNDEBUG -Wall -Wextra -Werror ${SAN-} -I"$SHERPA/include" \
	"$ROOT/tests/voice-detector.c" -L"$SHERPA/lib" -Wl,-rpath,"$SHERPA/lib" \
	-lsherpa-onnx-c-api $flags ${LDFLAGS-} -lespeak-ng -lm -o "$TMP/detector"
cd "$MODEL"
"$TMP/detector"
