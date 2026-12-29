#!/bin/bash
# 林溪闪隐 - 紧急恢复屏幕（双击即可）
# 适用场景：万一快捷键无反应、进程卡死、被强杀后屏幕仍处于黑屏状态

echo "正在恢复屏幕亮度与色彩配置..."

# 1. 找出本工具主进程及看门狗进程（按可执行文件名精确匹配），用内建 kill 发送退出信号
PIDS=$(ps -axo pid=,args= | awk '{ exe=$2; sub(/^.*\//, "", exe); if (exe=="LinXiShanYin") print $1 }')
if [ -n "$PIDS" ]; then
  for p in $PIDS; do kill -TERM "$p" 2>/dev/null || true; done
  sleep 1
  # 2. 强制结束仍残留的进程
  for p in $PIDS; do kill -KILL "$p" 2>/dev/null || true; done
fi

BIN1="/Applications/林溪闪隐.app/Contents/MacOS/LinXiShanYin"
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
BIN2="$ROOT_DIR/林溪闪隐.app/Contents/MacOS/LinXiShanYin"

if [ -x "$BIN1" ]; then
  "$BIN1" --restore
elif [ -x "$BIN2" ]; then
  "$BIN2" --restore
else
  # 终极兜底：App 被删时，用 Python 调系统 CoreGraphics 恢复显示器伽马配置
  python3 - << 'PY'
import ctypes
cg = ctypes.CDLL('/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics')
cg.CGDisplayRestoreColorSyncSettings()
print("已调用系统色彩恢复。")
PY
fi

echo "屏幕恢复完成。"
sleep 2
