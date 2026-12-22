#!/bin/zsh
set -euo pipefail

# 本地构建（arm64 / x86_64 分开打包）并自动上传到 GitHub Release
#
# 用法：
#   ./scripts/release-local.sh                     # 读取 AppInfo.plist 版本，构建两个架构并发布
#   ./scripts/release-local.sh --version 1.0.1     # 指定版本号（会创建并推送 v1.0.1 tag）
#   ./scripts/release-local.sh --arch arm64        # 只构建/发布单个架构（arm64 | x86_64 | all）
#   ./scripts/release-local.sh --dry-run           # 只构建、打包，不创建 tag、不上传
#
# 上传方式（按顺序自动选择）：
#   1. 已安装并登录的 gh CLI（brew install gh && gh auth login）
#   2. 环境变量 GITHUB_TOKEN / GH_TOKEN（需要有 repo 写权限）

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

VERSION_ARG=""
ARCH_ARG="all"
DRY_RUN="false"

while (( $# > 0 )); do
  case "$1" in
    --version|-v)
      VERSION_ARG="${2:-}"
      shift 2
      ;;
    --arch|-a)
      ARCH_ARG="${2:-}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN="true"
      shift
      ;;
    -h|--help)
      sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "❌ 未知参数: $1（使用 --help 查看用法）" >&2
      exit 1
      ;;
  esac
done

case "$ARCH_ARG" in
  all) ARCHS=(arm64 x86_64) ;;
  arm64|x86_64) ARCHS=("$ARCH_ARG") ;;
  *)
    echo "❌ 不支持的架构: $ARCH_ARG（可选: all | arm64 | x86_64）" >&2
    exit 1
    ;;
esac

APP_VERSION="${VERSION_ARG:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/AppInfo.plist")}"
APP_VERSION="${APP_VERSION#v}"
TAG_NAME="v${APP_VERSION}"
BUILD_NUMBER="${BUILD_NUMBER:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$ROOT_DIR/Resources/AppInfo.plist")}"

IS_PRERELEASE="false"
if [[ "$APP_VERSION" == *-* ]]; then
  IS_PRERELEASE="true"
fi

RELEASE_DIR="$ROOT_DIR/dist/release"

echo "==> Release: tag=${TAG_NAME}, version=${APP_VERSION}, build=${BUILD_NUMBER}, archs=${ARCHS[*]}, prerelease=${IS_PRERELEASE}"

if [[ -n "$(git -C "$ROOT_DIR" status --porcelain)" ]]; then
  echo "⚠️  工作区有未提交的改动：构建产物会包含这些改动，但 tag 会指向当前 HEAD 提交。"
  echo "   建议先提交改动再发布。"
fi

# 清空旧的 release 产物，避免不同版本/架构混杂
rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"

for ARCH in "${ARCHS[@]}"; do
  echo ""
  echo "==> Building ${ARCH}..."
  ARCH_MODE="$ARCH" \
  APP_VERSION="$APP_VERSION" \
  BUILD_NUMBER="$BUILD_NUMBER" \
  "$ROOT_DIR/scripts/package-release.sh"
done

if [[ "$DRY_RUN" == "true" ]]; then
  echo ""
  echo "✅ Dry run 完成，产物在 $RELEASE_DIR（未创建 tag，未上传）"
  ls -lh "$RELEASE_DIR"
  exit 0
fi

# ---------- 解析仓库 ----------
REPO_SLUG="$(git -C "$ROOT_DIR" remote get-url origin | sed -E 's#(git@|https://)github\.com[:/]##; s#\.git$##')"
HEAD_SHA="$(git -C "$ROOT_DIR" rev-parse HEAD)"
CHECKSUMS="$(cat "$RELEASE_DIR/SHA256SUMS.txt")"

# ---------- 生成 Release Notes ----------
NOTES_FILE="$(mktemp)"
trap 'rm -f "$NOTES_FILE"' EXIT
cat > "$NOTES_FILE" <<EOF
## Sabeeer ${TAG_NAME}

