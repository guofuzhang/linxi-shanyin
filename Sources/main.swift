import Cocoa
import Carbon
import IOKit.pwr_mgt
import Darwin

// MARK: - 私有亮度接口（DisplayServices，动态加载，不存在时自动降级仅用伽马压黑）

private typealias GetBrightnessFunc = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
private typealias SetBrightnessFunc = @convention(c) (CGDirectDisplayID, Float) -> Int32

private final class Backlight {
    static let shared = Backlight()
    private let handle: UnsafeMutableRawPointer? = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private let getFunc: GetBrightnessFunc?
    private let setFunc: SetBrightnessFunc?

    private init() {
        if let h = handle {
            if let s = dlsym(h, "DisplayServicesGetBrightness") {
                getFunc = unsafeBitCast(s, to: GetBrightnessFunc.self)
            } else { getFunc = nil }
            if let s = dlsym(h, "DisplayServicesSetBrightness") {
                setFunc = unsafeBitCast(s, to: SetBrightnessFunc.self)
            } else { setFunc = nil }
        } else {
            getFunc = nil
            setFunc = nil
        }
    }

    func get(_ d: CGDirectDisplayID) -> Float? {
        guard let getFunc = getFunc else { return nil }
        var v: Float = -1
        let r = getFunc(d, &v)
        return r == 0 ? v : nil
    }

    @discardableResult
    func set(_ d: CGDirectDisplayID, _ value: Float) -> Bool {
        guard let setFunc = setFunc else { return false }
        return setFunc(d, value) == 0
    }
}

// MARK: - 显示参数结构

private struct GammaParams: Codable {
    var rMin: Float, rMax: Float, rG: Float
    var gMin: Float, gMax: Float, gG: Float
    var bMin: Float, bMax: Float, bG: Float
}

private struct DisplayBackup: Codable {
    var displayID: UInt32
    var builtin: Bool
    var gamma: GammaParams
    var brightness: Float?
}

private func readGamma(_ d: CGDirectDisplayID) -> GammaParams {
    var p = GammaParams(rMin: 0, rMax: 1, rG: 1, gMin: 0, gMax: 1, gG: 1, bMin: 0, bMax: 1, bG: 1)
    CGGetDisplayTransferByFormula(d, &p.rMin, &p.rMax, &p.rG, &p.gMin, &p.gMax, &p.gG, &p.bMin, &p.bMax, &p.bG)
    return p
}

private func writeGamma(_ d: CGDirectDisplayID, _ p: GammaParams) {
    CGSetDisplayTransferByFormula(d, p.rMin, p.rMax, p.rG, p.gMin, p.gMax, p.gG, p.bMin, p.bMax, p.bG)
}

private func activeDisplays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(32, nil, &count)
    guard count > 0 else { return [CGMainDisplayID()] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids
}

// MARK: - 配置

private struct Config {
    var strictMode: Bool = false          // 拦截物理键鼠（默认关；需辅助功能权限）
    var startHidden: Bool = true          // 首次启动 App 是否立即黑屏（默认开，符合“打开即黑”）
    var quitOnRestore: Bool = false       // 恢复屏幕后是否退出进程（默认否：后台待命，方便再按快捷键切换）
    var autoRestoreMinutes: Double = 0    // 黑屏最长持续分钟数，0 表示不自动恢复
    var hotkey: String = "option+command+q" // 自定义切换快捷键（至少含一个修饰键 + 一个主键）

    static func load() -> Config {
        var c = Config()
        let path = (NSHomeDirectory() as NSString).appendingPathComponent(".linxi-shanyin.json")
        if let data = FileManager.default.contents(atPath: path),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let v = obj["strictMode"] as? Bool { c.strictMode = v }
            if let v = obj["startHidden"] as? Bool { c.startHidden = v }
            if let v = obj["quitOnRestore"] as? Bool { c.quitOnRestore = v }
            if let v = obj["autoRestoreMinutes"] as? Double { c.autoRestoreMinutes = v }
            else if let v = obj["autoRestoreMinutes"] as? Int { c.autoRestoreMinutes = Double(v) }
            if let v = obj["hotkey"] as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                c.hotkey = v
            }
        }
        return c
    }
}

// MARK: - 快捷键解析与校验（默认 ⌥⌘Q；支持别名与符号写法，非法配置自动回退默认防锁死）

