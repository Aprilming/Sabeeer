#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT_DIR/scripts/build.sh" release

TARGET_APP="/Applications/Sabeeer.app"
OLD_APP="/Applications/macSaber.app"
echo "==> Installing to $TARGET_APP..."
pkill -x Sabeeer 2>/dev/null || true
pkill -x macSaber 2>/dev/null || true
pkill -f MacSaberFinderSync 2>/dev/null || true
sleep 0.4

# Migrate existing user data from macSaber -> Sabeeer if needed
OLD_SUPPORT="$HOME/Library/Application Support/macSaber"
NEW_SUPPORT="$HOME/Library/Application Support/Sabeeer"
if [[ -d "$OLD_SUPPORT" && ! -d "$NEW_SUPPORT" ]]; then
  echo "==> Migrating settings from macSaber to Sabeeer..."
  cp -R "$OLD_SUPPORT" "$NEW_SUPPORT"
fi

# Clean up old macSaber.app & Finder extension registration if present
if [[ -d "$OLD_APP" ]]; then
  pluginkit -r "$OLD_APP/Contents/PlugIns/MacSaberFinderSync.appex" 2>/dev/null || true
  rm -rf "$OLD_APP"
fi

rm -rf "$TARGET_APP"
cp -R "$ROOT_DIR/dist/Sabeeer.app" "$TARGET_APP"

echo "==> Registering App & Finder Sync Extension..."
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$TARGET_APP" || true
pluginkit -a "$TARGET_APP/Contents/PlugIns/MacSaberFinderSync.appex" || true
pluginkit -e use -i com.ming.sabeeer.findersync || true

echo "==> Launching Sabeeer..."
open "$TARGET_APP"

echo ""
echo "✅ Installed & launched $TARGET_APP"
echo "   Tip: If the right-click menu doesn't appear immediately, run 'killall Finder' or check:"
echo "   系统设置 → 通用 → 登录项与扩展 → Finder 扩展 → 勾选 Sabeeer 超级右键"
