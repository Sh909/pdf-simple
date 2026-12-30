#!/bin/bash
# Prepara los paquetes para la App Store en build/appstore. No sube nada.
#   scripts/make-appstore.sh mac [perfil.provisionprofile]    PDF Simple.pkg
#   scripts/make-appstore.sh ios [perfil.mobileprovision]     PDF Simple.ipa
# Con un perfil de distribución de la App Store, firma con «Apple Distribution» y «3rd Party Mac Developer Installer»
# (se cambian con IDENTIDAD e INSTALADOR). El identificador lo decide el perfil. Sin perfil hace un ensayo: comprueba todo,
# pero el resultado no se puede subir. Instrucciones completas: AppStore/GUIA.md.
set -euo pipefail
cd "$(dirname "$0")/.."
KIND="${1:-}"; PROFILE="${2:-}"
case "$KIND" in mac|ios) ;; *) sed -n '2,7s/^# \{0,1\}//p' "$0" >&2; exit 1 ;; esac
[ -z "$PROFILE" ] || [ -f "$PROFILE" ] || { echo "No existe el perfil: $PROFILE" >&2; exit 1; }
# La tienda exige compilar con Xcode, no con las Command Line Tools.
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
OUT="build/appstore/$KIND"; TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
rm -rf "$OUT"; mkdir -p "$OUT"
export DSYM="$PWD/$OUT/PDFSimple.dSYM"
BUDDY=/usr/libexec/PlistBuddy

if [ "$KIND" = mac ]; then
  # make-app.sh escribe en build/: se conserva la app que hubiera.
  KEEP="$TMP/anterior.app"; [ ! -d "build/PDF Simple.app" ] || mv "build/PDF Simple.app" "$KEEP"
  restore() { [ ! -d "$KEEP" ] || { rm -rf "build/PDF Simple.app"; mv "$KEEP" "build/PDF Simple.app"; }; rm -rf "$TMP"; }
  trap restore EXIT
  SDK=macosx; BUILD_PATH=.build/appstore scripts/make-app.sh
  mv "build/PDF Simple.app" "$OUT/"
  APP="$OUT/PDF Simple.app"; INFO="$APP/Contents/Info.plist"; EMBEDDED="$APP/Contents/embedded.provisionprofile"
  EXE="$APP/Contents/MacOS/PDFSimple"; LIBRARY="$APP/Contents/Frameworks/libpdfium.dylib"; ID_KEY=com.apple.application-identifier
  cp Resources/AppStore.entitlements "$TMP/permisos.plist"
else
  SDK=iphoneos; scripts/make-ios-app.sh dispositivo
  mv "build/ios/iphoneos/PDF Simple.app" "$OUT/"
  APP="$OUT/PDF Simple.app"; INFO="$APP/Info.plist"; EMBEDDED="$APP/embedded.mobileprovision"
  EXE="$APP/PDFSimple"; LIBRARY="$APP/Frameworks/PDFium.framework"; ID_KEY=application-identifier
  plutil -create xml1 "$TMP/permisos.plist"
fi

# SwiftPM anota como SDK la versión mínima, y macOS usaría el diseño antiguo. En iOS ya lo corrige make-ios-app.sh.
if [ "$KIND" = mac ]; then
  for arch in x86_64 arm64; do
    lipo "$EXE" -thin $arch -output "$TMP/$arch"
    codesign --remove-signature "$TMP/$arch"
    xcrun vtool -set-build-version macos 14.0 "$(xcrun --sdk macosx --show-sdk-version)" -replace -output "$TMP/$arch" "$TMP/$arch"
  done
  lipo -create "$TMP/x86_64" "$TMP/arm64" -output "$EXE"
fi

# Con qué se ha compilado: lo escribe Xcode, y la tienda lo comprueba.
VERSION="$(xcrun --sdk $SDK --show-sdk-version)"; SDK_BUILD="$(xcrun --sdk $SDK --show-sdk-build-version)"
XCODE="$(xcodebuild -version)"; NUMBER="$(sed -n 's/^Xcode //p' <<<"$XCODE")"; IFS=. read -r a b c <<<"$NUMBER"
stamp() {
  local pair
  for pair in "BuildMachineOSBuild=$(sw_vers -buildVersion)" DTCompiler=com.apple.compilers.llvm.clang.1_0 "DTPlatformBuild=$SDK_BUILD" "DTPlatformName=$SDK" \
    "DTPlatformVersion=$VERSION" "DTSDKBuild=$SDK_BUILD" "DTSDKName=$SDK$VERSION" "DTXcode=$(printf '%02d%d%d' "$a" "${b:-0}" "${c:-0}")" "DTXcodeBuild=$(sed -n 's/^Build version //p' <<<"$XCODE")"; do
    plutil -replace "${pair%%=*}" -string "${pair#*=}" "$1"
  done
}
stamp "$INFO"
[ "$KIND" = mac ] || stamp "$LIBRARY/Info.plist"

