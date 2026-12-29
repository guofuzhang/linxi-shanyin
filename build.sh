#!/bin/bash
# 林溪闪隐 一键构建、打包并安装到 /Applications
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT/build"
VFS_DIR="$BUILD_DIR/vfs"
APP_DIR="$ROOT/林溪闪隐.app"
INSTALL_DIR="/Applications/林溪闪隐.app"
EXEC_NAME="LinXiShanYin"

mkdir -p "$BUILD_DIR" "$VFS_DIR" "$ROOT/Sources"

# 1. 处理本机 CLT 残留旧 module.modulemap 与 bridging.modulemap 的 SwiftBridging 冲突（无需 sudo，不改系统文件）
SWIFT_INC_DIR="$(dirname "$(xcrun --find swiftc)")/../include/swift"
SWIFT_INC_DIR="$(cd "$SWIFT_INC_DIR" 2>/dev/null && pwd || true)"
if [ -z "$SWIFT_INC_DIR" ]; then
  SWIFT_INC_DIR="/Library/Developer/CommandLineTools/usr/include/swift"
fi
: > "$VFS_DIR/empty.modulemap"
cat > "$VFS_DIR/overlay.yaml" << EOF
{
  "version": 0,
  "use-external-names": true,
  "roots": [
    {
      "type": "directory",
      "name": "$SWIFT_INC_DIR",
      "contents": [
        {
          "type": "file",
          "name": "module.modulemap",
          "external-contents": "$VFS_DIR/empty.modulemap"
        }
      ]
    }
  ]
}
EOF

echo "==> 编译 $EXEC_NAME ..."
swiftc -swift-version 5 -O "$ROOT/Sources/main.swift" \
  -o "$BUILD_DIR/$EXEC_NAME" \
  -Xcc -ivfsoverlay -Xcc "$VFS_DIR/overlay.yaml" \
  -framework Cocoa -framework Carbon -framework IOKit

echo "==> 打包 $APP_DIR ..."
rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"
cp "$BUILD_DIR/$EXEC_NAME" "$APP_DIR/Contents/MacOS/$EXEC_NAME"
chmod 755 "$APP_DIR/Contents/MacOS/$EXEC_NAME"
printf 'APPL????' > "$APP_DIR/Contents/PkgInfo"

cat > "$APP_DIR/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>林溪闪隐</string>
    <key>CFBundleExecutable</key>
    <string>LinXiShanYin</string>
    <key>CFBundleIdentifier</key>
    <string>com.linxi.shanyin</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>林溪闪隐</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>NSSupportsSuddenTermination</key>
    <false/>
</dict>
</plist>
EOF

plutil -lint "$APP_DIR/Contents/Info.plist"

# ad-hoc 签名，保证 Apple Silicon 本地运行与权限识别稳定
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

echo "==> 安装到 $INSTALL_DIR ..."
# 只覆盖本工具自己的 bundle
if [ -d "$INSTALL_DIR" ]; then
  EXIST_BID="$(plutil -extract CFBundleIdentifier raw "$INSTALL_DIR/Contents/Info.plist" 2>/dev/null || true)"
  if [ "$EXIST_BID" = "com.linxi.shanyin" ]; then
    rm -rf "$INSTALL_DIR"
  else
    echo "拒绝覆盖非本工具的 $INSTALL_DIR" >&2
    exit 1
  fi
fi
cp -R "$APP_DIR" "$INSTALL_DIR"
xattr -dr com.apple.quarantine "$INSTALL_DIR" 2>/dev/null || true

chmod +x "$ROOT/恢复屏幕.command" 2>/dev/null || true
chmod +x "$ROOT/解锁后复验.command" 2>/dev/null || true

echo "==> 构建安装完成：$INSTALL_DIR"
