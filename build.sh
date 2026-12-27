#!/bin/bash
# PaperCycle 构建脚本：编译 → 图标 → .app  bundle →  ad-hoc 签名
# 用法: ./build.sh [--install] [--run]
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="PaperCycle"
BUILD=build
APP="$BUILD/$APP_NAME.app"
TARGET="arm64-apple-macos13.0"

mkdir -p "$BUILD"

echo "==> 编译 Swift 源码（arm64 + x86_64 通用二进制）"
swiftc -swift-version 5 -O \
    -target "arm64-apple-macos13.0" \
    Sources/*.swift \
    -o "$BUILD/$APP_NAME-arm64" \
    -framework AppKit -framework WebKit -framework ServiceManagement
swiftc -swift-version 5 -O \
    -target "x86_64-apple-macos13.0" \
    Sources/*.swift \
    -o "$BUILD/$APP_NAME-x86_64" \
    -framework AppKit -framework WebKit -framework ServiceManagement
lipo -create "$BUILD/$APP_NAME-arm64" "$BUILD/$APP_NAME-x86_64" -output "$BUILD/$APP_NAME"
lipo -info "$BUILD/$APP_NAME"

echo "==> 生成应用图标"
swift Tools/make_icon.swift "$BUILD/icon_1024.png"
ICONSET="$BUILD/AppIcon.iconset"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$BUILD/icon_1024.png" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z "$double" "$double" "$BUILD/icon_1024.png" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$BUILD/AppIcon.icns"

echo "==> 组装 $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BUILD/$APP_NAME" "$APP/Contents/MacOS/$APP_NAME"
cp "$BUILD/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp Resources/ui.html "$APP/Contents/Resources/ui.html"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>com.abiter.papercycle</string>
    <key>CFBundleName</key><string>PaperCycle</string>
    <key>CFBundleDisplayName</key><string>PaperCycle</string>
    <key>CFBundleExecutable</key><string>PaperCycle</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>1.2.0</string>
    <key>CFBundleVersion</key><string>120</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 lpdink</string>
    <key>NSSupportsAutomaticTermination</key><false/>
</dict>
</plist>
PLIST

echo "==> ad-hoc 签名"
codesign --force --deep -s - "$APP"

if [[ "${1:-}" == "--install" || "${2:-}" == "--install" ]]; then
    echo "==> 安装到 /Applications"
    rm -rf "/Applications/$APP_NAME.app"
    cp -R "$APP" "/Applications/$APP_NAME.app"
    codesign --force --deep -s - "/Applications/$APP_NAME.app"
fi

if [[ "${1:-}" == "--run" || "${2:-}" == "--run" ]]; then
    echo "==> 启动"
    open "$APP"
fi

echo "==> 完成: $APP"