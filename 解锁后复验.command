#!/bin/bash
# 林溪闪隐 - 解锁桌面后的一键闭环复验
# 请在 Mac 屏幕处于【已解锁】状态时双击运行（屏幕会短暂变黑约 2~3 秒后自动恢复）

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$ROOT/build"
VFS_DIR="$BUILD_DIR/vfs"
mkdir -p "$VFS_DIR"

if [ ! -f "$VFS_DIR/overlay.yaml" ]; then
  SWIFT_INC_DIR="/Library/Developer/CommandLineTools/usr/include/swift"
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
fi

echo "正在准备验证程序..."
if ! swiftc -swift-version 5 -O "$ROOT/Tests/verify_unlocked.swift" -o "$BUILD_DIR/verify_unlocked" \
  -Xcc -ivfsoverlay -Xcc "$VFS_DIR/overlay.yaml" -framework Cocoa -framework Carbon; then
  echo "验证程序编译失败。"
  exit 1
fi

echo "开始复验（约 5 秒，中途请勿按键盘鼠标）..."
"$BUILD_DIR/verify_unlocked" | tee "$ROOT/解锁复验报告.txt"
RC=${PIPESTATUS[0]}

echo
if [ "$RC" = "0" ]; then
  echo "全部复验通过！报告已保存到：$ROOT/解锁复验报告.txt"
else
  echo "复验未全部通过或当前处于锁屏状态，详情见上方输出或：$ROOT/解锁复验报告.txt"
fi
exit "$RC"
