#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG="${1:-release}"
DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Sabeeer.app"
APPEX_BUNDLE="$APP_BUNDLE/Contents/PlugIns/MacSaberFinderSync.appex"

echo "==> [1/4] Building Sabeeer Host App ($CONFIG)..."
cd "$ROOT_DIR"
swift build -c "$CONFIG"
BIN_DIR="$(swift build -c "$CONFIG" --show-bin-path)"
HOST_BIN="$BIN_DIR/Sabeeer"
HELPER_BIN="$BIN_DIR/SabeeerBatteryHelper"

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

echo "==> [3/4] Compiling MacSaberFinderSync.appex..."
SDK_PATH="$(xcrun --show-sdk-path)"
ARCH="$(uname -m)"
SWIFT_OPT_FLAGS="-O"
if [[ "$CONFIG" == "debug" ]]; then
  SWIFT_OPT_FLAGS="-Onone -g"
fi

swiftc \
  ${=SWIFT_OPT_FLAGS} \
  -sdk "$SDK_PATH" \
  -target "${ARCH}-apple-macosx13.0" \
  -parse-as-library \
  -application-extension \
  -framework Cocoa \
  -framework FinderSync \
  -Xlinker -e -Xlinker _NSExtensionMain \
  "$ROOT_DIR/Sources/MacSaberShared/"*.swift \
  "$ROOT_DIR/Sources/MacSaberFinderSync/FinderSync.swift" \
  -o "$APPEX_BUNDLE/Contents/MacOS/MacSaberFinderSync"

cp "$ROOT_DIR/Resources/FinderSyncInfo.plist" "$APPEX_BUNDLE/Contents/Info.plist"

echo "==> [4/4] Code signing bundle (ad-hoc)..."
if [[ -f "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper" ]]; then
  codesign --force --sign - "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper"
fi
codesign --force --sign - --entitlements "$ROOT_DIR/Resources/FinderSync.entitlements" "$APPEX_BUNDLE"
codesign --force --sign - "$APP_BUNDLE"

echo ""
echo "✅ Build complete: $APP_BUNDLE"
echo "   Run: open \"$APP_BUNDLE\""
echo "   Or install to /Applications & enable Finder extension: ./scripts/install.sh"
