#!/bin/bash
# 卷舒安装脚本：构建、用开发者证书重签、安装到 /Applications 并注册扩展。
#
# Finder 扩展只有在有效开发者签名下才会被系统注册；纯 ad-hoc 签名不够。
# 可用环境变量覆盖：
#   CONFIGURATION      Release（默认）或 Debug
#   DESTINATION        /Applications（默认），无写入权限时可用 ~/Applications
#   CODESIGN_IDENTITY  签名证书名称，默认自动选择本机 Apple Development 证书
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"
DESTINATION="${DESTINATION:-/Applications}"
case "$DESTINATION" in
  "~") DESTINATION="$HOME" ;;
  "~/"*) DESTINATION="$HOME/${DESTINATION#\~/}" ;;
esac
APP_NAME="卷舒"
APP_BUNDLE="${APP_NAME}.app"
BUNDLE_ID="com.juanshu.Juanshu"

for tool in xcodebuild xcodegen codesign pluginkit mdimport security ditto; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "错误：未找到 ${tool}。" >&2
    exit 1
  fi
done

if [ -z "${CODESIGN_IDENTITY:-}" ]; then
  CODESIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null \
    | sed -n 's/.*"\(Apple Development: [^"]*\)"/\1/p' | head -1)"
fi
if [ -z "${CODESIGN_IDENTITY}" ]; then
  echo "错误：未找到 Apple Development 签名证书。" >&2
  echo "Finder / Quick Look 扩展需要有效签名才能被系统注册；请先在 Xcode 中登录开发者账户，" >&2
  echo "或通过 CODESIGN_IDENTITY 指定证书名称。" >&2
  exit 1
fi

echo "==> 构建 $APP_NAME (${CONFIGURATION}，先用 ad-hoc 构建，随后用开发者证书重签)"
"$ROOT/scripts/build.sh"

SOURCE_APP="$ROOT/.build/derived/Build/Products/$CONFIGURATION/$APP_BUNDLE"
if [ ! -d "$SOURCE_APP" ]; then
  echo "错误：找不到构建产物：$SOURCE_APP" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/juanshu-install.XXXXXX")"
trap 'rm -rf "${WORK:-}"' EXIT
APP="$WORK/$APP_BUNDLE"
ditto "$SOURCE_APP" "$APP"

echo "==> 使用证书重签：$CODESIGN_IDENTITY"
sign() {
  codesign --force --timestamp=none --options runtime --sign "$CODESIGN_IDENTITY" "$@"
}
sign "$APP/Contents/Resources/7zz"
sign --entitlements "$ROOT/App/SpotlightImporter/SpotlightImporter.entitlements" \
  "$APP/Contents/Library/Spotlight/JuanshuSpotlightImporter.mdimporter"
sign --entitlements "$ROOT/App/FinderExtension/FinderExtension.entitlements" \
  "$APP/Contents/PlugIns/JuanshuFinder.appex"
sign --entitlements "$ROOT/App/QuickLookExtension/QuickLookExtension.entitlements" \
  "$APP/Contents/PlugIns/JuanshuQuickLook.appex"
# 主应用不附加额外 entitlements：手动写入 com.apple.application-identifier
# 但没有配套 provisioning profile 时，launchd 会拒绝启动。
sign "$APP"
codesign --verify --deep --strict "$APP"

echo "==> 安装到 $DESTINATION"
mkdir -p "$DESTINATION" 2>/dev/null || true
if [ ! -w "$DESTINATION" ]; then
  echo "错误：$DESTINATION 不可写。可用 DESTINATION=~/Applications 安装到用户目录。" >&2
  exit 1
fi
pkill -x "$APP_NAME" 2>/dev/null || true

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
LEGACY_APP="$DESTINATION/Juanshu.app"
if [ -d "$LEGACY_APP" ]; then
  echo "==> 移除旧版 $(basename "$LEGACY_APP")"
  "$LSREGISTER" -u "$LEGACY_APP" 2>/dev/null || true
  rm -rf "$LEGACY_APP"
fi

INSTALLED_APP="$DESTINATION/$APP_BUNDLE"
rm -rf "$INSTALLED_APP"
ditto "$APP" "$INSTALLED_APP"

echo "==> 注册应用与扩展"
"$LSREGISTER" -f "$INSTALLED_APP"
pluginkit -a "$INSTALLED_APP/Contents/PlugIns/JuanshuFinder.appex"
pluginkit -a "$INSTALLED_APP/Contents/PlugIns/JuanshuQuickLook.appex"
pluginkit -e use -i "${BUNDLE_ID}.finder"
mdimport -r "$INSTALLED_APP/Contents/Library/Spotlight/JuanshuSpotlightImporter.mdimporter" || true
# 让 PlugInKit 重新读取扩展列表。
killall pkd 2>/dev/null || true

if pgrep -x Finder >/dev/null 2>&1; then
  echo "==> 重启 Finder 以加载扩展"
  killall Finder 2>/dev/null || true
fi

sleep 2
echo "==> 安装完成：$INSTALLED_APP"
echo "    Finder 扩展：$(pluginkit -m -i "${BUNDLE_ID}.finder" 2>/dev/null | head -1 | sed 's/^ *//' || true)"
echo "    Quick Look 扩展：$(pluginkit -m -i "${BUNDLE_ID}.quicklook" 2>/dev/null | head -1 | sed 's/^ *//' || true)"
echo "    Spotlight 导入器注册在当前系统上可能不被收录（见 README 已知限制）。"
