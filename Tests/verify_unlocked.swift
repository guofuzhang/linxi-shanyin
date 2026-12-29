import Cocoa
import Carbon
import Darwin

// 解锁桌面状态下的端到端闭环验证（黑盒外部测试，与被测 App 完全独立）：
// 1) 测试窗口固定建在主屏（内置屏）正中央，避免多显示器坐标混淆；
// 2) 发送合成 ⌥⌘Q -> 验证全局热键触发进入黑屏；
// 3) 黑屏下截图验证能看到红色测试窗口 + 模拟鼠标点击按钮验证穿透命中；
// 4) 黑屏下再次发送 ⌥⌘Q -> 验证快捷键恢复亮屏；
// 全程挂看门狗，任何异常自动恢复屏幕。

typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias SetB = @convention(c) (CGDirectDisplayID, Float) -> Int32
let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
let getB: GetB? = ds.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetB.self) }
let setB: SetB? = ds.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetB.self) }

let mainD = CGMainDisplayID()
func builtinBrightness() -> Float {
    var b: Float = -1
    if let getB = getB { _ = getB(mainD, &b) }
    return b
}
func mainGammaMax() -> Float {
    var a: Float = 0, b: Float = 0, c: Float = 0, d: Float = 0, e: Float = 0, f: Float = 0, g: Float = 0, h: Float = 0, i: Float = 0
    CGGetDisplayTransferByFormula(mainD, &a, &b, &c, &d, &e, &f, &g, &h, &i)
    return b
}
func forceRestore() {
    CGDisplayRestoreColorSyncSettings()
    for d in [mainD] where CGDisplayIsBuiltin(d) != 0 { _ = setB?(d, origB) }
}

var passCount = 0, failCount = 0
func check(_ cond: Bool, _ name: String, _ detail: String = "") {
    if cond { passCount += 1; print("  [PASS] \(name) \(detail)") }
    else { failCount += 1; print("  [FAIL] \(name) \(detail)") }
    fflush(stdout)
}

// 先检查锁屏状态：锁屏下 loginwindow 拦截键盘与窗口，绝不产出假测试结论
var locked = 0
if let s = CGSessionCopyCurrentDictionary() as? [String: Any] {
    locked = (s["CGSSessionScreenIsLocked"] as? Int) ?? 0
}
if locked != 0 {
    print("当前 Mac 屏幕处于【锁屏状态】。")
    print("锁屏界面（loginwindow）会独占键盘并隐藏普通窗口，无法进行真实点击与快捷键验证。")
    print("请先解锁屏幕（输入密码或 Touch ID），然后再双击本脚本。")
    exit(2)
}

let origB = builtinBrightness()
let origGamma = mainGammaMax()
print("当前未锁屏，基线亮度=\(origB)，主屏 gammaMax=\(origGamma)")

// 看门狗子进程（用自身二进制带 --wd 模式运行）
if let idx = CommandLine.arguments.firstIndex(of: "--wd"), idx + 1 < CommandLine.arguments.count {
    let b0 = Float(CommandLine.arguments[idx + 1]) ?? origB
    usleep(18_000_000)
    CGDisplayRestoreColorSyncSettings()
    if let setB = setB { _ = setB(mainD, b0) }
    exit(0)
}
// 启动独立看门狗
let selfPath = CommandLine.arguments[0]
let wdProc = Process()
wdProc.executableURL = URL(fileURLWithPath: selfPath.hasPrefix("/") ? selfPath : FileManager.default.currentDirectoryPath + "/" + selfPath)
wdProc.arguments = ["--wd", String(origB)]
try? wdProc.run()

// 启动被测 App 到待命态（用原生进程列表找 PID 发 SIGTERM 清理旧实例，不依赖可能受权限限制的 pkill）
func terminateRunningApp() {
    for app in NSWorkspace.shared.runningApplications {
        let isTarget = app.bundleIdentifier == "com.linxi.shanyin" || app.executableURL?.lastPathComponent == "LinXiShanYin"
        if isTarget {
            let pid = pid_t(app.processIdentifier)
            kill(pid, SIGTERM)
        }
    }
    usleep(900_000)
}
let appBundle = "/Applications/林溪闪隐.app"
let appBin = appBundle + "/Contents/MacOS/LinXiShanYin"
terminateRunningApp()

let openP = Process()
openP.executableURL = URL(fileURLWithPath: "/usr/bin/open")
openP.arguments = ["-a", appBundle, "--args", "--daemon"]
try? openP.run()
openP.waitUntilExit()
usleep(1_500_000)

let appIsRunning = !NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.linxi.shanyin" }.isEmpty
check(appIsRunning && mainGammaMax() > 0.5, "被测 App 已启动且处于待命亮屏状态")