- **系统要求**：macOS 13.0 (Ventura) 及以上
- **架构支持**（按机器芯片选择对应安装包）：
  - \`arm64\`：Apple Silicon（M1 / M2 / M3 / M4 等）
  - \`x86_64\`：Intel 芯片
- **安装方式**：下载对应架构的 \`.dmg\` 拖动 \`Sabeeer.app\` 到 \`Applications\`，或解压 \`.zip\` 后移入 \`/Applications\`。
- **查看本机架构**：终端执行 \`uname -m\`（\`arm64\` 或 \`x86_64\`）。

> **首次打开提示**：当前发布包使用项目内置自签名证书签名（更新后可保留系统权限），如 macOS 提示"已损坏"或"无法验证开发者"，请在终端执行以下命令后即可正常打开：
> \`\`\`zsh
> xattr -cr /Applications/Sabeeer.app
> \`\`\`

### SHA-256 校验和
\`\`\`text
${CHECKSUMS}
\`\`\`
EOF

# ---------- 创建并推送 tag ----------
if ! git -C "$ROOT_DIR" rev-parse -q --verify "refs/tags/${TAG_NAME}" >/dev/null 2>&1; then
  echo "==> Creating tag ${TAG_NAME} at ${HEAD_SHA:0:8}"
  git -C "$ROOT_DIR" tag -a "$TAG_NAME" -m "Sabeeer ${TAG_NAME}"
fi
if ! git -C "$ROOT_DIR" ls-remote --exit-code --tags origin "refs/tags/${TAG_NAME}" >/dev/null 2>&1; then
  echo "==> Pushing tag ${TAG_NAME} to origin"
  git -C "$ROOT_DIR" push origin "refs/tags/${TAG_NAME}"
fi

# ---------- 上传 GitHub Release ----------
if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; then
  echo "==> Publishing release via gh CLI..."
  if gh release view "$TAG_NAME" -R "$REPO_SLUG" >/dev/null 2>&1; then
    echo "   Release $TAG_NAME 已存在，更新产物与说明..."
    gh release upload "$TAG_NAME" "$RELEASE_DIR"/* -R "$REPO_SLUG" --clobber
    gh release edit "$TAG_NAME" -R "$REPO_SLUG" --notes-file "$NOTES_FILE"
  else
    EXTRA_FLAGS=()
    if [[ "$IS_PRERELEASE" == "true" ]]; then
      EXTRA_FLAGS+=(--prerelease)
    fi
    gh release create "$TAG_NAME" "$RELEASE_DIR"/* \
      -R "$REPO_SLUG" \
      --target "$HEAD_SHA" \
      --title "Sabeeer ${TAG_NAME}" \
      --notes-file "$NOTES_FILE" \
      --generate-notes \
      "${EXTRA_FLAGS[@]}"
  fi
else
  TOKEN="${GITHUB_TOKEN:-${GH_TOKEN:-}}"
  if [[ -z "$TOKEN" ]]; then
    echo "❌ 未找到 gh CLI（已登录）或 GITHUB_TOKEN / GH_TOKEN 环境变量，无法上传。" >&2
    echo "   请安装并登录 gh：brew install gh && gh auth login" >&2
    echo "   或执行：export GITHUB_TOKEN=ghp_xxx 后重试（产物已生成在 $RELEASE_DIR）" >&2
    exit 1
  fi

  echo "==> Publishing release via GitHub REST API..."
  API="https://api.github.com/repos/${REPO_SLUG}"
  RELEASE_JSON="$(mktemp)"
  payload() {
    jq -n \
      --arg tag "$TAG_NAME" \
      --arg name "Sabeeer ${TAG_NAME}" \
      --arg body "$(cat "$NOTES_FILE")" \
      --arg target "$HEAD_SHA" \
      --argjson pre "$IS_PRERELEASE" \
      '{tag_name:$tag, target_commitish:$target, name:$name, body:$body, draft:false, prerelease:$pre}'
  }

  HTTP_CODE="$(curl -sS -o "$RELEASE_JSON" -w '%{http_code}' \
    -H "Authorization: Bearer $TOKEN" \
    -H "Accept: application/vnd.github+json" \
    "$API/releases/tags/$TAG_NAME")"

  if [[ "$HTTP_CODE" == "200" ]]; then
    echo "   Release $TAG_NAME 已存在，更新说明与产物..."
    RELEASE_ID="$(jq -r '.id' "$RELEASE_JSON")"
    payload | curl -sS --fail-with-body -X PATCH \
      -H "Authorization: Bearer $TOKEN" \
      -H "Accept: application/vnd.github+json" \
      -H "Content-Type: application/json" \
      "$API/releases/$RELEASE_ID" >/dev/null
    # 重新获取一次，确保 assets 列表最新
    curl -sS -H "Authorization: Bearer $TOKEN" -H "Accept: application/vnd.github+json" \
      "$API/releases/$RELEASE_ID" -o "$RELEASE_JSON"
  elif [[ "$HTTP_CODE" == "404" ]]; then
    echo "   Creating release $TAG_NAME..."
    payload | curl -sS --fail-with-body -X POST \
      -H "Authorization: Bearer $TOKEN" \
      -H "Accept: application/vnd.github+json" \
      -H "Content-Type: application/json" \
      --data-binary @- \
      "$API/releases" -o "$RELEASE_JSON"
    RELEASE_ID="$(jq -r '.id' "$RELEASE_JSON")"
  else
    echo "❌ 查询/创建 Release 失败 (HTTP $HTTP_CODE):" >&2
    cat "$RELEASE_JSON" >&2
    exit 1
  fi

  UPLOAD_URL="$(jq -r '.upload_url' "$RELEASE_JSON" | sed 's/{.*}//')"

  for FILE in "$RELEASE_DIR"/*; do
    ASSET_NAME="$(basename "$FILE")"
    EXISTING_IDS="$(jq -r --arg n "$ASSET_NAME" '.assets[] | select(.name == $n) | .id' "$RELEASE_JSON")"
    if [[ -n "$EXISTING_IDS" ]]; then
      for ASSET_ID in ${(f)EXISTING_IDS}; do
        curl -sS --fail-with-body -X DELETE \
          -H "Authorization: Bearer $TOKEN" \
          -H "Accept: application/vnd.github+json" \
          "$API/releases/assets/$ASSET_ID" >/dev/null
      done
    fi
    echo "   Uploading ${ASSET_NAME}..."
    ENCODED_NAME="$(jq -rn --arg n "$ASSET_NAME" '$n | @uri')"
    curl -sS --fail-with-body -X POST \
      -H "Authorization: Bearer $TOKEN" \
      -H "Accept: application/vnd.github+json" \
      -H "Content-Type: application/octet-stream" \
      --data-binary @"$FILE" \
      "${UPLOAD_URL}?name=${ENCODED_NAME}" >/dev/null
  done
  rm -f "$RELEASE_JSON"
fi

echo ""
echo "✅ Release published: https://github.com/${REPO_SLUG}/releases/tag/${TAG_NAME}"
ls -lh "$RELEASE_DIR"
