#!/bin/sh
set -eu

PROJECT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
BUILD_DIR="$PROJECT_DIR/build"
APP_DIR="$BUILD_DIR/Codex 双引擎切换器.app"
RELEASE_DIR="$BUILD_DIR/release"
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$PROJECT_DIR/Info.plist")
ZIP_NAME="Codex-Engine-Switcher-$VERSION-macOS-Universal.zip"

test -n "$VERSION"

sh "$PROJECT_DIR/build.sh"

rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"

echo "==> 打包 Universal 2 应用"
ditto -c -k --sequesterRsrc --keepParent "$APP_DIR" "$RELEASE_DIR/$ZIP_NAME"

echo "==> 生成 SHA-256"
(cd "$RELEASE_DIR" && shasum -a 256 "$ZIP_NAME" > "$ZIP_NAME.sha256")

echo "发布文件：$RELEASE_DIR/$ZIP_NAME"
echo "校验文件：$RELEASE_DIR/$ZIP_NAME.sha256"
