#!/bin/bash
# Compila qpdf y libjpeg-turbo desde el código fuente: estáticas, universales y para macOS 14.
# Necesita cmake (brew install cmake). Con «ios», para iPhone y iPad: dispositivo y simulador (necesita Xcode).
set -euo pipefail
QPDF=12.4.4
QPDF_SHA=a01a144904e591f075ffb9e9e559efb52996279badd88ac46d662d3bbc5e36ef
JPEG=3.2.2
JPEG_SHA=6d47c2b56790451c118a7a5d6a905c7a0f0ca51ba7adeaf5321f576d95ed385a
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/Vendor/QPDF"
command -v cmake >/dev/null || { echo "Falta cmake: brew install cmake" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
fetch() { # url sha archivo
  curl -fsSL -o "$TMP/$3" "$1"
  echo "$2  $TMP/$3" | shasum -a 256 -c -
  tar xzf "$TMP/$3" -C "$TMP"
}
fetch "https://github.com/qpdf/qpdf/releases/download/v$QPDF/qpdf-$QPDF.tar.gz" "$QPDF_SHA" qpdf.tgz
fetch "https://github.com/libjpeg-turbo/libjpeg-turbo/releases/download/$JPEG/libjpeg-turbo-$JPEG.tar.gz" "$JPEG_SHA" jpeg.tgz

JOBS=$(( ($(sysctl -n hw.ncpu) + 1) / 2 ))
if [ "${1:-}" = ios ]; then
  [ -d "$(xcode-select -p)/Platforms/iPhoneOS.platform" ] || export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
  BUILDS=(iphoneos iphonesimulator)
else BUILDS=(arm64 x86_64); fi
build_arch() {
  local arch=$1 w="$TMP/$1" SDK minimum=14.0 platform=()
  case "$1" in
    iphone*) arch=arm64; minimum=17.0; SDK="$(xcrun --sdk "$1" --show-sdk-path)"
      platform=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DWITH_TOOLS=OFF -DCMAKE_MACOSX_BUNDLE=OFF -DCMAKE_TRY_COMPILE_TARGET_TYPE=STATIC_LIBRARY) ;;
    *) SDK="$(xcrun --show-sdk-path)" ;;
  esac
  local common=(-DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="$arch" -DCMAKE_OSX_DEPLOYMENT_TARGET="$minimum" ${platform[@]+"${platform[@]}"}
    -DCMAKE_OSX_SYSROOT="$SDK" -DCMAKE_IGNORE_PREFIX_PATH="/opt/homebrew;/usr/local")
  # Sin SIMD: evita depender de nasm y la velocidad JPEG no es crítica aquí.
  cmake -S "$TMP/libjpeg-turbo-$JPEG" -B "$w/jpeg" "${common[@]}" -DCMAKE_INSTALL_PREFIX="$w/out" -DCMAKE_INSTALL_LIBDIR=lib \
    -DENABLE_SHARED=OFF -DWITH_SIMD=OFF -DWITH_TURBOJPEG=OFF
  cmake --build "$w/jpeg" -j "$JOBS"
  cmake --install "$w/jpeg"
  # Criptografía propia de qpdf: evita OpenSSL.
  cmake -S "$TMP/qpdf-$QPDF" -B "$w/qpdf" "${common[@]}" -DBUILD_SHARED_LIBS=OFF -DBUILD_STATIC_LIBS=ON \
    -DUSE_IMPLICIT_CRYPTO=OFF -DREQUIRE_CRYPTO_NATIVE=ON -DPKG_CONFIG_EXECUTABLE=/usr/bin/false \
    -DLIBJPEG_H_PATH="$w/out/include" -DLIBJPEG_LIB_PATH="$w/out/lib/libjpeg.a" \
    -DZLIB_H_PATH="$SDK/usr/include" -DZLIB_LIB_PATH="$SDK/usr/lib/libz.tbd"
  cmake --build "$w/qpdf" -j "$JOBS" --target libqpdf
}
pids=()
for a in "${BUILDS[@]}"; do build_arch $a >"$TMP/$a.log" 2>&1 & pids+=("$!:$a"); done
for p in "${pids[@]}"; do
  wait "${p%%:*}" || { echo "Falló la compilación para ${p##*:}:" >&2; tail -40 "$TMP/${p##*:}.log" >&2; exit 1; }
done

if [ "${1:-}" = ios ]; then
  for a in "${BUILDS[@]}"; do
    mkdir -p "$ROOT/Vendor/$a/QPDF"
    for l in qpdf jpeg; do cp "$(find "$TMP/$a" -name "lib$l.a" | head -1)" "$ROOT/Vendor/$a/QPDF/"; done
  done
  echo "qpdf $QPDF y libjpeg-turbo $JPEG para iOS listos."
  exit 0
fi

mkdir -p "$OUT/lib" "$OUT/include" "$OUT/licenses"
for l in qpdf jpeg; do
  a=$(find "$TMP/arm64" -name "lib$l.a" | head -1); x=$(find "$TMP/x86_64" -name "lib$l.a" | head -1)
  lipo -create "$a" "$x" -output "$OUT/lib/lib$l.a"
done
cp -R "$TMP/qpdf-$QPDF/include/qpdf" "$OUT/include/"
cp "$TMP"/arm64/out/include/j*.h "$OUT/include/"  # las usa CQPDF para volver a comprimir imágenes
cp "$TMP/qpdf-$QPDF/LICENSE.txt" "$OUT/licenses/qpdf.txt"
cp "$TMP/qpdf-$QPDF/NOTICE.md" "$OUT/licenses/qpdf-NOTICE.md"
cp "$TMP/libjpeg-turbo-$JPEG/LICENSE.md" "$OUT/licenses/libjpeg-turbo.md"
echo "qpdf $QPDF y libjpeg-turbo $JPEG listos en Vendor/QPDF."
