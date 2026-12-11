#!/bin/bash
# 卷舒本地构建脚本（仅自用，ad-hoc 签名；不做公证和分发）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CONFIGURATION="${CONFIGURATION:-Release}"
DERIVED_DATA="$ROOT/.build/derived"

for tool in xcodebuild xcodegen python3; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "错误：未找到 $tool，请安装完整 Xcode 与 XcodeGen。" >&2
    exit 1
  fi
done
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "错误：xcodebuild 不可用（当前可能只有 Command Line Tools）。请安装完整 Xcode 并执行 sudo xcode-select -s /Applications/Xcode.app。" >&2
  exit 1
fi

echo "==> 从 project.yml 生成工程"
(cd "$ROOT" && xcodegen generate)
# XcodeGen 的 Products 组顺序取决于运行环境，规范化后 CI 不会出现无意义 diff。
"$ROOT/scripts/normalize-project.py" "$ROOT/Juanshu.xcodeproj/project.pbxproj"

echo "==> 构建 卷舒 ($CONFIGURATION, ad-hoc 签名)"
# 清理可能过期的 SwiftPM 中间产物；用 scheme 让 Xcode 正确解析本地包依赖。
rm -rf "$ROOT"/Packages/*/build
xcodebuild \
  -project "$ROOT/Juanshu.xcodeproj" \
  -scheme Juanshu \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGN_STYLE=Manual \
  CODE_SIGN_IDENTITY=- \
  ONLY_ACTIVE_ARCH=NO \
  build

APP="$DERIVED_DATA/Build/Products/$CONFIGURATION/卷舒.app"
if [ ! -d "$APP" ]; then
  echo "错误：构建完成但未找到产物：$APP" >&2
  exit 1
fi
echo "==> 产物：$APP"
echo "==> 校验签名："
codesign -dv --verbose=4 "$APP" 2>&1 | grep -E 'Signature=|TeamIdentifier=' || true
echo "提示：这是 ad-hoc 签名，只能自用；拷给别人会被 Gatekeeper 拦截。"
