#!/bin/bash
# 林溪闪隐 Universal 2 通用安装包打包脚本（同时内置 Apple 芯片 arm64 与 Intel x86_64 代码）
# 默认只构建与打包到当前目录，不覆盖本机 /Applications 中已安装的版本（如需一并安装加 --install）
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
VERSION="1.1.0"
DMG_NAME="LinXiShanYin-${VERSION}.dmg"
DO_INSTALL=0
if [ "${1:-}" = "--install" ]; then
  DO_INSTALL=1
fi

echo "==> 构建 Universal 2 通用版本（arm64 + x86_64）..."
if [ "$DO_INSTALL" = "1" ]; then
  "$ROOT/build.sh" --universal
else
  "$ROOT/build.sh" --universal --no-install
fi

APP_SRC="$ROOT/林溪闪隐.app"
ARCH_INFO="$(lipo -info "$APP_SRC/Contents/MacOS/LinXiShanYin")"
echo "==> 检查二进制架构: $ARCH_INFO"
case "$ARCH_INFO" in
  *x86_64*arm64*|*arm64*x86_64*) ;;
  *) echo "错误：二进制未同时包含 x86_64 和 arm64" >&2; exit 1 ;;
esac

STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT

ditto "$APP_SRC" "$STAGE/林溪闪隐.app"
ln -s /Applications "$STAGE/Applications"

cat > "$STAGE/安装与使用说明.txt" << EOF
林溪闪隐 v${VERSION}（Universal 2 通用版）安装与使用说明
=====================================================

【适用芯片】
本安装包同时内置 Apple 芯片（M1/M2/M3/M4 等 arm64）与英特尔芯片（Intel x86_64）原生代码，
Mac 会自动选择对应架构运行，不需要区分自己的电脑是哪种芯片。要求 macOS 13.0 及以上。

【安装步骤】
1. 把「林溪闪隐」拖进右侧的 Applications（应用程序）文件夹。
2. 首次打开（因个人开发未做苹果付费公证签名）：
   - 若提示「无法验证开发者」：在「应用程序」文件夹找到「林溪闪隐」，右键 → 打开。
   - 若提示「已损坏，无法打开」：打开「终端」执行：
       xattr -cr /Applications/林溪闪隐.app
     然后重新双击打开即可。

【日常使用】
- 默认快捷键：⌥⌘Q（Option + Command + Q），按一次黑屏，再按一次恢复亮屏。
- 恢复亮屏后默认在后台无感待命（无 Dock 图标、无窗口），下次直接按快捷键即可切换。
- 注意：黑屏是「物理屏幕熄灭不发光」，电脑并未锁屏，豆包/Codex 等 AI 可以继续工作。
  千万不要再按系统锁屏（⌃⌘Q），锁屏后 macOS 会禁止模拟键鼠导致 AI 无法干活！

【自定义快捷键】
配置文件路径：~/.linxi-shanyin.json（没有则自己创建），添加 "hotkey" 字段，例如：
  {"strictMode": true, "hotkey": "control+option+space"}
支持修饰键：command(cmd)、option(opt/alt)、control(ctrl)、shift；至少写一个修饰键 + 一个主键。
也支持符号写法，如 "⌥⌘P"。改完配置后重启 App 生效：
  "/Applications/林溪闪隐.app/Contents/MacOS/LinXiShanYin" --restore
  open -a /Applications/林溪闪隐.app --args --daemon
若配置写错（如漏写修饰键、键名不认识），程序会自动回退默认快捷键 ⌥⌘Q，不会把屏幕锁死。

【开启严格模式（拦截别人乱敲键盘鼠标，同时放行快捷键与豆包模拟操作）】
1. 在 ~/.linxi-shanyin.json 中设置 "strictMode": true。
2. 打开「系统设置 → 隐私与安全性 → 辅助功能」（注意：不是左侧边栏单独的「辅助功能」），
   在「允许下面的应用程序控制你的电脑」列表中给「林溪闪隐」打开权限（没有就点 + 从应用程序添加）。
3. 按上面的方法重启 App，然后按快捷键进黑屏，查看日志确认开启成功：
   tail -n 10 ~/.linxi-shanyin.log
   看到「严格模式事件拦截已开启」即生效。

【远程/急救命令】
- 切换黑屏/亮屏："/Applications/林溪闪隐.app/Contents/MacOS/LinXiShanYin" --toggle
- 恢复亮屏待命："/Applications/林溪闪隐.app/Contents/MacOS/LinXiShanYin" --off
- 强制恢复并结束所有实例："/Applications/林溪闪隐.app/Contents/MacOS/LinXiShanYin" --restore
EOF

echo "==> 生成 $DMG_NAME ..."
rm -f "$ROOT/$DMG_NAME"
hdiutil create -volname "林溪闪隐" -srcfolder "$STAGE" -ov -format UDZO -fs HFS+ "$ROOT/$DMG_NAME" >/dev/null
hdiutil verify "$ROOT/$DMG_NAME"

shasum -a 256 "$DMG_NAME" > "$ROOT/SHA256SUMS.txt.tmp"
mv "$ROOT/SHA256SUMS.txt.tmp" "$ROOT/SHA256SUMS.txt"

echo "==> 打包完成："
ls -lh "$ROOT/$DMG_NAME"
cat "$ROOT/SHA256SUMS.txt"
