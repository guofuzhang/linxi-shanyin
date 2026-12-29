import Cocoa
import Carbon

// 测试辅助工具：向系统会话发送一组合成快捷键（用于自动化测试自定义全局热键）
// 用法: send_hotkey <keyCode十进制> [cmd] [opt] [ctrl] [shift]
// 示例: send_hotkey 49 ctrl opt   （发送 ⌃⌥Space，空格键码 49）
let args = CommandLine.arguments
guard args.count >= 2, let kc = UInt32(args[1]) else {
    print("usage: send_hotkey <keyCode> [cmd] [opt] [ctrl] [shift]")
    exit(2)
}

var flags: CGEventFlags = []
for f in args.dropFirst(2) {
    switch f.lowercased() {
    case "cmd", "command": flags.insert(.maskCommand)
    case "opt", "alt", "option": flags.insert(.maskAlternate)
    case "ctrl", "control": flags.insert(.maskControl)
    case "shift": flags.insert(.maskShift)
    default: break
    }
}

for down in [true, false] {
    if let ev = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kc), keyDown: down) {
        ev.flags = flags
        ev.post(tap: .cgSessionEventTap)
    }
    usleep(60_000)
}
