#!/bin/bash
# 林溪闪隐 一键构建、打包并安装到 /Applications
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT/build"
VFS_DIR="$BUILD_DIR/vfs"
APP_DIR="$ROOT/林溪闪隐.app"
INSTALL_DIR="/Applications/林溪闪隐.app"
EXEC_NAME="LinXiShanYin"

# 参数解析（不传参数时默认构建本机架构并安装到 /Applications，与旧版一致）
TARGET_ARCH="$(uname -m)"
DO_INSTALL=1
while [ $# -gt 0 ]; do
  case "$1" in
    --universal) TARGET_ARCH="universal"; shift ;;
    --arch)
      [ $# -ge 2 ] || { echo "--arch 需要参数（arm64 / x86_64 / universal）" >&2; exit 1; }
      TARGET_ARCH="$2"; shift 2 ;;
    --no-install) DO_INSTALL=0; shift ;;
    --install-dir)
      [ $# -ge 2 ] || { echo "--install-dir 需要指定目录" >&2; exit 1; }
      INSTALL_DIR="$2"; DO_INSTALL=1; shift 2 ;;
    -h|--help)
      echo "用法: ./build.sh [--arch arm64|x86_64|universal | --universal] [--no-install] [--install-dir <路径>]"
      exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 1 ;;
  esac
done

case "$TARGET_ARCH" in
  arm64|x86_64) ARCHES=("$TARGET_ARCH") ;;
  universal) ARCHES=("arm64" "x86_64") ;;
  *) echo "不支持的架构: $TARGET_ARCH（支持 arm64 / x86_64 / universal）" >&2; exit 1 ;;
esac

mkdir -p "$BUILD_DIR" "$VFS_DIR" "$ROOT/Sources"

# 1. 生成 VFS overlay（供测试工具编译复用，兼容旧脚本）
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

# 2. 处理部分 Command Line Tools 中 module.modulemap 与 bridging.modulemap 同时定义 SwiftBridging 的问题：
#    交叉编译 x86_64 隐式构建 .swiftinterface 子模块时 VFS overlay 不生效，
#    这里用软链接组装干净的影子 resource-dir（只保留一份 modulemap，不改动任何系统文件、无需 sudo）。
RES_ARGS=()
SHADOW_ROOT="$BUILD_DIR/toolchain-shadow"
if [ -f "$SWIFT_INC_DIR/module.modulemap" ] && [ -f "$SWIFT_INC_DIR/bridging.modulemap" ]; then
  SHADOW_LIB="$SHADOW_ROOT/usr/lib/swift"
  SHADOW_INC="$SHADOW_ROOT/usr/include/swift"
  mkdir -p "$SHADOW_LIB" "$SHADOW_INC"
  RD="$(swiftc -print-target-info | python3 -c 'import json,sys; print(json.load(sys.stdin)["paths"]["runtimeResourcePath"])')"
  for item in "$RD"/*; do
    [ -e "$item" ] || continue
    ln -sfn "$item" "$SHADOW_LIB/$(basename "$item")"
  done
  # 优先保留 bridging.modulemap（新版文件名），若只有 module.modulemap 则保留它
  ln -sfn "$SWIFT_INC_DIR/bridging" "$SHADOW_INC/bridging"
  if [ -f "$SWIFT_INC_DIR/bridging.modulemap" ]; then
    ln -sfn "$SWIFT_INC_DIR/bridging.modulemap" "$SHADOW_INC/bridging.modulemap"
  else
    ln -sfn "$SWIFT_INC_DIR/module.modulemap" "$SHADOW_INC/module.modulemap"
  fi
  RES_ARGS=(-resource-dir "$SHADOW_LIB")
fi

echo "==> 编译 ${EXEC_NAME}（架构: ${ARCHES[*]}，最低系统 macOS 13.0）..."
BIN_OUTS=()
for arch in "${ARCHES[@]}"; do
  out="$BUILD_DIR/$EXEC_NAME-$arch"
  rm -f "$out"
  swiftc -swift-version 5 -O "${RES_ARGS[@]}" -target "$arch-apple-macosx13.0" \
    "$ROOT/Sources/main.swift" \
    -o "$out" \
    -framework Cocoa -framework Carbon -framework IOKit
  BIN_OUTS+=("$out")
done

if [ "${#BIN_OUTS[@]}" -gt 1 ]; then
  lipo -create "${BIN_OUTS[@]}" -output "$BUILD_DIR/$EXEC_NAME"
else
  cp "${BIN_OUTS[0]}" "$BUILD_DIR/$EXEC_NAME"
fi
chmod 755 "$BUILD_DIR/$EXEC_NAME"
lipo -info "$BUILD_DIR/$EXEC_NAME"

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
    <string>1.1.0</string>
    <key>CFBundleVersion</key>
    <string>2</string>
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

if [ "$DO_INSTALL" = "1" ]; then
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
  echo "==> 构建安装完成：$INSTALL_DIR"
else
  echo "==> 构建完成（--no-install，未改动 /Applications）：$APP_DIR"
fi

chmod +x "$ROOT/恢复屏幕.command" 2>/dev/null || true
chmod +x "$ROOT/解锁后复验.command" 2>/dev/null || true
