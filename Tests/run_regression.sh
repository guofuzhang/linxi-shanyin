#!/bin/bash
# 林溪闪隐 回归测试（当前会话通用部分：压黑/恢复/多显示器/抗干扰/无窗口/单实例/强杀恢复）
# 注意：解锁桌面下的真实鼠标坐标点击穿透与物理按键触发，由「解锁后复验.command」补充验证。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK="$ROOT/build/lxcheck"
APP_BUNDLE="${LX_TEST_APP_DIR:-/Applications/林溪闪隐.app}"
APP_BIN="$APP_BUNDLE/Contents/MacOS/LinXiShanYin"
LOG="$HOME/.linxi-shanyin.log"
BACKUP="$HOME/Library/Application Support/LinXiShanYin/display-backup.json"
RECOVER_CMD="$ROOT/恢复屏幕.command"

mkdir -p "$ROOT/build"
# 编译独立测量工具（复用 build.sh 生成的 VFS overlay，避免 SwiftBridging 冲突）
VFS_DIR="$ROOT/build/vfs"
if [ ! -f "$VFS_DIR/overlay.yaml" ]; then
  "$ROOT/build.sh" >/dev/null
fi
if ! swiftc -swift-version 5 -O "$ROOT/Tests/lxcheck.swift" -o "$CHECK" -Xcc -ivfsoverlay -Xcc "$VFS_DIR/overlay.yaml" -framework Cocoa; then
  echo "测试工具 lxcheck 编译失败，终止测试" >&2
  exit 2
fi
[ -x "$CHECK" ] || { echo "lxcheck 不存在，终止测试" >&2; exit 2; }

PASS=0
FAIL=0
pass() { PASS=$((PASS+1)); echo "  [PASS] $1"; }
fail() { FAIL=$((FAIL+1)); echo "  [FAIL] $1"; }

is_black() { python3 "$ROOT/Tests/assert_state.py" "$("$CHECK" state)" black >/dev/null 2>&1; }
is_restored() { python3 "$ROOT/Tests/assert_state.py" "$("$CHECK" state)" restored "$BASELINE" >/dev/null 2>&1; }
detail_black() { python3 "$ROOT/Tests/assert_state.py" "$("$CHECK" state)" black; }
detail_restored() { python3 "$ROOT/Tests/assert_state.py" "$("$CHECK" state)" restored "$BASELINE"; }

# 通过 ps 的 args 精确匹配可执行文件为 LinXiShanYin 的进程并用内建 kill 发信号（不依赖 pkill 的 sysmond 权限）
stop_all_app() {
  local pids
  pids=$(ps -axo pid=,args= | awk '{ exe=$2; sub(/^.*\//, "", exe); if (exe=="LinXiShanYin") print $1 }' | tr '\n' ' ')
  if [ -n "$pids" ]; then
    for p in $pids; do kill -TERM "$p" 2>/dev/null || true; done
    for i in 1 2 3 4 5 6 7 8 9 10; do
      local left=""
      for p in $pids; do kill -0 "$p" 2>/dev/null && left="$left $p"; done
      [ -z "$left" ] && break
      sleep 0.2
    done
    for p in $pids; do kill -KILL "$p" 2>/dev/null || true; done
    sleep 0.3
  fi
}

echo "== 0. 清理现场并采集基线 =="
stop_all_app
"$APP_BIN" --restore >/dev/null 2>&1 || true
sleep 0.5
BASELINE="$("$CHECK" state)"
echo "基线: $BASELINE"
: > /tmp/lx_reg_done
# 提取原亮度供看门狗使用
ORIG_B=$(python3 -c "import json,sys; s=json.loads(sys.argv[1]); print(next((d['brightness'] for d in s if d['builtin']), 0.4))" "$BASELINE")

# 保护用户已有配置文件：测试结束后无论成败都恢复原状
USER_CFG="$HOME/.linxi-shanyin.json"
CFG_BAK="/tmp/lx_cfg_backup_$$.json"
HAD_USER_CFG=0
if [ -f "$USER_CFG" ]; then cp "$USER_CFG" "$CFG_BAK"; HAD_USER_CFG=1; fi

