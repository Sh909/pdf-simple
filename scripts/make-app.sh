#!/bin/bash
# Genera "build/PDF Simple.app" (Apple Silicon e Intel) con firma local.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[ -f Vendor/PDFium/libpdfium.dylib ] || scripts/fetch-pdfium.sh
[ -f Vendor/QPDF/lib/libqpdf.a ] && [ -f Vendor/QPDF/include/jpeglib.h ] || scripts/build-qpdf.sh

FLAGS=(--scratch-path "${BUILD_PATH:-.build/app}" -c release --product PDFSimple --arch arm64 --arch x86_64)
swift build "${FLAGS[@]}"
BIN="$(swift build "${FLAGS[@]}" --show-bin-path)/PDFSimple"

APP="build/PDF Simple.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources/Licenses"
cp "$BIN" "$APP/Contents/MacOS/PDFSimple"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp Resources/PrivacyInfo.xcprivacy "$APP/Contents/Resources/"
cp -R Resources/Fonts "$APP/Contents/Resources/Fonts"
cp -R Resources/Localization/*.lproj "$APP/Contents/Resources/"
cp Vendor/PDFium/libpdfium.dylib "$APP/Contents/Frameworks/"
cp -R Vendor/PDFium/licenses "$APP/Contents/Resources/Licenses/PDFium"
cp LICENSE "$APP/Contents/Resources/Licenses/PDF Simple.txt"
cp Vendor/PDFium/LICENSE "$APP/Contents/Resources/Licenses/pdfium-binaries.txt"
cp -R Vendor/QPDF/licenses "$APP/Contents/Resources/Licenses/QPDF"

EXE="$APP/Contents/MacOS/PDFSimple"
# Fuera las rutas de este Mac (Vendor, Command Line Tools); solo queda la de la app.
otool -l "$EXE" | sed -nE 's/^ +path (.*) \(offset.*/\1/p' | sort -u | while IFS= read -r r; do
  case "$r" in /usr/lib/*|@*) ;; *) install_name_tool -delete_rpath "$r" "$EXE" ;; esac
done
# make-appstore.sh los guarda aparte, para leer los informes de cierres.
[ -z "${DSYM:-}" ] || dsymutil "$EXE" -o "$DSYM"
# Los datos de depuración llevan las rutas de este Mac.
strip -S "$EXE"
install_name_tool -add_rpath @executable_path/../Frameworks "$EXE"
# Nada debe apuntar fuera del sistema o de la propia app.
if otool -L "$EXE" "$APP/Contents/Frameworks/libpdfium.dylib" | grep '^	' | grep -vE '^	(/usr/lib/|/System/|@rpath/)'; then
  echo "Hay dependencias externas en la app." >&2; exit 1
fi
codesign --force --sign - "$APP/Contents/Frameworks/libpdfium.dylib"
codesign --force --sign - "$APP"
codesign --verify --deep --strict "$APP"
if grep -qaF "$ROOT" "$EXE"; then echo "El ejecutable contiene rutas de este Mac." >&2; exit 1; fi
echo "Creada: $ROOT/$APP"
