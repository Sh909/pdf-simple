#!/bin/bash
# Descarga PDFium para iPhone y iPad (dispositivo y simulador), la misma versión que en el Mac, y comprueba su SHA-256.
set -euo pipefail
VERSION="chromium/8230"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fetch() { # paquete sha carpeta
  curl -fsSL -o "$TMP/$1.tgz" "https://github.com/bblanchon/pdfium-binaries/releases/download/${VERSION/\//%2F}/$1.tgz"
  echo "$2  $TMP/$1.tgz" | shasum -a 256 -c -
  mkdir "$TMP/$1" && tar xzf "$TMP/$1.tgz" -C "$TMP/$1"
  mkdir -p "$ROOT/Vendor/$3/PDFium"
  cp "$TMP/$1/lib/libpdfium.dylib" "$ROOT/Vendor/$3/PDFium/"
  # En iOS las bibliotecas van dentro de un framework.
  install_name_tool -id @rpath/PDFium.framework/PDFium "$ROOT/Vendor/$3/PDFium/libpdfium.dylib" 2>/dev/null
}
fetch pdfium-ios-device-arm64 bedd4089567886416f432636da4f1e87e12e9e03667e0ac3713cb0d2a8bc21e5 iphoneos
fetch pdfium-ios-simulator-arm64 da5cd250258a373d9d8330da0506a659cae1d3be0b8e797a93b3c86dc37a21b2 iphonesimulator
echo "PDFium $VERSION para iOS listo."