private struct HotkeySpec {
    var keyCode: UInt32
    var carbonMods: UInt32
    var eventFlags: CGEventFlags
    var display: String   // 标准顺序符号：⌃⌥⇧⌘ + 主键名，例如 ⌥⌘Q、⌃⌥Space
}

private func defaultHotkeySpec() -> HotkeySpec {
    HotkeySpec(keyCode: UInt32(kVK_ANSI_Q), carbonMods: UInt32(cmdKey) | UInt32(optionKey),
               eventFlags: [.maskCommand, .maskAlternate], display: "⌥⌘Q")
}

private func parseHotkey(_ raw: String) -> (spec: HotkeySpec, error: String?) {
    let fallback = defaultHotkeySpec()
    // 支持 “option+command+q” / “ctrl+opt+space” / “⌥⌘Q” / “⌃⌥ 空格” 等写法
    var norm = raw.lowercased()
    for (sym, word) in [("⌘", "+command+"), ("⌥", "+option+"), ("⌃", "+control+"), ("⇧", "+shift+")] {
        norm = norm.replacingOccurrences(of: sym, with: word)
    }
    norm = norm.replacingOccurrences(of: " ", with: "+")
    let tokens = norm.split(separator: "+").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }

    var hasCmd = false, hasOpt = false, hasCtrl = false, hasShift = false
    var foundKey: (code: UInt32, label: String)? = nil

    var keyMap: [String: (UInt32, String)] = [:]
    let ansiLetters: [(String, Int)] = [
        ("a", kVK_ANSI_A), ("b", kVK_ANSI_B), ("c", kVK_ANSI_C), ("d", kVK_ANSI_D), ("e", kVK_ANSI_E),
        ("f", kVK_ANSI_F), ("g", kVK_ANSI_G), ("h", kVK_ANSI_H), ("i", kVK_ANSI_I), ("j", kVK_ANSI_J),
        ("k", kVK_ANSI_K), ("l", kVK_ANSI_L), ("m", kVK_ANSI_M), ("n", kVK_ANSI_N), ("o", kVK_ANSI_O),
        ("p", kVK_ANSI_P), ("q", kVK_ANSI_Q), ("r", kVK_ANSI_R), ("s", kVK_ANSI_S), ("t", kVK_ANSI_T),
        ("u", kVK_ANSI_U), ("v", kVK_ANSI_V), ("w", kVK_ANSI_W), ("x", kVK_ANSI_X), ("y", kVK_ANSI_Y), ("z", kVK_ANSI_Z)
    ]
    for (name, code) in ansiLetters { keyMap[name] = (UInt32(code), name.uppercased()) }
    let ansiDigits: [(String, Int)] = [
        ("0", kVK_ANSI_0), ("1", kVK_ANSI_1), ("2", kVK_ANSI_2), ("3", kVK_ANSI_3), ("4", kVK_ANSI_4),
        ("5", kVK_ANSI_5), ("6", kVK_ANSI_6), ("7", kVK_ANSI_7), ("8", kVK_ANSI_8), ("9", kVK_ANSI_9)
    ]
    for (name, code) in ansiDigits { keyMap[name] = (UInt32(code), name) }

    keyMap["space"] = (UInt32(kVK_Space), "Space"); keyMap["spacebar"] = (UInt32(kVK_Space), "Space"); keyMap["空格"] = (UInt32(kVK_Space), "Space")
    keyMap["return"] = (UInt32(kVK_Return), "Return"); keyMap["enter"] = (UInt32(kVK_Return), "Return"); keyMap["回车"] = (UInt32(kVK_Return), "Return")
    keyMap["tab"] = (UInt32(kVK_Tab), "Tab")
    keyMap["escape"] = (UInt32(kVK_Escape), "Esc"); keyMap["esc"] = (UInt32(kVK_Escape), "Esc")
    keyMap["delete"] = (UInt32(kVK_Delete), "Delete"); keyMap["backspace"] = (UInt32(kVK_Delete), "Delete"); keyMap["退格"] = (UInt32(kVK_Delete), "Delete")
    keyMap["forwarddelete"] = (UInt32(kVK_ForwardDelete), "FwdDel")
    keyMap["-"] = (UInt32(kVK_ANSI_Minus), "-"); keyMap["minus"] = (UInt32(kVK_ANSI_Minus), "-")
    keyMap["="] = (UInt32(kVK_ANSI_Equal), "="); keyMap["equal"] = (UInt32(kVK_ANSI_Equal), "=")
    keyMap["["] = (UInt32(kVK_ANSI_LeftBracket), "["); keyMap["]"] = (UInt32(kVK_ANSI_RightBracket), "]")
    keyMap["\\"] = (UInt32(kVK_ANSI_Backslash), "\\"); keyMap["backslash"] = (UInt32(kVK_ANSI_Backslash), "\\")
    keyMap[";"] = (UInt32(kVK_ANSI_Semicolon), ";"); keyMap["semicolon"] = (UInt32(kVK_ANSI_Semicolon), ";")
    keyMap["'"] = (UInt32(kVK_ANSI_Quote), "'"); keyMap["quote"] = (UInt32(kVK_ANSI_Quote), "'")
    keyMap[","] = (UInt32(kVK_ANSI_Comma), ","); keyMap["comma"] = (UInt32(kVK_ANSI_Comma), ",")
    keyMap["."] = (UInt32(kVK_ANSI_Period), "."); keyMap["period"] = (UInt32(kVK_ANSI_Period), ".")
    keyMap["/"] = (UInt32(kVK_ANSI_Slash), "/"); keyMap["slash"] = (UInt32(kVK_ANSI_Slash), "/")
    keyMap["`"] = (UInt32(kVK_ANSI_Grave), "`"); keyMap["backtick"] = (UInt32(kVK_ANSI_Grave), "`")
    keyMap["up"] = (UInt32(kVK_UpArrow), "Up"); keyMap["down"] = (UInt32(kVK_DownArrow), "Down")
    keyMap["left"] = (UInt32(kVK_LeftArrow), "Left"); keyMap["right"] = (UInt32(kVK_RightArrow), "Right")
    let fKeys: [(String, Int)] = [
        ("f1", kVK_F1), ("f2", kVK_F2), ("f3", kVK_F3), ("f4", kVK_F4), ("f5", kVK_F5), ("f6", kVK_F6),
        ("f7", kVK_F7), ("f8", kVK_F8), ("f9", kVK_F9), ("f10", kVK_F10), ("f11", kVK_F11), ("f12", kVK_F12),
        ("f13", kVK_F13), ("f14", kVK_F14), ("f15", kVK_F15)
    ]
    for (name, code) in fKeys { keyMap[name] = (UInt32(code), name.uppercased()) }

    for t in tokens {
        switch t {
        case "command", "cmd", "commandkey": hasCmd = true
        case "option", "opt", "alt": hasOpt = true
        case "control", "ctrl": hasCtrl = true
        case "shift": hasShift = true
        default:
            if let k = keyMap[t] {
                if foundKey != nil { return (fallback, "只能指定一个主键（多余的主键：\(t)）") }
                foundKey = k
            } else {
                return (fallback, "无法识别的按键或修饰键“\(t)”")
            }
        }
    }

    guard let key = foundKey else { return (fallback, "缺少主键（例如 q、space、p 等）") }
    let modCount = (hasCmd ? 1 : 0) + (hasOpt ? 1 : 0) + (hasCtrl ? 1 : 0) + (hasShift ? 1 : 0)
    guard modCount >= 1 else {
        return (fallback, "未包含任何修饰键（必须至少包含 command/option/control/shift 之一，防止正常打字误触）")
    }

    var carbon: UInt32 = 0
    var evFlags: CGEventFlags = []
    var disp = ""
    // 显示与 macOS 习惯一致：⌃ ⌥ ⇧ ⌘ + 主键
    if hasCtrl { carbon |= UInt32(controlKey); evFlags.insert(.maskControl); disp += "⌃" }
    if hasOpt { carbon |= UInt32(optionKey); evFlags.insert(.maskAlternate); disp += "⌥" }
    if hasShift { carbon |= UInt32(shiftKey); evFlags.insert(.maskShift); disp += "⇧" }
    if hasCmd { carbon |= UInt32(cmdKey); evFlags.insert(.maskCommand); disp += "⌘" }
    disp += key.label

    return (HotkeySpec(keyCode: key.code, carbonMods: carbon, eventFlags: evFlags, display: disp), nil)
}