# 启动全局看门狗（150秒兜底，正常结束会写 done 文件让它退出）
rm -f /tmp/lx_reg_done /tmp/lx_reg_done.fired
"$CHECK" wd /tmp/lx_reg_done "$ORIG_B" 150 &
WD_PID=$!
trap 'touch /tmp/lx_reg_done; "$APP_BIN" --restore >/dev/null 2>&1 || true; if [ "$HAD_USER_CFG" = "1" ]; then cp "$CFG_BAK" "$USER_CFG"; else rm -f "$USER_CFG"; fi; rm -f "$CFG_BAK"' EXIT

echo
echo "== TC-01 待命启动：无 Dock 图标、无窗口、热键注册与事件链路自检 =="
open -a "$APP_BUNDLE" --args --daemon
sleep 1.5
PIDS=$("$CHECK" pids)
NPIDS=$(echo $PIDS | wc -w | tr -d ' ')
PID1=$(echo $PIDS | awk '{print $1}')
[ "$NPIDS" = "1" ] && pass "进程启动且唯一 (pid=$PIDS)" || fail "进程数量异常: '$PIDS'"
POL=$("$CHECK" policy "$PID1")
[ "$POL" = "1" ] && pass "activationPolicy=accessory（1，无 Dock 图标/不出现在 ⌘Tab）" || fail "activationPolicy 异常: $POL"
WINS=$("$CHECK" wins "$PID1")
[ "$WINS" = "0" ] && pass "本 App 创建的窗口数为 0（不会遮挡任何点击与截图）" || fail "窗口数异常: $WINS"
if grep -Eq "RegisterEventHotKey\([^)]*\)=0" "$LOG" && grep -q "内部事件链路自检结果 reached=true" "$LOG"; then
  pass "全局热键注册成功(0)，且 Carbon 事件处理器内部自检 reached=true"
else
  fail "热键自检未通过，日志尾部：$(tail -n 6 "$LOG")"
fi
is_restored && pass "待命态屏幕保持原亮度与色彩" || fail "待命态屏幕参数异常: $(detail_restored)"

echo
echo "== TC-02 进入黑屏：所有显示器压黑 + 背光熄灭 + 防睡眠断言 + 截图不瞎 =="
kill -USR1 "$PID1"
sleep 0.8
if is_black; then pass "黑屏生效: $(detail_black)"; else fail "黑屏未生效: $(detail_black)"; fi
WINS=$("$CHECK" wins "$PID1")
[ "$WINS" = "0" ] && pass "黑屏时依然 0 窗口（非遮罩方案铁证）" || fail "黑屏时窗口数异常: $WINS"
PMOUT=$(pmset -g assertions)
if echo "$PMOUT" | grep -q "LinXiShanYin" && echo "$PMOUT" | grep -E "PreventUserIdleDisplaySleep +1" >/dev/null; then
  pass "防熄屏/防系统睡眠断言已生效（pmset 可见）"
else
  fail "防睡眠断言未生效: $(echo "$PMOUT" | grep -i LinXi || true)"
fi
[ -f "$BACKUP" ] && pass "原显示参数备份文件已生成（供强杀恢复）" || fail "缺少备份文件 $BACKUP"
SHOT_RES=$("$CHECK" shot)
PYOUT=$(python3 -c 'import sys; p=sys.argv[1].split(); a=float(p[0]); b=float(p[1]); ok = (a>0.2 and b>0.95); print(("PASS" if ok else "FAIL")+" avgLum="+p[0]+" nonBlackRatio="+p[1])' "$SHOT_RES")
case "$PYOUT" in
  PASS*) pass "$PYOUT" ;;
  *) fail "黑屏时刻截图异常: $PYOUT" ;;
esac

echo
echo "== TC-03 抗外部干扰：模拟别人按亮度键/系统重置伽马 =="
"$CHECK" setb 0.6
"$CHECK" setgamma1
sleep 0.8
if is_black; then pass "外部干扰后被自动压回黑屏（0.5s 周期保持生效）: $(detail_black)"; else fail "外部干扰后未恢复黑屏: $(detail_black)"; fi

