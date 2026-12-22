#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
ARCH_MODE="${ARCH_MODE:-host}"          # host | universal | arm64 | x86_64
APP_VERSION="${APP_VERSION:-}"          # optional override for CFBundleShortVersionString
BUILD_NUMBER="${BUILD_NUMBER:-}"        # optional override for CFBundleVersion
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Sabeeer.app"
APPEX_BUNDLE="$APP_BUNDLE/Contents/PlugIns/MacSaberFinderSync.appex"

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
else
  HOST_SLICES=()
  HELPER_SLICES=()
  for ARCH in "${APPEX_ARCHS[@]}"; do
    echo "   -> swift build for $ARCH"
    swift build -c "$CONFIG" --triple "${ARCH}-apple-macosx13.0"
    SLICE_DIR="$(swift build -c "$CONFIG" --triple "${ARCH}-apple-macosx13.0" --show-bin-path)"
    HOST_SLICES+=("$SLICE_DIR/Sabeeer")
    HELPER_SLICES+=("$SLICE_DIR/SabeeerBatteryHelper")
  done
  HOST_BIN="$MERGED_BIN_DIR/Sabeeer"
  HELPER_BIN="$MERGED_BIN_DIR/SabeeerBatteryHelper"
  if (( ${#APPEX_ARCHS[@]} == 1 )); then
    cp "${HOST_SLICES[1]}" "$HOST_BIN"
    cp "${HELPER_SLICES[1]}" "$HELPER_BIN"
  else
    lipo -create "${HOST_SLICES[@]}" -output "$HOST_BIN"
    lipo -create "${HELPER_SLICES[@]}" -output "$HELPER_BIN"
  fi
fi

echo "==> [2/4] Assembling Sabeeer.app bundle..."
rm -rf "$APP_BUNDLE" "$DIST_DIR/macSaber.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Helpers"
mkdir -p "$APP_BUNDLE/Contents/Resources"
mkdir -p "$APPEX_BUNDLE/Contents/MacOS"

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
fi
if [[ -n "$BUILD_NUMBER" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NUMBER" "$APPEX_BUNDLE/Contents/Info.plist"
fi

SIGN_EXTRA_ARGS=()
if [[ "$CODESIGN_IDENTITY" != "-" ]]; then
  SIGN_EXTRA_ARGS=(--options runtime --timestamp)
  rm -rf "$MERGED_BIN_DIR"

echo "==> [4/4] Code signing bundle (identity: $CODESIGN_IDENTITY)..."
else
  rm -rf "$MERGED_BIN_DIR"

echo "==> [4/4] Code signing bundle (ad-hoc)..."
fi

if [[ -f "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper" ]]; then
  codesign --force "${SIGN_EXTRA_ARGS[@]}" --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper"
fi
codesign --force "${SIGN_EXTRA_ARGS[@]}" --sign "$CODESIGN_IDENTITY" --entitlements "$ROOT_DIR/Resources/FinderSync.entitlements" "$APPEX_BUNDLE"
codesign --force "${SIGN_EXTRA_ARGS[@]}" --sign "$CODESIGN_IDENTITY" "$APP_BUNDLE"

echo ""
echo "✅ Build complete: $APP_BUNDLE"
echo "   Run: open \"$APP_BUNDLE\""
echo "   Or install to /Applications & enable Finder extension: ./scripts/install.sh"