private var activeHotkey: HotkeySpec = defaultHotkeySpec()

// MARK: - 日志

private let logURL: URL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".linxi-shanyin.log")

private func logLine(_ msg: String) {
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    let line = "\(df.string(from: Date())) \(msg)\n"
    let fm = FileManager.default
    if let attr = try? fm.attributesOfItem(atPath: logURL.path),
       let size = attr[.size] as? UInt64, size > 1_048_576 {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
        return
    }
    if fm.fileExists(atPath: logURL.path) {
        if let fh = try? FileHandle(forWritingTo: logURL) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            if let d = line.data(using: .utf8) { try? fh.write(contentsOf: d) }
        }
    } else {
        try? line.write(to: logURL, atomically: true, encoding: .utf8)
    }
}

private let supportDir: URL = {
    let u = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/LinXiShanYin", isDirectory: true)
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}()
private let backupURL = supportDir.appendingPathComponent("display-backup.json")

private func saveBackup(_ items: [DisplayBackup]) {
    if items.isEmpty {
        try? FileManager.default.removeItem(at: backupURL)
    } else if let data = try? JSONEncoder().encode(items) {
        try? data.write(to: backupURL, options: .atomic)
    }
}

private func readSavedBackup() -> [DisplayBackup] {
    guard let data = try? Data(contentsOf: backupURL),
          let arr = try? JSONDecoder().decode([DisplayBackup].self, from: data) else { return [] }
    return arr
}