echo
echo "== TC-04 再次触发 toggle 恢复显示并释放断言 =="
kill -USR1 "$PID1"
sleep 0.8
if is_restored; then pass "恢复正常显示: $(detail_restored)"; else fail "恢复异常: $(detail_restored)"; fi
PMOUT=$(pmset -g assertions)
if echo "$PMOUT" | grep -q "LinXiShanYin"; then
  fail "退出黑屏后 LinXiShanYin 电源断言未释放"
else
  pass "退出黑屏后电源断言已完全释放"
fi
[ ! -f "$BACKUP" ] && pass "恢复后备份文件已清理" || fail "恢复后备份文件未删除"
ALLP_N=$( "$CHECK" allprocs )
if ! echo "$ALLP_N" | grep -q "\-\-keeper"; then
  pass "正常恢复后看门狗 keeper 已同步退出"
else
  fail "正常恢复后 keeper 未退出: $ALLP_N"
fi

echo
echo "== TC-05 单实例保护：通过 open 重复启动 App（模拟双击图标切换） =="
kill -USR2 "$PID1" 2>/dev/null || true
sleep 0.3
open "$APP_BUNDLE"   # 已有实例时走 macOS reopen 事件或单实例信号切换
sleep 0.8
PIDS=$("$CHECK" pids)
NPIDS=$(echo $PIDS | wc -w | tr -d ' ')
[ "$NPIDS" = "1" ] && pass "再次 open 后进程仍为 1 个（无多开互抢）" || fail "出现多个实例: $PIDS"
is_black && pass "再次打开触发切换进入黑屏" || fail "再次打开未进入黑屏: $(detail_black)"
open "$APP_BUNDLE"
sleep 0.8
PIDS=$("$CHECK" pids)
NPIDS=$(echo $PIDS | wc -w | tr -d ' ')
is_restored && [ "$NPIDS" = "1" ] && pass "第三次打开恢复亮屏且仍单实例" || fail "第三次打开状态异常: pids=$PIDS $(detail_restored)"

echo
echo "== TC-06 命令行 --off 与 SIGTERM 优雅退出清理 =="
kill -USR1 "$PID1"
sleep 0.6
is_black || fail "前置进入黑屏失败"
"$APP_BIN" --off >/dev/null
sleep 0.6
is_restored && pass "--off 命令远程恢复屏幕成功" || fail "--off 未恢复屏幕: $(detail_restored)"
"$APP_BIN" --toggle >/dev/null
sleep 0.7
is_black && pass "--toggle 命令远程切换：待命态触发进入黑屏" || fail "--toggle 未进入黑屏: $(detail_black)"
"$APP_BIN" --toggle >/dev/null
sleep 0.7
is_restored && pass "--toggle 命令远程切换：黑屏态触发恢复显示" || fail "--toggle 未恢复显示: $(detail_restored)"
kill -USR1 "$PID1"
sleep 0.6
kill -TERM "$PID1"
sleep 1.0
PIDS=$("$CHECK" pids)
[ -z "$PIDS" ] && pass "SIGTERM 后进程已干净退出" || fail "SIGTERM 后进程未退出: $PIDS"
is_restored && pass "SIGTERM 退出时自动恢复了屏幕亮度与色彩" || fail "SIGTERM 退出后屏幕未恢复: $(detail_restored)"

echo
echo "== TC-07 极端场景：黑屏中 kill -9 强杀主进程，独立看门狗 keeper 1 秒内自动恢复全部显示器 =="
open -a "$APP_BUNDLE" --args --daemon
sleep 1.2
PID7=$("$CHECK" pids | awk '{print $1}')
kill -USR1 "$PID7"
sleep 0.8
is_black && pass "强杀测试前置：已进入黑屏" || fail "强杀测试前置进入黑屏失败"
ALLP=$("$CHECK" allprocs)
if echo "$ALLP" | grep -q "\-\-keeper" && [ -n "$PID7" ]; then
  pass "黑屏时独立看门狗 keeper 已随主进程启动"
else
  fail "未检测到独立看门狗 keeper 进程: $ALLP"
fi

