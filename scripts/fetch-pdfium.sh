#!/bin/bash
# Descarga la versión fijada de PDFium y comprueba su SHA-256.
set -euo pipefail
VERSION="chromium/8230"
SHA256="e22a14f8bc8e4f735d1884f003d080da5bb61a1af7d23b6a899f9951a6a8dec0"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
curl -fsSL -o "$TMP/pdfium.tgz" \
  "https://github.com/bblanchon/pdfium-binaries/releases/download/${VERSION/\//%2F}/pdfium-mac-univ.tgz"
echo "$SHA256  $TMP/pdfium.tgz" | shasum -a 256 -c -
mkdir "$TMP/out"
tar xzf "$TMP/pdfium.tgz" -C "$TMP/out"
mkdir -p "$ROOT/Vendor/PDFium" "$ROOT/Sources/CPDFium/include"
cp "$TMP/out/lib/libpdfium.dylib" "$TMP/out/LICENSE" "$TMP/out/VERSION" "$ROOT/Vendor/PDFium/"
cp -R "$TMP/out/licenses" "$ROOT/Vendor/PDFium/"
cp "$TMP/out/include/"*.h "$ROOT/Sources/CPDFium/include/"
echo "PDFium $VERSION listo."