// MARK: - 独立显示恢复（供 --restore 或异常退出后的下次启动调用）

private func forceRestoreDisplaySystemWide(reason: String) {
    let saved = readSavedBackup()
    CGDisplayRestoreColorSyncSettings()
    let savedByID = Dictionary(uniqueKeysWithValues: saved.map { ($0.displayID, $0) })

    for d in activeDisplays() {
        if let item = savedByID[d] {
            writeGamma(d, item.gamma)
        }
        if CGDisplayIsBuiltin(d) != 0 {
            let targetB: Float
            if let b = savedByID[d]?.brightness, b > 0.01 {
                targetB = b
            } else if let cur = Backlight.shared.get(d), cur < 0.01 {
                targetB = 0.5 // 无备份且当前背光为 0 时，恢复到可见的 50%
            } else {
                targetB = -1
            }
            if targetB > 0 { _ = Backlight.shared.set(d, targetB) }
        }
    }
    try? FileManager.default.removeItem(at: backupURL)
    logLine("[RESTORE] 执行系统级恢复 (\(reason))")
}


// MARK: - 严格模式事件拦截（默认关闭；只拦物理硬件输入，放行合成事件与当前生效快捷键）

private let tapCallback: CGEventTapCallBack = { _, type, event, _ -> Unmanaged<CGEvent>? in
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = AppDelegate.shared?.eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }
    // 永远放行当前生效快捷键（默认 ⌥⌘Q，支持配置自定义），确保任何情况下都能恢复屏幕
    if type == .keyDown || type == .keyUp {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let flags = event.flags
        if keyCode == Int64(activeHotkey.keyCode) && flags.contains(activeHotkey.eventFlags) {
            return Unmanaged.passUnretained(event)
        }
    }
    // kCGEventSourceStateHIDSystemState = 1 代表物理键盘鼠标产生的硬件事件；合成注入事件为其他值，放行
    let srcState = event.getIntegerValueField(.eventSourceStateID)
    if srcState == 1 {
        return nil
    }
    return Unmanaged.passUnretained(event)
}

// MARK: - 主 App

final class AppDelegate: NSObject, NSApplicationDelegate {
    static weak var shared: AppDelegate?

    private let config = Config.load()
    private var isHiddenMode = false
    private var enteredAt: Date?

    // 会话内保存的原始参数（只在未压黑时首次采集，绝不被 0 覆盖）
    private var savedGamma: [CGDirectDisplayID: GammaParams] = [:]
    private var savedBrightness: [CGDirectDisplayID: Float] = [:]

    private var holdTimer: Timer?
    private var hotkeyRef: EventHotKeyRef?
    private var hotkeyHandlerRef: EventHandlerRef?
    var eventTap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var displayAssertion: IOPMAssertionID = 0
    private var systemAssertion: IOPMAssertionID = 0

