#!/bin/bash
# Genera la app para iPhone y iPad en build/ios/<sdk>/PDF Simple.app. Necesita Xcode, pero no un proyecto.
#   scripts/make-ios-app.sh                         para el simulador
#   scripts/make-ios-app.sh dispositivo [perfil]    para un iPhone o iPad. Con un perfil (.mobileprovision), la firma;
#                                                   sin él, queda sin firmar y no se puede instalar.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
[ -d "$(xcode-select -p)/Platforms/iPhoneOS.platform" ] || export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [ "${1:-simulador}" = dispositivo ]; then SDK=iphoneos; TRIPLE=arm64-apple-ios17.0; else SDK=iphonesimulator; TRIPLE=arm64-apple-ios17.0-simulator; fi
PROFILE="${2:-}"
[ -f "Vendor/$SDK/PDFium/libpdfium.dylib" ] || scripts/fetch-pdfium-ios.sh
[ -f Vendor/PDFium/LICENSE ] || scripts/fetch-pdfium.sh
[ -f Vendor/QPDF/include/jpeglib.h ] || scripts/build-qpdf.sh  # las cabeceras son las mismas
[ -f "Vendor/$SDK/QPDF/libqpdf.a" ] || scripts/build-qpdf.sh ios

export PDFSIMPLE_SDK=$SDK
FLAGS=(--scratch-path ".build/$SDK" -c release --product PDFSimple --triple $TRIPLE --sdk "$(xcrun --sdk $SDK --show-sdk-path)")
swift build "${FLAGS[@]}"
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)/PDFSimple"

APP="build/ios/$SDK/PDF Simple.app"
FRAMEWORK="$APP/Frameworks/PDFium.framework"
rm -rf "$APP"
mkdir -p "$FRAMEWORK" "$APP/Licenses"
cp "$BIN" "$APP/PDFSimple"
cp Resources/iOS/Info.plist "$APP/Info.plist"
cp Resources/PrivacyInfo.xcprivacy "$APP/"
cp -R Resources/Fonts "$APP/Fonts"
cp -R Resources/Localization/*.lproj "$APP/"
cp -R Vendor/PDFium/licenses "$APP/Licenses/PDFium"
cp LICENSE "$APP/Licenses/PDF Simple.txt"
cp Vendor/PDFium/LICENSE "$APP/Licenses/pdfium-binaries.txt"
cp -R Vendor/QPDF/licenses "$APP/Licenses/QPDF"

# iOS solo admite bibliotecas dentro de un framework.
cp "Vendor/$SDK/PDFium/libpdfium.dylib" "$FRAMEWORK/PDFium"
PLATFORM=$([ $SDK = iphoneos ] && echo iPhoneOS || echo iPhoneSimulator)
plutil -create xml1 "$FRAMEWORK/Info.plist"
for pair in CFBundleIdentifier=local.pdfsimple.pdfium CFBundleExecutable=PDFium CFBundleName=PDFium CFBundlePackageType=FMWK \
  CFBundleInfoDictionaryVersion=6.0 CFBundleShortVersionString=1.0 CFBundleVersion=8230 MinimumOSVersion=17.0; do
  plutil -insert "${pair%%=*}" -string "${pair#*=}" "$FRAMEWORK/Info.plist"
done
# PDFium lleva su propia declaración: lee archivos, pero no las preferencias.
cp Resources/PrivacyInfo.xcprivacy "$FRAMEWORK/"
plutil -remove NSPrivacyAccessedAPITypes.0 "$FRAMEWORK/PrivacyInfo.xcprivacy"
for p in "$APP/Info.plist" "$FRAMEWORK/Info.plist"; do plutil -insert CFBundleSupportedPlatforms -json "[\"$PLATFORM\"]" "$p"; done

ICON="$(mktemp -d)"; trap 'rm -rf "$ICON"' EXIT
xcrun actool Resources/iOS/Assets.xcassets --compile "$APP" --platform $SDK --minimum-deployment-target 17.0 --target-device iphone --target-device ipad \
  --app-icon AppIcon --output-partial-info-plist "$ICON/icon.plist" >"$ICON/log" || { cat "$ICON/log" >&2; exit 1; }
/usr/libexec/PlistBuddy -c "Merge $ICON/icon.plist" "$APP/Info.plist"

EXE="$APP/PDFSimple"
# make-appstore.sh los guarda aparte, para leer los informes de cierres.
[ -z "${DSYM:-}" ] || xcrun dsymutil "$EXE" -o "$DSYM"
strip -S "$EXE"
# SwiftPM anota como SDK la versión mínima, y iOS usaría el diseño antiguo.
VERSION="$(xcrun --sdk $SDK --show-sdk-version)"
xcrun vtool -set-build-version $([ $SDK = iphoneos ] && echo ios || echo iossim) 17.0 "$VERSION" -replace -output "$EXE" "$EXE"
# Nada debe apuntar fuera del sistema o de la propia app.
if otool -L "$EXE" "$FRAMEWORK/PDFium" | grep '^	' | grep -vE '^	(/usr/lib/|/System/|@rpath/)'; then echo "Hay dependencias externas en la app." >&2; exit 1; fi
if grep -qaF "$ROOT" "$EXE"; then echo "El ejecutable contiene rutas de este Mac." >&2; exit 1; fi

if [ $SDK = iphonesimulator ]; then
  codesign --force --sign - "$FRAMEWORK"
  codesign --force --sign - "$APP"
elif [ -n "$PROFILE" ]; then
  security cms -D -i "$PROFILE" >"$ICON/perfil.plist"
  plutil -extract Entitlements xml1 -o "$ICON/permisos.plist" "$ICON/perfil.plist"
  # El identificador lo decide el perfil: «EQUIPO.identificador». Con un comodín se conserva el de la app.
  ID="$(/usr/libexec/PlistBuddy -c 'Print application-identifier' "$ICON/permisos.plist")"
  TEAM="${ID%%.*}"; ID="${ID#*.}"
  case "$ID" in *'*') ID="$(plutil -extract CFBundleIdentifier raw "$APP/Info.plist")"; plutil -replace application-identifier -string "$TEAM.$ID" "$ICON/permisos.plist" ;; esac
  plutil -replace CFBundleIdentifier -string "$ID" "$APP/Info.plist"
  cp "$PROFILE" "$APP/embedded.mobileprovision"
  IDENTITY="${IDENTIDAD:-Apple Development}"
  codesign --force --sign "$IDENTITY" "$FRAMEWORK"
  codesign --force --sign "$IDENTITY" --entitlements "$ICON/permisos.plist" "$APP"
else
  echo "Sin firmar: para instalarla en un iPhone o iPad hace falta un perfil de Apple." >&2
fi
echo "Creada: $ROOT/$APP"
