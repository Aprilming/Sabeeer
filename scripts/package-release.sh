#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ARCH_MODE="${ARCH_MODE:-universal}"
APP_VERSION="${APP_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/AppInfo.plist")}"
BUILD_NUMBER="${BUILD_NUMBER:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ROOT_DIR/Resources/AppInfo.plist")}"

DIST_DIR="$ROOT_DIR/dist"
APP_BUNDLE="$DIST_DIR/Sabeeer.app"
RELEASE_DIR="$DIST_DIR/release"
ASSET_PREFIX="Sabeeer-${APP_VERSION}-macOS-${ARCH_MODE}"
ZIP_PATH="$RELEASE_DIR/${ASSET_PREFIX}.zip"
DMG_PATH="$RELEASE_DIR/${ASSET_PREFIX}.dmg"

echo "==> Packaging Sabeeer v${APP_VERSION} (build ${BUILD_NUMBER}, arch=${ARCH_MODE})..."
ARCH_MODE="$ARCH_MODE" \
APP_VERSION="$APP_VERSION" \
BUILD_NUMBER="$BUILD_NUMBER" \
"$ROOT_DIR/scripts/build.sh" release

echo "==> Verifying binary architectures..."
lipo -info "$APP_BUNDLE/Contents/MacOS/Sabeeer"
if [[ -f "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper" ]]; then
  lipo -info "$APP_BUNDLE/Contents/Helpers/SabeeerBatteryHelper"
fi
if [[ -f "$APP_BUNDLE/Contents/Helpers/SabeeerLaunchpad.app/Contents/MacOS/SabeeerLaunchpadHelper" ]]; then
  lipo -info "$APP_BUNDLE/Contents/Helpers/SabeeerLaunchpad.app/Contents/MacOS/SabeeerLaunchpadHelper"
fi
lipo -info "$APP_BUNDLE/Contents/PlugIns/MacSaberFinderSync.appex/Contents/MacOS/MacSaberFinderSync"

mkdir -p "$RELEASE_DIR"
# Only clear this arch's artifacts so arm64 and x86_64 can accumulate in dist/release
rm -f "$ZIP_PATH" "$DMG_PATH" "$RELEASE_DIR/SHA256SUMS.txt"

echo "==> Creating ZIP archive: $ZIP_PATH"
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"

echo "==> Creating DMG image: $DMG_PATH"
DMG_STAGE="$(mktemp -d)"
trap 'rm -rf "$DMG_STAGE"' EXIT
ditto "$APP_BUNDLE" "$DMG_STAGE/Sabeeer.app"
ln -s /Applications "$DMG_STAGE/Applications"

DMG_CREATED=0
for ATTEMPT in 1 2 3; do
  if hdiutil create \
    -volname "Sabeeer ${APP_VERSION}" \
    -srcfolder "$DMG_STAGE" \
    -ov \
    -format UDZO \
    "$DMG_PATH"; then
    DMG_CREATED=1
    break
  fi
  echo "⚠️  hdiutil create failed (attempt $ATTEMPT/3), retrying in 2s..." >&2
  sleep 2
done
if (( DMG_CREATED == 0 )); then
  echo "❌ Failed to create DMG image after 3 attempts" >&2
  exit 1
fi

rm -rf "$DMG_STAGE"
trap - EXIT

echo "==> Generating SHA256SUMS.txt..."
(
  cd "$RELEASE_DIR"
  shasum -a 256 *.dmg *.zip > SHA256SUMS.txt
)

echo ""
echo "✅ Release artifacts ready in $RELEASE_DIR:"
ls -lh "$RELEASE_DIR"
cat "$RELEASE_DIR/SHA256SUMS.txt"
