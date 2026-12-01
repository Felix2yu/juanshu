#!/bin/bash
# 卷舒本地构建脚本（仅自用，ad-hoc 签名；不做公证和分发）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "错误：未找到 xcodebuild，请安装完整 Xcode。" >&2
  exit 1
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "错误：xcodebuild 不可用（当前可能只有 Command Line Tools）。请安装完整 Xcode 并执行 sudo xcode-select -s /Applications/Xcode.app。" >&2
  exit 1
fi

echo "==> 构建 卷舒 ($CONFIGURATION, ad-hoc 签名)"
# 清理可能过期的 SwiftPM 中间产物，避免模块解析失败。
rm -rf "$ROOT"/Packages/*/build
# 不覆盖 CONFIGURATION_BUILD_DIR：SwiftPM 包的 modulemap 依赖默认构建布局。
xcodebuild \
  -project "$ROOT/Juanshu.xcodeproj" \
  -target Juanshu \
  -configuration "$CONFIGURATION" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY=- \
  ONLY_ACTIVE_ARCH=NO \
  build

APP=$(find "$HOME/Library/Developer/Xcode/DerivedData" \
  -type d -path "*/Build/Products/$CONFIGURATION/Juanshu.app" \
  -print0 2>/dev/null | xargs -0 ls -dt 2>/dev/null | head -1)
if [ -z "$APP" ] || [ ! -d "$APP" ]; then
  echo "错误：构建完成但未找到产物。" >&2
  exit 1
fi
echo "==> 产物：$APP"
echo "==> 校验签名："
codesign -dv --verbose=4 "$APP" 2>&1 | grep -E 'Signature=|TeamIdentifier=' || true
echo "提示：这是 ad-hoc 签名，只能自用；拷给别人会被 Gatekeeper 拦截。"