if [ -n "$PROFILE" ]; then
  security cms -D -i "$PROFILE" >"$TMP/perfil.plist"
  FULL="$($BUDDY -c "Print Entitlements:$ID_KEY" "$TMP/perfil.plist")"; TEAM="${FULL%%.*}"; ID="${FULL#*.}"
  case "$ID" in *'*'*) echo "El perfil usa un identificador comodín: la App Store pide uno exacto." >&2; exit 1 ;; esac
  if $BUDDY -c 'Print ProvisionedDevices' "$TMP/perfil.plist" >/dev/null 2>&1; then echo "El perfil es de desarrollo o ad hoc, no de la App Store." >&2; exit 1; fi
  $BUDDY -c "Add :$ID_KEY string $FULL" -c "Add :com.apple.developer.team-identifier string $TEAM" "$TMP/permisos.plist"
  if [ "$KIND" = ios ]; then
    $BUDDY -c 'Add :get-task-allow bool false' "$TMP/permisos.plist"
    # Para poder usarla también en TestFlight.
    if [ "$($BUDDY -c 'Print Entitlements:beta-reports-active' "$TMP/perfil.plist" 2>/dev/null)" = true ]; then $BUDDY -c 'Add :beta-reports-active bool true' "$TMP/permisos.plist"; fi
  fi
  cp "$PROFILE" "$EMBEDDED"
  SIGN="${IDENTIDAD:-Apple Distribution}"; STAMP=--timestamp
else
  ID="$(plutil -extract CFBundleIdentifier raw "$INFO")"; SIGN=-; STAMP=--timestamp=none
fi
plutil -replace CFBundleIdentifier -string "$ID" "$INFO"
[ "$KIND" = mac ] || plutil -replace CFBundleIdentifier -string "$ID.pdfium" "$LIBRARY/Info.plist"

# La tienda rechaza los archivos marcados como descargados.
xattr -cr "$APP"
codesign --force --sign "$SIGN" $STAMP "$LIBRARY"
codesign --force --sign "$SIGN" $STAMP --entitlements "$TMP/permisos.plist" "$APP"

# Comprobaciones: mejor aquí que en el correo de rechazo.
fail() { echo "Falla: $1" >&2; exit 1; }
codesign --verify --deep --strict "$APP" || fail "la firma"
for key in CFBundleIdentifier CFBundleShortVersionString CFBundleVersion CFBundleInfoDictionaryVersion DTXcode DTSDKName; do plutil -extract "$key" raw "$INFO" >/dev/null || fail "falta $key"; done
[ -z "$(xattr -lr "$APP" | grep quarantine || true)" ] || fail "hay archivos en cuarentena"
[ -n "$(find "$APP" -name PrivacyInfo.xcprivacy)" ] || fail "falta el manifiesto de privacidad"
if [ "$KIND" = mac ]; then
  codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -extract 'com\.apple\.security\.app-sandbox' raw - | grep -q true || fail "la app no está en el sandbox"
  [ "$(lipo -archs "$EXE")" = "x86_64 arm64" ] || fail "faltan arquitecturas"
  iconutil -c iconset "$APP/Contents/Resources/AppIcon.icns" -o "$TMP/icono.iconset" && [ -f "$TMP/icono.iconset/icon_512x512@2x.png" ] || fail "falta el icono de 1024 píxeles"
else
  [ -f "$APP/Assets.car" ] || fail "faltan los iconos"
fi

if [ "$KIND" = mac ]; then
  RESULT="$OUT/PDF Simple.pkg"
  if [ -n "$PROFILE" ]; then productbuild --component "$APP" /Applications --sign "${INSTALADOR:-3rd Party Mac Developer Installer}" "$RESULT"
  else productbuild --component "$APP" /Applications "$RESULT"; fi
else
  RESULT="$OUT/PDF Simple.ipa"
  mkdir "$TMP/Payload"; cp -R "$APP" "$TMP/Payload/"
  (cd "$TMP" && ditto -c -k --norsrc --keepParent Payload app.ipa); mv "$TMP/app.ipa" "$RESULT"
fi
echo "Creado: $RESULT ($ID, $(plutil -extract CFBundleShortVersionString raw "$INFO") ($(plutil -extract CFBundleVersion raw "$INFO")))"
[ -n "$PROFILE" ] || echo "Es un ensayo sin firma de distribución: no se puede subir." >&2