rm -f /tmp/lx_tc07_done
kill -9 "$PID7"
# 轮询最多 3 秒，测量看门狗自动恢复耗时（不依赖任何手动恢复命令）
T0=$(python3 -c 'import time; print(time.time())')
AUTO_OK=0
for i in $(seq 1 15); do
  sleep 0.2
  if is_restored; then AUTO_OK=1; break; fi
done
T1=$(python3 -c 'import time; print(time.time())')
touch /tmp/lx_tc07_done
sleep 0.5
ELAPSED=$(python3 -c "print(round($T1 - $T0, 2))")
if [ "$AUTO_OK" = "1" ]; then
  pass "kill -9 后无需任何手动操作，屏幕在 ${ELAPSED}s 内自动恢复全部显示器（内屏+外屏）: $(detail_restored)"
else
  # 若看门狗没触发，用兜底恢复脚本保证不留黑屏，并记 FAIL
  bash "$RECOVER_CMD" >/dev/null 2>&1 || true
  fail "kill -9 后 3 秒内未自动恢复: $(detail_restored)（已用恢复脚本兜底复原）"
fi
[ ! -f "$BACKUP" ] && pass "自动恢复后备份文件已清理" || fail "自动恢复后备份文件未删除"
sleep 0.5
ALLP2=$("$CHECK" allprocs)
[ -z "$ALLP2" ] && pass "强杀自动恢复后无残留主进程与 keeper 进程" || fail "仍有残留进程: $ALLP2"

echo
echo "== TC-08 急救脚本 恢复屏幕.command 与 P2 防误伤回归 =="
open -a "$APP_BUNDLE" --args --daemon
sleep 1.2
PID8=$("$CHECK" pids | awk '{print $1}')
kill -USR1 "$PID8"
sleep 0.8
is_black && pass "急救测试前置：已进入黑屏" || fail "急救测试前置进入黑屏失败"
bash "$RECOVER_CMD" >/dev/null 2>&1 || true
sleep 0.5
is_restored && pass "执行 恢复屏幕.command 后屏幕完整恢复" || fail "恢复屏幕.command 未能恢复屏幕: $(detail_restored)"
ALLP8=$("$CHECK" allprocs)
[ -z "$ALLP8" ] && pass "急救脚本后无残留主进程与 keeper 进程" || fail "急救脚本后仍有残留进程: $ALLP8"
[ ! -f "$BACKUP" ] && pass "急救脚本后备份文件已清理" || fail "急救脚本后备份文件未删除"

# P2 专项验证：无关进程仅命令行参数包含 LinXiShanYin（如 tail -f 某个同名文件），不应被 peerPIDs 误杀
DECOY_FILE="/tmp/LinXiShanYin_decoy_$$.log"
: > "$DECOY_FILE"
tail -f "$DECOY_FILE" >/dev/null 2>&1 &
DECOY_PID=$!
sleep 0.3
"$APP_BIN" --restore >/dev/null 2>&1 || true
sleep 0.5
if kill -0 "$DECOY_PID" 2>/dev/null; then
  pass "P2 防误伤：命令行含 LinXiShanYin 字样的无关进程未被误杀"
else
  fail "P2 防误伤失败：无关 tail 进程被误杀"
fi
kill "$DECOY_PID" 2>/dev/null || true
kill -KILL "$DECOY_PID" 2>/dev/null || true
rm -f "$DECOY_FILE"

echo
echo "== TC-09 配置项回归（startHidden / autoRestoreMinutes / strictMode 降级 / quitOnRestore） =="

# 子组 A：startHidden=true（不带 --daemon 启动即黑）+ autoRestoreMinutes 超时自动恢复 + strictMode 降级
cat > "$USER_CFG" << 'EOF'
{"startHidden": true, "strictMode": true, "autoRestoreMinutes": 0.033}
EOF
open -a "$APP_BUNDLE"
sleep 1.2
is_black && pass "startHidden=true：不带 --daemon 启动后自动进入黑屏" || fail "startHidden=true 未生效: $(detail_black)"
if tail -n 40 "$LOG" | grep -q "strictMode=true"; then
  if tail -n 40 "$LOG" | grep -q "严格模式本次跳过"; then
    pass "strictMode=true 已读取，未授权辅助功能权限时安全降级为纯压黑且不崩溃"
  else
    pass "strictMode=true 已读取并启动对应模式"
  fi