    private var signalSources: [DispatchSourceSignal] = []
    private var selfTestingHandler = false
    private(set) var selfTestHandlerReached = false
    private var keeperProcess: Process?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        ProcessInfo.processInfo.disableAutomaticTermination("LinXiShanYin stays resident")
        ProcessInfo.processInfo.disableSuddenTermination()

        // 若上次异常退出（如 kill -9）留下备份文件，先恢复现场，确保干净启动
        if FileManager.default.fileExists(atPath: backupURL.path) {
            forceRestoreDisplaySystemWide(reason: "启动自检发现上次异常退出残留")
            savedGamma.removeAll()
            savedBrightness.removeAll()
        }

        let parsed = parseHotkey(config.hotkey)
        activeHotkey = parsed.spec
        if let err = parsed.error {
            logLine("[HOTKEY] 配置 hotkey=\"\(config.hotkey)\" 无效：\(err)；已回退默认快捷键 ⌥⌘Q")
        }

        setupHotkey()
        setupSignalHandlers()
        setupWorkspaceObservers()
        registerDisplayCallback()

        // 先做 Carbon 事件链路自检（只验证回调能到达，不改变屏幕状态）
        runHotkeyHandlerSelfTest()

        // 启动参数处理：--daemon 不立即黑屏；默认 startHidden=true 立即黑屏
        let args = CommandLine.arguments
        let startNow: Bool
        if args.contains("--daemon") {
            startNow = false
        } else if args.contains("--on") || args.contains("--toggle") {
            startNow = true
        } else {
            startNow = config.startHidden
        }
        logLine("[START] 林溪闪隐已启动 pid=\(ProcessInfo.processInfo.processIdentifier), startHidden=\(startNow), strictMode=\(config.strictMode)")

        if startNow {
            enterBlackMode(source: "启动即黑")
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        leaveBlackMode(source: "应用退出清理")
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        toggle(source: "再次打开 App 图标")
        return true
    }

    // MARK: 全局热键（默认 ⌥⌘Q，可通过配置文件 hotkey 字段自定义）

