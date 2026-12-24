#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
ARCH_MODE="${ARCH_MODE:-host}"          # host | universal | arm64 | x86_64
APP_VERSION="${APP_VERSION:-}"          # optional override for CFBundleShortVersionString
BUILD_NUMBER="${BUILD_NUMBER:-}"        # optional override for CFBundleVersion
LOCAL_SIGN_IDENTITY="Sabeeer Local Sign"
LOCAL_SIGN_P12="$ROOT_DIR/Resources/Signing/SabeeerLocalSign.p12"
LOCAL_SIGN_P12_PASSWORD="sabeeer"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-$LOCAL_SIGN_IDENTITY}"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Sabeeer.app"
APPEX_BUNDLE="$APP_BUNDLE/Contents/PlugIns/MacSaberFinderSync.appex"
LAUNCHPAD_HELPER_APP="$APP_BUNDLE/Contents/Helpers/SabeeerLaunchpad.app"

# Per-arch builds use --triple (no xcbuild needed, works with Command Line Tools only)
APPEX_ARCHS=()

case "$ARCH_MODE" in
  host)
    APPEX_ARCHS=("$(uname -m)")
    ;;
  universal)
    APPEX_ARCHS=(arm64 x86_64)
    ;;
  arm64|x86_64)
    APPEX_ARCHS=("$ARCH_MODE")
    ;;
  *)
    echo "❌ Unsupported ARCH_MODE: $ARCH_MODE (expected: host | universal | arm64 | x86_64)" >&2
    exit 1
    ;;
esac

echo "==> [1/4] Building Sabeeer Host App ($CONFIG, arch=$ARCH_MODE)..."
cd "$ROOT_DIR"
MERGED_BIN_DIR="$(mktemp -d)"
if [[ "$ARCH_MODE" == "host" ]]; then
  swift build -c "$CONFIG"
  BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
  HOST_BIN="$BIN_DIR/Sabeeer"
  HELPER_BIN="$BIN_DIR/SabeeerBatteryHelper"
  LAUNCHPAD_HELPER_BIN="$BIN_DIR/SabeeerLaunchpadHelper"