else
  fail "配置 strictMode=true 未被读取到日志"
fi
# 等待超时自动恢复（0.033 分钟约 2 秒，最多轮询 6 秒）
AUTO_T=0
for i in $(seq 1 20); do
  sleep 0.3
  if is_restored; then AUTO_T=1; break; fi
done
if [ "$AUTO_T" = "1" ] && tail -n 20 "$LOG" | grep -q "达到自动恢复时长"; then
  pass "autoRestoreMinutes=0.033 超时自动恢复亮屏（日志来源记录正确）"
else
  fail "autoRestoreMinutes 超时未自动恢复: $(detail_restored)"
fi

# 子组 B：startHidden=false 时不带 --daemon 启动进入待命而不黑屏
stop_all_app
cat > "$USER_CFG" << 'EOF'
{"startHidden": false}
EOF
open -a "$APP_BUNDLE"
sleep 1.2
PB=$("$CHECK" pids)
if [ -n "$PB" ] && is_restored; then
  pass "startHidden=false：不带 --daemon 启动后进入后台待命且不自动黑屏"
else
  fail "startHidden=false 未生效: pids=$PB $(detail_restored)"
fi

# 子组 C：quitOnRestore=true 配置读取与非快捷键路径边界（非快捷键恢复按设计保留待命；快捷键退出在解锁态走快捷键路径）
stop_all_app
cat > "$USER_CFG" << 'EOF'
{"startHidden": false, "quitOnRestore": true}
EOF
open -a "$APP_BUNDLE" --args --daemon
sleep 1.2
PIDC=$("$CHECK" pids | awk '{print $1}')
kill -USR1 "$PIDC"
sleep 0.7
kill -USR2 "$PIDC"
sleep 0.7
if [ -n "$PIDC" ] && is_restored && tail -n 20 "$LOG" | grep -q "quitOnRestore=true"; then
  pass "quitOnRestore=true 已被读取，且非快捷键（信号）恢复时按设计保留后台待命"
else
  fail "quitOnRestore 配置或边界行为异常: $(tail -n 3 "$LOG")"
fi

# 清理测试配置，交由 trap 恢复用户原配置
rm -f "$USER_CFG"
stop_all_app

echo
echo "== TC-10 自定义快捷键（自定义热键切换 / 别名 / 旧快捷键让位 / 非法配置安全回退） =="
SEND_HK="$ROOT/build/send_hotkey"
if ! swiftc -swift-version 5 -O "$ROOT/Tests/send_hotkey.swift" -o "$SEND_HK" -Xcc -ivfsoverlay -Xcc "$VFS_DIR/overlay.yaml" -framework Cocoa -framework Carbon; then
  fail "send_hotkey 测试辅助工具编译失败"