    private func setupHotkey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let hkDisplay = activeHotkey.display
        let handler: EventHandlerUPP = { _, _, _ -> OSStatus in
            DispatchQueue.main.async {
                guard let app = AppDelegate.shared else { return }
                if app.selfTestingHandler {
                    app.selfTestHandlerReached = true
                    return
                }
                app.toggle(source: "快捷键 \(activeHotkey.display)")
            }
            return noErr
        }
        let err1 = InstallEventHandler(GetApplicationEventTarget(), handler, 1, &spec, nil, &hotkeyHandlerRef)
        let hotID = EventHotKeyID(signature: OSType(0x4C585359), id: 1)
        let err2 = RegisterEventHotKey(activeHotkey.keyCode, activeHotkey.carbonMods, hotID, GetApplicationEventTarget(), 0, &hotkeyRef)
        logLine("[HOTKEY] InstallEventHandler=\(err1), RegisterEventHotKey(\(hkDisplay))=\(err2), keyCode=\(activeHotkey.keyCode), carbonMods=\(activeHotkey.carbonMods), 配置值=\(config.hotkey)")
        if err2 != noErr {
            logLine("[HOTKEY] 警告：\(hkDisplay) 注册失败（错误码 \(err2)），可能被系统或其他应用占用，请修改 hotkey 配置，或使用 --off / --restore 远程恢复")
        }
    }

    private func runHotkeyHandlerSelfTest() {
        selfTestingHandler = true
        selfTestHandlerReached = false
        var ev: EventRef?
        let cErr = CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), GetCurrentEventTime(), 0, &ev)
        if cErr == noErr, let event = ev {
            let sErr = SendEventToEventTarget(event, GetApplicationEventTarget())
            logLine("[HOTKEY] 内部事件链路自检 SendEventToEventTarget=\(sErr)")
            ReleaseEvent(event)
        }
        // 回调 dispatch 到主队列，等下一个 runloop 确认结果
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self = self else { return }
            self.selfTestingHandler = false
            logLine("[HOTKEY] 内部事件链路自检结果 reached=\(self.selfTestHandlerReached)")
            logLine("[START] 启动自检完成 hotkeySelfTest=\(self.selfTestHandlerReached)")
        }
    }

    // MARK: 信号与远程命令控制

    private func setupSignalHandlers() {
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)
        signal(SIGHUP, SIG_IGN)
        signal(SIGUSR1, SIG_IGN)
        signal(SIGUSR2, SIG_IGN)

        func addSource(_ sig: Int32, _ handler: @escaping () -> Void) {
            let src = DispatchSource.makeSignalSource(signal: sig, queue: DispatchQueue.main)
            src.setEventHandler(handler: handler)
            src.resume()
            self.signalSources.append(src)
        }
        addSource(SIGUSR1) { [weak self] in self?.toggle(source: "SIGUSR1 信号") }
        addSource(SIGUSR2) { [weak self] in self?.leaveBlackMode(source: "SIGUSR2 恢复信号") }
        for s in [SIGTERM, SIGINT, SIGHUP] {
            addSource(s) { [weak self] in
                logLine("[EXIT] 收到退出信号 \(s)，先恢复显示再退出")
                self?.leaveBlackMode(source: "退出信号")
                exit(0)
            }
        }
    }

    private func setupWorkspaceObservers() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            nc.addObserver(self, selector: #selector(systemDidWake(_:)), name: name, object: nil)
        }
    }

    private func registerDisplayCallback() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        CGDisplayRegisterReconfigurationCallback({ _, _, userInfo in
            guard let userInfo = userInfo else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(userInfo).takeUnretainedValue()
            DispatchQueue.main.async { me.reapplyIfNeeded(source: "显示器配置变化") }
        }, ctx)
    }

    @objc private func systemDidWake(_ note: Notification) {
        reapplyIfNeeded(source: "唤醒/会话恢复")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.reapplyIfNeeded(source: "唤醒延迟补偿")
        }
    }

    private func reapplyIfNeeded(source: String) {
        guard isHiddenMode else { return }
        applyBlackNow()
        logLine("[BLACK] 因「\(source)」重新应用压黑")
    }

    // MARK: 黑屏控制

    func toggle(source: String) {
        if isHiddenMode {
            leaveBlackMode(source: source)
        } else {
            enterBlackMode(source: source)
        }
    }

    private func collectNewDisplaysIfNeeded() {
        var backupList: [DisplayBackup] = []
        for d in activeDisplays() {
            if savedGamma[d] == nil {
                // 第一次见这台显示器，读取其真实原始伽马参数（保证不是被压黑后的 0）
                savedGamma[d] = readGamma(d)
            }
            if CGDisplayIsBuiltin(d) != 0 && savedBrightness[d] == nil {
                let b = Backlight.shared.get(d)
                savedBrightness[d] = b
            }
        }
        for d in activeDisplays() {
            if let g = savedGamma[d] {
                backupList.append(DisplayBackup(displayID: d, builtin: CGDisplayIsBuiltin(d) != 0, gamma: g, brightness: savedBrightness[d]))
            }
        }
        saveBackup(backupList)
    }

    func enterBlackMode(source: String) {
        guard !isHiddenMode else {
            applyBlackNow()
            return
        }
        collectNewDisplaysIfNeeded()
        isHiddenMode = true
        enteredAt = Date()

        acquirePowerAssertions()
        if config.strictMode {
            enableStrictEventTap()
        }
        applyBlackNow()

        holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, self.isHiddenMode else { return }
            self.applyBlackNow()
            if self.config.autoRestoreMinutes > 0, let start = self.enteredAt,
               Date().timeIntervalSince(start) >= self.config.autoRestoreMinutes * 60 {
                self.leaveBlackMode(source: "达到自动恢复时长 \(self.config.autoRestoreMinutes) 分钟")
            }
        }
        startKeeper()
        logLine("[BLACK] 进入黑屏隐身，来源：\(source)，显示器数：\(savedGamma.count)，备份文件已写入")
    }

    func leaveBlackMode(source: String) {
        guard isHiddenMode else { return }
        isHiddenMode = false
        holdTimer?.invalidate()
        holdTimer = nil
        stopKeeper()

        // 恢复所有曾压黑显示器的原始伽马与背光
        CGDisplayRestoreColorSyncSettings()
        for (d, g) in savedGamma {
            writeGamma(d, g)
        }
        for (d, b) in savedBrightness {
            _ = Backlight.shared.set(d, b)
        }
        savedGamma.removeAll()
        savedBrightness.removeAll()
        try? FileManager.default.removeItem(at: backupURL)

        releasePowerAssertions()
        disableStrictEventTap()
        logLine("[BLACK] 退出黑屏，恢复正常显示，来源：\(source)，quitOnRestore=\(config.quitOnRestore)")

        if config.quitOnRestore && source.contains("快捷键") {
            exit(0)
        }
    }

    private func applyBlackNow() {
        guard isHiddenMode else { return }
        // 处理新接入但尚未备份的显示器
        for d in activeDisplays() where savedGamma[d] == nil {
            collectNewDisplaysIfNeeded()
            break
        }
        for d in activeDisplays() {
            CGSetDisplayTransferByFormula(d, 0, 0, 1, 0, 0, 1, 0, 0, 1)
            if CGDisplayIsBuiltin(d) != 0 {
                _ = Backlight.shared.set(d, 0.0)
            }
        }
    }

    private func acquirePowerAssertions() {
        if displayAssertion == 0 {
            IOPMAssertionCreateWithName("PreventUserIdleDisplaySleep" as CFString, IOPMAssertionLevel(255), "LinXiShanYin black mode" as CFString, &displayAssertion)
        }
        if systemAssertion == 0 {
            IOPMAssertionCreateWithName("PreventUserIdleSystemSleep" as CFString, IOPMAssertionLevel(255), "LinXiShanYin keep working" as CFString, &systemAssertion)
        }
        logLine("[POWER] 防睡眠断言 display=\(displayAssertion), system=\(systemAssertion)")
    }

    private func releasePowerAssertions() {
        if displayAssertion != 0 { IOPMAssertionRelease(displayAssertion); displayAssertion = 0 }
        if systemAssertion != 0 { IOPMAssertionRelease(systemAssertion); systemAssertion = 0 }
    }

    // MARK: 独立看门狗（keeper）：主进程被 kill -9 或崩溃时，0.3~1 秒内自动恢复全部显示器并自行退出

    private func startKeeper() {
        stopKeeper()
        let exePath: String = {
            if let p = Bundle.main.executablePath, p.hasSuffix("LinXiShanYin") { return p }
            let arg0 = CommandLine.arguments[0]
            return (arg0 as NSString).isAbsolutePath ? arg0 : FileManager.default.currentDirectoryPath + "/" + arg0
        }()
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: exePath)
        proc.arguments = ["--keeper", String(ProcessInfo.processInfo.processIdentifier)]
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
            keeperProcess = proc
            logLine("[KEEPER] 独立恢复看门狗已启动 pid=\(proc.processIdentifier)")
        } catch {
            logLine("[KEEPER] 看门狗启动失败：\(error)")
        }
    }

    private func stopKeeper() {
        if let proc = keeperProcess, proc.isRunning {
            proc.terminate() // 触发 keeper 内 SIGTERM -> _exit(0)，不会执行恢复动作，由本进程统一恢复
            proc.waitUntilExit()
        }
        keeperProcess = nil
    }

    // MARK: 严格模式事件 tap

    private func enableStrictEventTap() {
        guard eventTap == nil else { return }
        guard AXIsProcessTrusted() else {
            logLine("[STRICT] 未授予辅助功能权限，严格模式本次跳过（仅伽马+背光压黑）")
            return
        }
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
            .mouseMoved, .scrollWheel
        ]
        var mask: CGEventMask = 0
        for t in types { mask |= (1 << t.rawValue) }
        // flagsChanged 单独在回调放行？此处只屏蔽 keyDown 等即可拦截快捷键，排除 flagsChanged 降低卡修饰键风险
        mask &= ~(1 << CGEventType.flagsChanged.rawValue)

        if let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask, callback: tapCallback, userInfo: nil) {
            eventTap = tap
            let src = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            tapSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            logLine("[STRICT] 严格模式事件拦截已开启（只拦物理键鼠，放行 \(activeHotkey.display) 和合成操作）")
        } else {
            logLine("[STRICT] 创建 event tap 失败，降级为纯压黑模式")
        }
    }

    private func disableStrictEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let src = tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), src, .commonModes) }
            eventTap = nil
            tapSource = nil
        }
    }
}

