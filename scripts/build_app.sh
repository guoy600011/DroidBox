#!/usr/bin/env zsh
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_NAME="DroidBox"
BUILD_DIR="$PROJECT_DIR/.build/release"
DIST_DIR="$PROJECT_DIR/dist"
APP_BUNDLE="$DIST_DIR/${APP_NAME}.app"

echo "🔨 [1/3] 正在编译 ${APP_NAME} (Apple Silicon 原生 Release)..."
cd "$PROJECT_DIR"
swift build -c release

echo "📦 [2/3] 正在组装标准 macOS 应用包 ${APP_BUNDLE}..."
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
mkdir -p "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_DIR/$APP_NAME" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

if [ -f "$PROJECT_DIR/Resources/AppIcon.icns" ]; then
    cp "$PROJECT_DIR/Resources/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
if [ -f "$PROJECT_DIR/Resources/DroidHome.apk" ]; then
    cp "$PROJECT_DIR/Resources/DroidHome.apk" "$APP_BUNDLE/Contents/Resources/DroidHome.apk"
fi
if [ -f "$PROJECT_DIR/Resources/DroidBounce.apk" ]; then
    cp "$PROJECT_DIR/Resources/DroidBounce.apk" "$APP_BUNDLE/Contents/Resources/DroidBounce.apk"
fi
if [ -f "$PROJECT_DIR/Resources/traffic_proxy.mjs" ]; then
    cp "$PROJECT_DIR/Resources/traffic_proxy.mjs" "$APP_BUNDLE/Contents/Resources/traffic_proxy.mjs"
fi
if [ -f "$PROJECT_DIR/Resources/clip_bridge.dex" ]; then
    cp "$PROJECT_DIR/Resources/clip_bridge.dex" "$APP_BUNDLE/Contents/Resources/clip_bridge.dex"
fi
if [ -f "$PROJECT_DIR/Resources/touch_bridge.dex" ]; then
    cp "$PROJECT_DIR/Resources/touch_bridge.dex" "$APP_BUNDLE/Contents/Resources/touch_bridge.dex"
fi

cat > "$APP_BUNDLE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleExecutable</key>
    <string>DroidBox</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.droidbox.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>DroidBox</string>
    <key>CFBundleDisplayName</key>
    <string>DroidBox</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.5.3</string>
    <key>CFBundleVersion</key>
    <string>153</string>
    <key>DroidBoxGitHubRepo</key>
    <string>https://github.com/guoy600011/DroidBox</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSAccessibilityUsageDescription</key>
    <string>DroidBox 需要辅助功能权限以在手游窗口前台运行时提供低延迟键盘映射（WASD 摇杆与技能按键）。</string>
</dict>
</plist>
EOF

echo "🔏 [3/3] 正在进行本地 Ad-Hoc 代码签名..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "✅ 打包完成！应用位置：$APP_BUNDLE"