else
  # 子组 1：hotkey="control+option+space" → ⌃⌥Space 生效，旧默认 ⌥⌘Q 让位不再触发
  stop_all_app
  printf '%s\n' '{"startHidden": false, "hotkey": "control+option+space"}' > "$USER_CFG"
  open -a "$APP_BUNDLE" --args --daemon
  sleep 1.4
  PID_H1=$("$CHECK" pids | awk '{print $1}')
  if [ -n "$PID_H1" ] && tail -n 25 "$LOG" | grep -q "RegisterEventHotKey(⌃⌥Space)=0"; then
    pass "自定义快捷键 control+option+space 解析并注册成功（显示为 ⌃⌥Space）"
  else
    fail "自定义快捷键未注册成功: $(tail -n 6 "$LOG")"
  fi
  "$SEND_HK" 49 ctrl opt   # 49 = Space
  sleep 0.8
  is_black && pass "按自定义快捷键 ⌃⌥Space 成功进入黑屏" || fail "按 ⌃⌥Space 未进入黑屏: $(detail_black)"
  "$SEND_HK" 49 ctrl opt
  sleep 0.8
  is_restored && pass "黑屏下再按自定义快捷键 ⌃⌥Space 成功恢复显示" || fail "按 ⌃⌥Space 未恢复: $(detail_restored)"
  # 验证旧默认 ⌥⌘Q 不再触发（只发送 ⌥⌘Q 组合键，无文本污染）
  "$SEND_HK" 12 cmd opt    # 12 = Q
  sleep 0.8
  is_restored && pass "已自定义快捷键后，旧默认 ⌥⌘Q 不再触发切换" || fail "旧默认 ⌥⌘Q 仍触发了黑屏（不应触发）"
  "$APP_BIN" --off >/dev/null 2>&1 || true

  # 子组 2：别名写法 hotkey="alt+cmd+p" → ⌥⌘P 生效
  stop_all_app
  printf '%s\n' '{"startHidden": false, "hotkey": "alt+cmd+p"}' > "$USER_CFG"
  open -a "$APP_BUNDLE" --args --daemon
  sleep 1.4
  if tail -n 25 "$LOG" | grep -q "RegisterEventHotKey(⌥⌘P)=0"; then
    pass "修饰键别名 alt+cmd+p 正确解析注册为 ⌥⌘P"
  else
    fail "别名写法解析失败: $(tail -n 6 "$LOG")"
  fi
  "$SEND_HK" 35 cmd opt    # 35 = P
  sleep 0.8
  is_black && pass "按别名对应快捷键 ⌥⌘P 成功进入黑屏" || fail "按 ⌥⌘P 未进入黑屏"
  "$APP_BIN" --off >/dev/null 2>&1 || true
  sleep 0.4

  # 子组 3：危险配置「裸字母无修饰键」自动回退默认 ⌥⌘Q（不发送裸 q 到前台，靠热键注册日志与 ⌥⌘Q 实测双重验证）
  stop_all_app
  printf '%s\n' '{"startHidden": false, "hotkey": "q"}' > "$USER_CFG"
  open -a "$APP_BUNDLE" --args --daemon
  sleep 1.4
  if tail -n 25 "$LOG" | grep -q "已回退默认快捷键" && tail -n 25 "$LOG" | grep -q "RegisterEventHotKey(⌥⌘Q)=0"; then
    pass "无修饰键配置 hotkey=\"q\" 被拒绝并安全回退默认 ⌥⌘Q（防打字误触）"
  else
    fail "无修饰键配置未按预期回退: $(tail -n 8 "$LOG")"
  fi
  "$SEND_HK" 12 cmd opt
  sleep 0.8
  is_black && pass "回退后默认快捷键 ⌥⌘Q 仍可正常进入黑屏" || fail "回退后 ⌥⌘Q 未能黑屏"
  "$APP_BIN" --off >/dev/null 2>&1 || true
  sleep 0.4

  # 子组 4：未知键名自动回退默认 ⌥⌘Q
  stop_all_app
  printf '%s\n' '{"startHidden": false, "hotkey": "cmd+notarealkey"}' > "$USER_CFG"
  open -a "$APP_BUNDLE" --args --daemon
  sleep 1.4
  if tail -n 25 "$LOG" | grep -q "无法识别的按键" && tail -n 25 "$LOG" | grep -q "RegisterEventHotKey(⌥⌘Q)=0"; then
    pass "未知键名配置 hotkey=\"cmd+notarealkey\" 被拒绝并安全回退默认 ⌥⌘Q"
  else
    fail "未知键名配置未回退: $(tail -n 8 "$LOG")"
  fi
  "$SEND_HK" 12 cmd opt
  sleep 0.8
  is_black && pass "未知键名回退后 ⌥⌘Q 实测可进入黑屏" || fail "未知键名回退后 ⌥⌘Q 不可黑屏"
  "$APP_BIN" --off >/dev/null 2>&1 || true
  sleep 0.4
fi

rm -f "$USER_CFG"
stop_all_app

echo
echo "== 汇总 =="
touch /tmp/lx_reg_done
echo "PASS=$PASS FAIL=$FAIL"
if [ -f /tmp/lx_reg_done.fired ]; then
  echo "警告：外层 150s 看门狗曾触发！"
fi
# 清理测试生成的临时标记（保留 lxcheck 编译产物供复用）
rm -f /tmp/lx_reg_done /tmp/lx_reg_done.fired /tmp/lx_tc07_done

if [ "$FAIL" -gt 0 ]; then exit 1; fi
exit 0