else
  HOST_SLICES=()
  HELPER_SLICES=()
  LAUNCHPAD_HELPER_SLICES=()
  for ARCH in "${APPEX_ARCHS[@]}"; do
    echo "   -> swift build for $ARCH"
    swift build -c "$CONFIG" --triple "${ARCH}-apple-macosx13.0"
    SLICE_DIR="$(swift build -c "$CONFIG" --triple "${ARCH}-apple-macosx13.0" --show-bin-path)"
    HOST_SLICES+=("$SLICE_DIR/Sabeeer")
    HELPER_SLICES+=("$SLICE_DIR/SabeeerBatteryHelper")
    LAUNCHPAD_HELPER_SLICES+=("$SLICE_DIR/SabeeerLaunchpadHelper")
  done
  HOST_BIN="$MERGED_BIN_DIR/Sabeeer"
  HELPER_BIN="$MERGED_BIN_DIR/SabeeerBatteryHelper"
  LAUNCHPAD_HELPER_BIN="$MERGED_BIN_DIR/SabeeerLaunchpadHelper"
  if (( ${#APPEX_ARCHS[@]} == 1 )); then
    cp "${HOST_SLICES[1]}" "$HOST_BIN"
    cp "${HELPER_SLICES[1]}" "$HELPER_BIN"
    cp "${LAUNCHPAD_HELPER_SLICES[1]}" "$LAUNCHPAD_HELPER_BIN"
  else
    lipo -create "${HOST_SLICES[@]}" -output "$HOST_BIN"
    lipo -create "${HELPER_SLICES[@]}" -output "$HELPER_BIN"
    lipo -create "${LAUNCHPAD_HELPER_SLICES[@]}" -output "$LAUNCHPAD_HELPER_BIN"
  fi
fi

echo "==> [2/4] Assembling Sabeeer.app bundle..."
rm -rf "$APP_BUNDLE" "$DIST_DIR/macSaber.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Helpers"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APPEX_BUNDLE/Contents/MacOS"
mkdir -p "$LAUNCHPAD_HELPER_APP/Contents/MacOS"
mkdir -p "$LAUNCHPAD_HELPER_APP/Contents/Resources"

cp "$HOST_BIN" "$APP_BUNDLE/Contents/MacOS/Sabeeer"
if [[ -f "$HELPER_BIN" ]]; then
  cp "$HELPER_BIN" "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper"
  chmod +x "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper"
fi
cp "$ROOT_DIR/Resources/AppInfo.plist" "$APP_BUNDLE/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/AppIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
echo -n "APPL????" > "$APP_BUNDLE/Contents/PkgInfo"

if [[ ! -f "$LAUNCHPAD_HELPER_BIN" ]]; then
  echo "❌ Missing SabeeerLaunchpadHelper binary: $LAUNCHPAD_HELPER_BIN" >&2
  exit 1
fi
cp "$LAUNCHPAD_HELPER_BIN" "$LAUNCHPAD_HELPER_APP/Contents/MacOS/SabeeerLaunchpadHelper"
chmod +x "$LAUNCHPAD_HELPER_APP/Contents/MacOS/SabeeerLaunchpadHelper"
cp "$ROOT_DIR/Resources/LaunchpadHelperInfo.plist" "$LAUNCHPAD_HELPER_APP/Contents/Info.plist"
if [[ -f "$ROOT_DIR/Resources/LaunchpadIcon.icns" ]]; then
  cp "$ROOT_DIR/Resources/LaunchpadIcon.icns" "$LAUNCHPAD_HELPER_APP/Contents/Resources/LaunchpadIcon.icns"
fi
echo -n "APPL????" > "$LAUNCHPAD_HELPER_APP/Contents/PkgInfo"

echo "==> [3/4] Compiling MacSaberFinderSync.appex (${APPEX_ARCHS[*]})..."
SDK_PATH="$(xcrun --show-sdk-path)"
SWIFT_OPT_FLAGS=("-O")
if [[ "$CONFIG" == "debug" ]]; then
  SWIFT_OPT_FLAGS=("-Onone" "-g")
fi

APPEX_OUT="$APPEX_BUNDLE/Contents/MacOS/MacSaberFinderSync"
if (( ${#APPEX_ARCHS[@]} == 1 )); then
  swiftc \
    "${SWIFT_OPT_FLAGS[@]}" \
    -sdk "$SDK_PATH" \
    -target "${APPEX_ARCHS[1]}-apple-macosx13.0" \
    -parse-as-library \
    -application-extension \
    -framework Cocoa \
    -framework FinderSync \
    -Xlinker -e -Xlinker _NSExtensionMain \
    "$ROOT_DIR/Sources/MacSaberShared/"*.swift \
    "$ROOT_DIR/Sources/MacSaberFinderSync/FinderSync.swift" \
    -o "$APPEX_OUT"
else
  TMP_APPEX_DIR="$(mktemp -d)"
  trap 'rm -rf "$TMP_APPEX_DIR"' EXIT
  SLICE_BINS=()
  for ARCH in "${APPEX_ARCHS[@]}"; do
    SLICE_BIN="$TMP_APPEX_DIR/MacSaberFinderSync-${ARCH}"
    swiftc \
      "${SWIFT_OPT_FLAGS[@]}" \
      -sdk "$SDK_PATH" \
      -target "${ARCH}-apple-macosx13.0" \
      -parse-as-library \
      -application-extension \
      -framework Cocoa \
      -framework FinderSync \
      -Xlinker -e -Xlinker _NSExtensionMain \
      "$ROOT_DIR/Sources/MacSaberShared/"*.swift \
      "$ROOT_DIR/Sources/MacSaberFinderSync/FinderSync.swift" \
      -o "$SLICE_BIN"
    SLICE_BINS+=("$SLICE_BIN")
  done
  lipo -create "${SLICE_BINS[@]}" -output "$APPEX_OUT"
  rm -rf "$TMP_APPEX_DIR"
  trap - EXIT
fi

cp "$ROOT_DIR/Resources/FinderSyncInfo.plist" "$APPEX_BUNDLE/Contents/Info.plist"

if [[ -n "$APP_VERSION" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APP_BUNDLE/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$APPEX_BUNDLE/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$LAUNCHPAD_HELPER_APP/Contents/Info.plist"
fi
if [[ -n "$BUILD_NUMBER" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APPEX_BUNDLE/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$LAUNCHPAD_HELPER_APP/Contents/Info.plist"
fi

SIGN_EXTRA_ARGS=()
SIGN_KEYCHAIN_ARGS=()
SIGN_TARGET_IDENTITY="$CODESIGN_IDENTITY"
SIGN_KEYCHAIN_DIR=""
SIGN_KEYCHAIN=""
ORIG_KEYCHAINS=()

cleanup_signing_keychain() {
  if (( ${#ORIG_KEYCHAINS[@]} > 0 )); then
    security list-keychains -d user -s "${ORIG_KEYCHAINS[@]}" >/dev/null 2>&1 || true
  fi
  if [[ -n "$SIGN_KEYCHAIN_DIR" && -d "$SIGN_KEYCHAIN_DIR" ]]; then
    rm -rf "$SIGN_KEYCHAIN_DIR"
  fi
}
trap cleanup_signing_keychain EXIT

rm -rf "$MERGED_BIN_DIR"

if [[ "$CODESIGN_IDENTITY" == "$LOCAL_SIGN_IDENTITY" ]]; then
  if [[ ! -f "$LOCAL_SIGN_P12" ]]; then
    echo "❌ Missing bundled signing certificate: $LOCAL_SIGN_P12" >&2
    exit 1
  fi
  while IFS= read -r kc; do
    [[ -n "$kc" ]] && ORIG_KEYCHAINS+=("$kc")
  done < <(security list-keychains -d user | sed -E 's/^[[:space:]]*"//; s/"[[:space:]]*$//')

  SIGN_KEYCHAIN_DIR="$(mktemp -d)"
  SIGN_KEYCHAIN="$SIGN_KEYCHAIN_DIR/SabeeerSigning.keychain-db"
  security create-keychain -p "$LOCAL_SIGN_P12_PASSWORD" "$SIGN_KEYCHAIN"
  security set-keychain-settings -lut 21600 "$SIGN_KEYCHAIN"
  security unlock-keychain -p "$LOCAL_SIGN_P12_PASSWORD" "$SIGN_KEYCHAIN"
  security import "$LOCAL_SIGN_P12" -k "$SIGN_KEYCHAIN" -P "$LOCAL_SIGN_P12_PASSWORD" -A -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$LOCAL_SIGN_P12_PASSWORD" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true
  security list-keychains -d user -s "$SIGN_KEYCHAIN" "${ORIG_KEYCHAINS[@]}"

  SIGN_CERT_HASH="$(security find-certificate -a -c "$LOCAL_SIGN_IDENTITY" -Z "$SIGN_KEYCHAIN" | awk '/SHA-1 hash:/ {print $3; exit}')"
  if [[ -z "$SIGN_CERT_HASH" ]]; then
    echo "❌ Failed to locate signing certificate '$LOCAL_SIGN_IDENTITY' in temporary keychain" >&2
    exit 1
  fi
  SIGN_TARGET_IDENTITY="$SIGN_CERT_HASH"
  SIGN_KEYCHAIN_ARGS=(--keychain "$SIGN_KEYCHAIN")
  echo "==> [4/4] Code signing bundle (self-signed identity: $CODESIGN_IDENTITY [$SIGN_CERT_HASH])..."
elif [[ "$CODESIGN_IDENTITY" != "-" ]]; then
  SIGN_EXTRA_ARGS=(--options runtime --timestamp)
  echo "==> [4/4] Code signing bundle (identity: $CODESIGN_IDENTITY)..."
else
  echo "==> [4/4] Code signing bundle (ad-hoc)..."
fi

if [[ -f "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper" ]]; then
  codesign --force "${SIGN_EXTRA_ARGS[@]}" "${SIGN_KEYCHAIN_ARGS[@]}" --sign "$SIGN_TARGET_IDENTITY" "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper"
fi
# Sign embedded Launchpad helper app from the inside out before signing the host bundle.
if [[ -d "$LAUNCHPAD_HELPER_APP" ]]; then
  codesign --force "${SIGN_EXTRA_ARGS[@]}" "${SIGN_KEYCHAIN_ARGS[@]}" --sign "$SIGN_TARGET_IDENTITY" "$LAUNCHPAD_HELPER_APP"
fi
codesign --force "${SIGN_EXTRA_ARGS[@]}" "${SIGN_KEYCHAIN_ARGS[@]}" --sign "$SIGN_TARGET_IDENTITY" --entitlements "$ROOT_DIR/Resources/FinderSync.entitlements" "$APPEX_BUNDLE"
codesign --force "${SIGN_EXTRA_ARGS[@]}" "${SIGN_KEYCHAIN_ARGS[@]}" --sign "$SIGN_TARGET_IDENTITY" "$APP_BUNDLE"

echo ""
echo "✅ Build complete: $APP_BUNDLE"
echo "   Run: open \"$APP_BUNDLE\""
echo "   Or install to /Applications & enable Finder extension: ./scripts/install.sh"
