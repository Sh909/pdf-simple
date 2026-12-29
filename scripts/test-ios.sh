#!/bin/bash
# Ejecuta los tests en un simulador de iPhone y otro de iPad, creados para la ocasión y borrados al terminar. Necesita Xcode.
#   scripts/test-ios.sh            los dos
#   scripts/test-ios.sh iphone     solo uno (iphone o ipad)
#   DISPOSITIVO=<udid> scripts/test-ios.sh          en un simulador que ya existe, sin borrarlo
#   FILTRO=TouchTests scripts/test-ios.sh iphone    solo algunos tests
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d "$(xcode-select -p)/Platforms/iPhoneOS.platform" ] || export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
[ -f Vendor/iphonesimulator/PDFium/libpdfium.dylib ] || scripts/fetch-pdfium-ios.sh
[ -f Vendor/QPDF/include/jpeglib.h ] || scripts/build-qpdf.sh
[ -f Vendor/iphonesimulator/QPDF/libqpdf.a ] || scripts/build-qpdf.sh ios
LOGS="$(mktemp -d)"; devices=()
finish() { for d in ${devices[@]+"${devices[@]}"}; do xcrun simctl shutdown "$d" 2>/dev/null || true; xcrun simctl delete "$d" || true; done; rm -rf "$LOGS"; }
trap finish EXIT

# Los simuladores arrancan mientras se compila.
kinds=(${1:-iphone ipad}); [ -z "${DISPOSITIVO:-}" ] || kinds=(simulador)
for kind in "${kinds[@]}"; do
  case $kind in
    iphone) type=iPhone-17 ;;
    ipad) type=iPad-Air-11-inch-M3 ;;
    simulador) echo "$DISPOSITIVO" >"$LOGS/$kind.id"; continue ;;
    *) echo "Dispositivo desconocido: $kind" >&2; exit 1 ;;
  esac
  id="$(xcrun simctl create "PDF Simple tests $kind" "com.apple.CoreSimulator.SimDeviceType.$type" 2>/dev/null)"
  devices+=("$id"); echo "$id" >"$LOGS/$kind.id"
  xcrun simctl boot "$id"
done

export PDFSIMPLE_SDK=iphonesimulator
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"; TRIPLE=arm64-apple-ios17.0-simulator
FLAGS=(--build-tests --scratch-path .build/ios-tests --triple $TRIPLE --sdk "$SDK")
swift build "${FLAGS[@]}" >"$LOGS/build" 2>&1 || { grep -E 'error' "$LOGS/build" | sort -u >&2; exit 1; }
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)"

DEV="$(xcrun --sdk iphonesimulator --show-sdk-platform-path)/Developer"
APP=.build/ios-tests/TestHost.app
rm -rf "$APP"; mkdir -p "$APP/Frameworks/PDFium.framework" "$APP/PlugIns"
xcrun --sdk iphonesimulator swiftc -swift-version 6 -target $TRIPLE -sdk "$SDK" -F "$DEV/Library/Frameworks" -Xlinker -rpath -Xlinker @executable_path/Frameworks \
  scripts/ios-test-host/main.swift -o "$APP/TestHost"
# Sin esto, iOS usaría el diseño antiguo (véase make-ios-app.sh).
xcrun vtool -set-build-version iossim 17.0 "$(xcrun --sdk iphonesimulator --show-sdk-version)" -replace -output "$APP/TestHost" "$APP/TestHost" 2>/dev/null
cp Resources/iOS/Info.plist "$APP/Info.plist"
plutil -replace CFBundleExecutable -string TestHost "$APP/Info.plist"
plutil -replace CFBundleIdentifier -string local.pdfsimple.tests "$APP/Info.plist"
cp Vendor/iphonesimulator/PDFium/libpdfium.dylib "$APP/Frameworks/PDFium.framework/PDFium"
plutil -create xml1 "$APP/Frameworks/PDFium.framework/Info.plist"
for pair in CFBundleIdentifier=local.pdfsimple.pdfium CFBundleExecutable=PDFium CFBundleName=PDFium CFBundlePackageType=FMWK CFBundleVersion=8230 MinimumOSVersion=17.0; do
  plutil -insert "${pair%%=*}" -string "${pair#*=}" "$APP/Frameworks/PDFium.framework/Info.plist"
done
cp -R "$DEV"/Library/Frameworks/{Testing,_Testing_*,XCTest,XCUIAutomation}.framework "$DEV"/Library/PrivateFrameworks/{XCTestCore,XCTestSupport,XCTAutomationSupport}.framework \
  "$DEV"/usr/lib/{libXCTestSwiftSupport,lib_TestingInterop}.dylib "$APP/Frameworks/"
cp -R "$BIN/PDFSimpleTests.xctest" "$APP/PlugIns/"

run() { # nombre, tipo de dispositivo
  local id; id="$(cat "$LOGS/$1.id")"
  xcrun simctl bootstatus "$id" -b >/dev/null
  xcrun simctl install "$id" "$APP"
  xcrun simctl launch --console-pty "$id" local.pdfsimple.tests ${FILTRO:+--filter "$FILTRO"} >"$LOGS/$1.log" 2>&1 || true
  grep -q "RESULTADO 0" "$LOGS/$1.log"
}
status=0
for kind in "${kinds[@]}"; do
  # De uno en uno: con el equipo saturado, las esperas de la interfaz no son fiables.
  run $kind || status=1
  echo "== $kind"
  grep -E '✘|Test run with|Fatal|Expectation|No se han podido|RESULTADO' "$LOGS/$kind.log" || tail -20 "$LOGS/$kind.log"
done
exit $status