// 测试目标窗口与按钮
final class TestTarget: NSObject {
    var win: NSWindow!
    var btn: NSButton!
    var clicks = 0
    @objc func onClick() { clicks += 1; print("  -> 测试按钮被点击，累计 clicks=\(clicks)") }
    func setup() {
        let rect = NSRect(x: 0, y: 0, width: 380, height: 260)
        win = NSWindow(contentRect: rect, styleMask: [.titled], backing: .buffered, defer: false)
        win.title = "LX Unlock Verification Target"
        let content = NSView(frame: rect)
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor(red: 1, green: 0, blue: 0, alpha: 1).cgColor
        btn = NSButton(frame: NSRect(x: 90, y: 90, width: 200, height: 70))
        btn.title = "ClickTarget"
        btn.bezelStyle = .rounded
        btn.target = self
        btn.action = #selector(onClick)
        content.addSubview(btn)
        win.contentView = content
        // 放到主屏正中央（Cocoa 主屏原点在左下角）
        let mf = NSScreen.screens[0].frame
        let cx = mf.origin.x + (mf.size.width - rect.size.width) / 2
        let cy = mf.origin.y + (mf.size.height - rect.size.height) / 2
        win.setFrameOrigin(NSPoint(x: cx, y: cy))
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func buttonScreenCGPoint() -> CGPoint {
        let ptInWin = btn.convert(NSPoint(x: btn.bounds.midX, y: btn.bounds.midY), to: nil)
        let cocoaScreen = win.convertPoint(toScreen: ptInWin)
        let primaryH = NSScreen.screens[0].frame.height
        return CGPoint(x: cocoaScreen.x, y: primaryH - cocoaScreen.y)
    }
}

let target = TestTarget()
target.setup()
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))

func sendHotkey() {
    for down in [true, false] {
        if let ev = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_Q), keyDown: down) {
            ev.flags = [.maskCommand, .maskAlternate]
            ev.post(tap: .cgSessionEventTap)
        }
        usleep(60_000)
    }
}

func sendClick(at pt: CGPoint) {
    CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cgSessionEventTap)
    usleep(60_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cgSessionEventTap)
    usleep(80_000)
    CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)?.post(tap: .cgSessionEventTap)
}

func countRedPixels() -> Int {
    let tmp = "/tmp/lx_verify_shot_\(ProcessInfo.processInfo.processIdentifier).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", tmp]
    try? p.run()
    p.waitUntilExit()
    defer { try? FileManager.default.removeItem(atPath: tmp) }
    guard let img = NSImage(contentsOfFile: tmp), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return -1 }
    var hits = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 2) {
            if let c = rep.colorAt(x: x, y: y), c.redComponent > 0.85, c.greenComponent < 0.2, c.blueComponent < 0.2 {
                hits += 4
            }
        }
    }
    return hits
}

// 第一次按 ⌥⌘Q 进入黑屏
print("发送合成快捷键 ⌥⌘Q 进入黑屏...")
sendHotkey()
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
let enteredBlack = mainGammaMax() < 0.001 && builtinBrightness() < 0.001
check(enteredBlack, "按 ⌥⌘Q 后全局热键触发并进入黑屏", "gammaMax=\(mainGammaMax()) bright=\(builtinBrightness())")

if !enteredBlack {
    // 可能合成按键未送达（比如权限），退化为信号进入黑屏以继续测点击穿透，并在结果中如实记录
    print("  [提示] 合成按键未触发黑屏，先用信号进入黑屏以继续验证截图与点击穿透。")
    if let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.linxi.shanyin" })?.processIdentifier {
        kill(pid, SIGUSR1)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
    }
}

let redCount = countRedPixels()
check(redCount > 30_000, "黑屏时截图能看到测试红窗口（豆包视觉不受影响）", "估算纯红像素数=\(redCount)")

let pt = target.buttonScreenCGPoint()
sendClick(at: pt)
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
check(target.clicks >= 1, "黑屏时模拟鼠标坐标点击穿透命中真实窗口按钮", "坐标=\(pt), 点击次数=\(target.clicks)")

// 黑屏下按 ⌥⌘Q 恢复
print("黑屏下再次发送快捷键 ⌥⌘Q 恢复屏幕...")
sendHotkey()
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.9))
let hotkeyRestored = (mainGammaMax() > 0.99 && abs(builtinBrightness() - origB) < 0.01)
if !hotkeyRestored {
    print("  [兜底] 快捷键未触发恢复，立即通过信号恢复屏幕保证安全。")
    if let pid = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == "com.linxi.shanyin" })?.processIdentifier {
        kill(pid, SIGUSR2)
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.8))
    }
}
check(hotkeyRestored, "黑屏下按 ⌥⌘Q 快捷键成功恢复显示", "hotkeyRestored=\(hotkeyRestored)")
let screenNowOK = (mainGammaMax() > 0.99 && abs(builtinBrightness() - origB) < 0.01)
check(screenNowOK, "屏幕当前亮度与色彩已复原", "gammaMax=\(mainGammaMax()) bright=\(builtinBrightness())")

// 恢复后再点一次按钮，验证桌面完全恢复正常交互
sendClick(at: target.buttonScreenCGPoint())
RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.4))
check(target.clicks >= 2, "恢复后测试按钮仍可正常点击", "点击次数=\(target.clicks)")

target.win.orderOut(nil)
target.win.close()

// 清理：先恢复所有显示参数至基线，再把被测 App 恢复为后台待命状态（复验后可直接按 ⌥⌘Q 使用）
terminateRunningApp()
forceRestore()
CGDisplayRestoreColorSyncSettings()
_ = setB?(mainD, origB)

let openStandby = Process()
openStandby.executableURL = URL(fileURLWithPath: "/usr/bin/open")
openStandby.arguments = ["-a", appBundle, "--args", "--daemon"]
try? openStandby.run()
openStandby.waitUntilExit()
usleep(1_200_000)
let standbyOK = !NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "com.linxi.shanyin" }.isEmpty && mainGammaMax() > 0.99
check(standbyOK, "复验收尾：林溪闪隐已恢复为后台待命（无图标），可直接按 ⌥⌘Q 使用")

if wdProc.isRunning { wdProc.terminate() }

print("\n解锁态闭环验证结果：PASS=\(passCount) FAIL=\(failCount)")
exit(failCount > 0 ? 1 : 0)
