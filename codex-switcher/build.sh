#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
INFO_PLIST="$PROJECT_DIR/Info.plist"
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/Codex 双引擎切换器.app"
ARCH_BUILD_DIR="$BUILD_DIR/architectures"
CONTENTS="$APP_DIR/Contents"
MACOS="$CONTENTS/MacOS"
RESOURCES="$CONTENTS/Resources"

APP_NAME=$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$INFO_PLIST")
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$INFO_PLIST")
BUILD_NUMBER=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$INFO_PLIST")

test -n "$APP_NAME"
test -n "$VERSION"
test -n "$BUILD_NUMBER"

echo "==> 运行核心自测"
sh "$PROJECT_DIR/Tests/run-core-tests.sh"

echo "==> 清理旧构建"
rm -rf "$APP_DIR"
rm -rf "$ARCH_BUILD_DIR"
mkdir -p "$MACOS" "$RESOURCES" "$ARCH_BUILD_DIR"

echo "==> 编译 Apple Silicon 版本"
xcrun swiftc \
  "$PROJECT_DIR/CodexEngineSwitcher.swift" \
  "$PROJECT_DIR/Core/SwitcherCore.swift" \
  -parse-as-library \
  -target arm64-apple-macos13.0 \
  -O \
  -framework SwiftUI \
  -framework AppKit \
  -o "$ARCH_BUILD_DIR/$APP_NAME-arm64"

echo "==> 编译 Intel 版本"
xcrun swiftc \
  "$PROJECT_DIR/CodexEngineSwitcher.swift" \
  "$PROJECT_DIR/Core/SwitcherCore.swift" \
  -parse-as-library \
  -target x86_64-apple-macos13.0 \
  -O \
  -framework SwiftUI \
  -framework AppKit \
  -o "$ARCH_BUILD_DIR/$APP_NAME-x86_64"

echo "==> 合并 Universal 2 可执行文件"
xcrun lipo -create \
  "$ARCH_BUILD_DIR/$APP_NAME-arm64" \
  "$ARCH_BUILD_DIR/$APP_NAME-x86_64" \
  -output "$MACOS/$APP_NAME"

echo "==> 复制资源"
cp "$INFO_PLIST" "$CONTENTS/Info.plist"
cp "$PROJECT_DIR/models.deepseek.json" "$RESOURCES/models.deepseek.json"

if [ ! -f "$RESOURCES/AppIcon.icns" ]; then
  echo "==> 生成 AppIcon.icns"
  iconutil -c icns "$PROJECT_DIR/Assets/AppIcon.iconset" -o "$RESOURCES/AppIcon.icns"
fi

echo "==> adhoc 签名"
codesign --force --sign - "$APP_DIR"

echo "==> 校验"
plutil -lint "$CONTENTS/Info.plist" >/dev/null
codesign --verify --deep --strict "$APP_DIR"
test -x "$MACOS/$APP_NAME"
test -f "$RESOURCES/models.deepseek.json"
test -f "$RESOURCES/AppIcon.icns"
test "$(xcrun lipo -archs "$MACOS/$APP_NAME")" = "x86_64 arm64"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CONTENTS/Info.plist")" = "$VERSION"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$CONTENTS/Info.plist")" = "$BUILD_NUMBER"

echo "构建完成：$APP_DIR ($VERSION, build $BUILD_NUMBER)"