// MARK: - 进程入口

// 只匹配主 App 进程（排除 keeper、--restore 等辅助进程以及当前进程）
private func peerPIDs() -> [pid_t] {
    let selfPID = ProcessInfo.processInfo.processIdentifier
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-axo", "pid=,args="]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return [] }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let text = String(data: data, encoding: .utf8) else { return [] }
    var pids: [pid_t] = []
    for rawLine in text.split(separator: "\n") {
        let s = rawLine.trimmingCharacters(in: .whitespaces)
        // 同时按空白和制表符切分（ps 的 pid=,args= 之间可能用空格或制表符分隔）
        let tokens = s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count >= 2, let pid = Int32(tokens[0]), pid != selfPID, pid > 0 else { continue }
        // 仅匹配“可执行文件本身为 LinXiShanYin”的进程，杜绝命令行参数含此名字的其他程序被误发信号或误杀
        let execToken = tokens[1]
        let execBase = (execToken as NSString).lastPathComponent
        guard execBase == "LinXiShanYin" else { continue }
        let argTokens = Array(tokens.dropFirst(2))
        let helperFlags: Set<String> = ["--keeper", "--restore", "--off"]
        if !Set(argTokens).isDisjoint(with: helperFlags) { continue }
        pids.append(pid)
    }
    return pids
}

