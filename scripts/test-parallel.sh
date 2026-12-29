#!/bin/bash
# Compila una vez y ejecuta todos los tests repartidos en 5 procesos (swift test no admite varios a la vez).
# PDF_SAMPLES=/carpeta mide además la velocidad con los PDF de esa carpeta; PDF_FORMS=/carpeta, rellena formularios reales.
set -euo pipefail
cd "$(dirname "$0")/.."
LOGS="$(mktemp -d)"; trap 'rm -rf "$LOGS"' EXIT
swift build --build-tests >"$LOGS/build" 2>&1 || { grep -E 'error' "$LOGS/build" | sort -u >&2; exit 1; }
CLT=/Library/Developer/CommandLineTools
pids=()
run() { # paquete de tests, parte
  local b="$PWD/.build/out/Products/Debug/$1.xctest/Contents/MacOS/$1"
  PHASE0_SHARD=${2:-} DYLD_FRAMEWORK_PATH="$CLT/Library/Developer/Frameworks" DYLD_LIBRARY_PATH="$CLT/Library/Developer/usr/lib" \
    "$CLT/usr/libexec/swift/pm/swiftpm-testing-helper" --test-bundle-path "$b" "$b" --testing-library swift-testing \
    >"$LOGS/$1-${2%%/*}" 2>&1 &
  pids+=($!)
}
run PDFSimpleTests ""
for i in 0 1 2 3; do run Phase0Tests $i/4; done
status=0
for p in "${pids[@]}"; do wait "$p" || status=1; done
grep -hE 'QPDF|MUESTRA|MISMATCH|✘|Test run with|Fatal|Expectation|↳.*(false|→)' "$LOGS"/* | grep -v 'argument path →.*started' || true
exit $status
