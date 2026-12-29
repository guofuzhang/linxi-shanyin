import Cocoa
import Darwin

// 独立第三方测量工具：只读/写系统 CoreGraphics 与 DisplayServices 参数，与被测 App 内部代码完全隔离。

typealias GetB = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
typealias SetB = @convention(c) (CGDirectDisplayID, Float) -> Int32

let ds = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
let getB: GetB? = ds.flatMap { dlsym($0, "DisplayServicesGetBrightness") }.map { unsafeBitCast($0, to: GetB.self) }
let setB: SetB? = ds.flatMap { dlsym($0, "DisplayServicesSetBrightness") }.map { unsafeBitCast($0, to: SetB.self) }

func displays() -> [CGDirectDisplayID] {
    var count: UInt32 = 0
    CGGetActiveDisplayList(32, nil, &count)
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(max(count, 1)))
    CGGetActiveDisplayList(count, &ids, &count)
    return ids
}

func brightness(_ d: CGDirectDisplayID) -> Float {
    var b: Float = -1
    if let getB = getB { _ = getB(d, &b) }
    return b
}

func stateJSON() -> String {
    var parts: [String] = []
    for d in displays() {
        var rMin: Float = 0, rMax: Float = 0, rG: Float = 0
        var gMin: Float = 0, gMax: Float = 0, gG: Float = 0
        var bMin: Float = 0, bMax: Float = 0, bG: Float = 0
        CGGetDisplayTransferByFormula(d, &rMin, &rMax, &rG, &gMin, &gMax, &gG, &bMin, &bMax, &bG)
        let b = brightness(d)
        parts.append("{\"id\":\(d),\"builtin\":\(CGDisplayIsBuiltin(d) != 0),\"rMax\":\(rMax),\"gMax\":\(gMax),\"bMax\":\(bMax),\"rMin\":\(rMin),\"brightness\":\(b)}")
    }
    return "[" + parts.joined(separator: ",") + "]"
}

let args = CommandLine.arguments

func psLines() -> [String] {
    let selfPID = ProcessInfo.processInfo.processIdentifier
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/ps")
    p.arguments = ["-axo", "pid=,args="]
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    try? p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard let text = String(data: data, encoding: .utf8) else { return [] }
    var lines: [String] = []
    for raw in text.split(separator: "\n") {
        let s = raw.trimmingCharacters(in: .whitespaces)
        let parts = s.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let pid = Int32(parts[0]), pid != selfPID else { continue }
        let cmd = parts[1]
        // 必须是执行二进制 LinXiShanYin 的进程本身（可执行文件路径最后一段为 LinXiShanYin）
        let firstToken = cmd.split(separator: " ").first.map(String.init) ?? ""
        if firstToken.hasSuffix("/LinXiShanYin") || firstToken == "LinXiShanYin" {
            lines.append(s)
        }
    }
    return lines
}

func psPIDs(includeKeeper: Bool) -> [Int32] {
    psLines().compactMap { line in
        if !includeKeeper && line.contains("--keeper") { return nil }
        if line.contains("--restore") || line.contains("--off") { return nil }
        return Int32(line.split(separator: " ").first.map(String.init) ?? "")
    }
}
guard args.count >= 2 else { print("usage"); exit(2) }
let cmd = args[1]

switch cmd {
case "state":
    print(stateJSON())

case "setb":
    let v = Float(args[2]) ?? 0.5
    for d in displays() where CGDisplayIsBuiltin(d) != 0 { _ = setB?(d, v) }

case "setgamma1":
    for d in displays() { CGSetDisplayTransferByFormula(d, 0, 1, 1, 0, 1, 1, 0, 1, 1) }

case "lockstate":
    var locked = 0
    if let s = CGSessionCopyCurrentDictionary() as? [String: Any] {
        locked = (s["CGSSessionScreenIsLocked"] as? Int) ?? 0
    }
    print(locked)

case "wins":
    let pid = pid_t(args[2]) ?? 0
    let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
    let count = list.filter { ($0["kCGWindowOwnerPID"] as? Int) == Int(pid) }.count
    print(count)

case "policy":
    let pid = pid_t(args[2]) ?? 0
    let apps = NSWorkspace.shared.runningApplications.filter { $0.processIdentifier == pid }
    if let a = apps.first {
        print("\(a.activationPolicy.rawValue)") // 0=regular(有Dock图标), 1=accessory(无Dock图标), 2=prohibited
    } else {
        print("notfound")
    }

case "pids":
    print(psPIDs(includeKeeper: false).map { String($0) }.joined(separator: " "))

case "allprocs":
    print(psLines().joined(separator: " | "))

case "shot":
    // 截图并统计非黑像素比例后立即删除图片，不留隐私截图
    let tmp = "/tmp/lxcheck_shot_\(ProcessInfo.processInfo.processIdentifier).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", tmp]
    try? p.run()
    p.waitUntilExit()
    defer { try? FileManager.default.removeItem(atPath: tmp) }
    guard let img = NSImage(contentsOfFile: tmp), let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else {
        print("-1 -1")
        exit(0)
    }
    var sum = 0.0, nonBlack = 0, total = 0
    for y in stride(from: 0, to: rep.pixelsHigh, by: 6) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 6) {
            if let c = rep.colorAt(x: x, y: y) {
                let l = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
                sum += l
                if l > 0.02 { nonBlack += 1 }
                total += 1
            }
        }
    }
    print(String(format: "%.4f %.4f", sum / Double(max(1, total)), Double(nonBlack) / Double(max(1, total))))

case "wd":
    // 独立看门狗：wd <doneFile> <origBrightness> <maxSeconds>
    let done = args[2]
    let origB = Float(args[3]) ?? 0.4
    let maxSec = Double(args[4]) ?? 15
    let start = Date()
    while Date().timeIntervalSince(start) < maxSec {
        if FileManager.default.fileExists(atPath: done) { exit(0) }
        usleep(200_000)
    }
    CGDisplayRestoreColorSyncSettings()
    for d in displays() where CGDisplayIsBuiltin(d) != 0 { _ = setB?(d, origB) }
    for app in NSWorkspace.shared.runningApplications where app.bundleIdentifier == "com.linxi.shanyin" || app.executableURL?.lastPathComponent == "LinXiShanYin" {
        kill(pid_t(app.processIdentifier), SIGKILL)
    }
    FileManager.default.createFile(atPath: done + ".fired", contents: Data("fired".utf8))
    exit(0)

default:
    print("unknown cmd")
    exit(2)
}