private func runKeeperCLI(mainPID: Int32) -> Never {
    // keeper 被主进程主动终止时立即退出，绝不触发恢复
    signal(SIGTERM) { _ in _exit(0) }
    signal(SIGINT) { _ in _exit(0) }
    signal(SIGHUP) { _ in _exit(0) }
    signal(SIGUSR1, SIG_IGN)
    signal(SIGUSR2, SIG_IGN)

    while true {
        if kill(mainPID, 0) != 0 && errno == ESRCH {
            // 主进程已不存在（如被 kill -9 或崩溃）：立即兜底恢复全部显示器
            forceRestoreDisplaySystemWide(reason: "keeper 检测到主进程异常退出 pid=\(mainPID)")
            logLine("[KEEPER] 主进程异常消失，已自动恢复全部显示器显示并退出")
            exit(0)
        }
        usleep(300_000)
    }
}

private func runRestoreCLI() -> Never {
    // 先终止正在运行的实例（排除当前 CLI 自身），再恢复显示
    for pid in peerPIDs() { kill(pid, SIGTERM) }
    usleep(500_000)
    for pid in peerPIDs() { kill(pid, SIGKILL) }
    forceRestoreDisplaySystemWide(reason: "--restore 命令行恢复")
    print("林溪闪隐：显示已强制恢复。")
    exit(0)
}

private func notifyExistingInstance(_ sig: Int32) -> Bool {
    let pids = peerPIDs()
    if pids.isEmpty { return false }
    for pid in pids { kill(pid, sig) }
    return true
}

let args = CommandLine.arguments
if let idx = args.firstIndex(of: "--keeper"), idx + 1 < args.count, let mainPID = Int32(args[idx + 1]) {
    runKeeperCLI(mainPID: mainPID)
}
if args.contains("--restore") {
    runRestoreCLI()
}
if args.contains("--off") {
    if notifyExistingInstance(SIGUSR2) {
        print("林溪闪隐：已通知运行中的实例恢复屏幕。")
        exit(0)
    } else {
        forceRestoreDisplaySystemWide(reason: "--off 无运行实例时兜底恢复")
        print("林溪闪隐：当前无运行实例，已完成兜底显示恢复。")
        exit(0)
    }
}
if args.contains("--toggle") {
    if notifyExistingInstance(SIGUSR1) {
        print("林溪闪隐：已通知运行中的实例切换黑屏状态。")
        exit(0)
    }
    // 无运行实例：通过 open 后台拉起本 App 并进入黑屏，本命令立即返回，避免远程终端一直挂在前台
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    p.arguments = ["-a", Bundle.main.bundlePath, "--args", "--on"]
    do {
        try p.run()
        p.waitUntilExit()
        print("林溪闪隐：无运行实例，已后台启动并进入黑屏。")
    } catch {
        print("林溪闪隐：启动失败 \(error)")
    }
    exit(0)
}
if !args.contains("--daemon") && !args.contains("--on") && !args.contains("--toggle") {
    // 用户直接双击/ open 启动：若已有实例在跑，切换其状态而不新开第二个实例
    if notifyExistingInstance(SIGUSR1) {
        print("林溪闪隐：已有实例在后台运行，已切换黑屏状态。")
        exit(0)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory) // 无 Dock 图标、不在 ⌘Tab 出现
let delegate = AppDelegate()
app.delegate = delegate
app.run()
