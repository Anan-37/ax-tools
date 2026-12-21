// ax.swift — 读/找/点 任意 App 的辅助功能（AX）元素。
// 读：默认输出文本列表；--refs 输出 JSON（带 ref 编号 + 屏幕坐标）。
// 找：./ax find <App> <名字> [--role AXLink]   → 输出匹配元素的 ref/bounds。
// 点：./ax click <App> <ref|名字> [--no-restore] → 物理点击元素中心（CGEvent），默认点完把光标挪回原处。
// 坐标点：./ax click-at <App> <x> <y> [--no-restore] [--double] [--right]
// 纯鼠标（不需要 App）：./ax pos | ./ax move <x> <y> | ./ax drag <x1> <y1> <x2> <y2> [--no-restore] [--verify] | ./ax scroll <dy> [--at <x> <y>] | ./ax shot [<path>] | ./ax scale
// 双击/右键：./ax click-at <App> <x> <y> --double / --right
// 说明：物理点击对 WebView（抖音等）有效；AXPress 不一定触发导航。坐标是全局屏幕坐标。
// 需要：系统设置 > 隐私与安全性 > 辅助功能 给运行它的程序权限。
// 编译：./build.sh（或 swiftc -O ax.swift -o ax）

import Cocoa
import ApplicationServices
import ImageIO
import Vision
import Carbon.HIToolbox

@_silgen_name("_AXUIElementGetWindow")
func axGetWindowID(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(("ax: " + msg + "\n").data(using: .utf8)!)
    exit(1)
}

// ---- 授权/日志：不做按 App 授权；危险动作弹一次系统确认，其余全记本地日志 ----
let axLogPath = NSHomeDirectory() + "/Library/Logs/ax/actions.jsonl"
func axLog(_ action: String, app: String = "", window: CGWindowID? = nil, target: String = "", ok: Bool = true, verifyOk: Bool? = nil) {
    var r: [String: Any] = ["ts": ISO8601DateFormatter().string(from: Date()), "action": action, "app": app, "ok": ok]
    if let w = window { r["window"] = Int(w) }
    if !target.isEmpty { r["target"] = String(target.prefix(160)) }
    if let v = verifyOk { r["verifyOk"] = v }
    guard let d = try? JSONSerialization.data(withJSONObject: r, options: []), let s = String(data: d, encoding: .utf8) else { return }
    let fm = FileManager.default
    let dir = (axLogPath as NSString).deletingLastPathComponent
    if !fm.fileExists(atPath: dir) { try? fm.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    if fm.fileExists(atPath: axLogPath), let fh = FileHandle(forWritingAtPath: axLogPath) {
        fh.seekToEndOfFile(); fh.write((s + "\n").data(using: .utf8)!); fh.closeFile()
    } else { try? (s + "\n").write(toFile: axLogPath, atomically: true, encoding: .utf8) }
}
func axLogTail(_ n: Int) -> [String] {
    guard let s = try? String(contentsOfFile: axLogPath, encoding: .utf8) else { return [] }
    return Array(s.split(separator: "\n").suffix(max(0, n))).map(String.init)
}
let dangerWords = ["发送", "提交", "发布", "删除", "清空", "移除", "付款", "支付", "购买", "下单", "确认订单", "提交订单", "转账", "注销", "解绑", "重置", "退出登录", "举报", "拉黑", "delete", "erase", "submit", "purchase", "checkout", "send message", "transfer", "log out", "sign out"]
func looksDangerous(_ s: String) -> Bool {
    if s.isEmpty { return false }
    let l = s.lowercased()
    return dangerWords.contains { l.contains($0.lowercased()) }
}
func confirmDanger(_ what: String) -> Bool {
    let apple = """
    on run argv
        with timeout of 60 seconds
            set r to display dialog (item 1 of argv) buttons {"取消", "允许一次"} default button "取消" with title "ax 危险动作确认" with icon caution
            return button returned of r
        end timeout
    end run
    """
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", apple, what]
    let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    let s = String(data: out.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return p.terminationStatus == 0 && s.contains("允许一次")
}

struct WinInfo {
    let id: CGWindowID
    let ownerPid: Int32
    let title: String
    let x: Double
    let y: Double
    let w: Double
    let h: Double
    let layer: Int
    let alpha: Double
    let onscreen: Bool
}

func windowRecords() -> [WinInfo] {
    guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
    var out: [WinInfo] = []
    for d in list {
        guard let num = d[kCGWindowNumber as String] as? NSNumber,
              let pid = d[kCGWindowOwnerPID as String] as? NSNumber else { continue }
        var rx = 0.0, ry = 0.0, rw = 0.0, rh = 0.0
        if let bd = d[kCGWindowBounds as String] as? [String: NSNumber] {
            rx = bd["X"]?.doubleValue ?? 0; ry = bd["Y"]?.doubleValue ?? 0
            rw = bd["Width"]?.doubleValue ?? 0; rh = bd["Height"]?.doubleValue ?? 0
        }
        let layer = (d[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
        let alpha = (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
        let on = (d[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
        let title = d[kCGWindowName as String] as? String ?? ""
        out.append(WinInfo(id: CGWindowID(num.uint32Value), ownerPid: pid.int32Value, title: title,
                           x: rx, y: ry, w: rw, h: rh,
                           layer: layer, alpha: alpha, onscreen: on))
    }
    return out
}

func windowInfos(pid: Int32) -> [WinInfo] {
    return windowRecords().filter { $0.ownerPid == pid && $0.layer == 0 && $0.w >= 40 && $0.h >= 40 && $0.alpha > 0 }
}

func imagePixelSize(_ path: String) -> (Int, Int)? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [String: Any],
          let pw = props[kCGImagePropertyPixelWidth as String] as? NSNumber,
          let ph = props[kCGImagePropertyPixelHeight as String] as? NSNumber else { return nil }
    return (pw.intValue, ph.intValue)
}

func windowPixelSize(_ id: CGWindowID) -> (Int, Int)? {
    let tmp = "/tmp/ax-window-measure-\(id).png"
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l", String(id), tmp]
    do { try p.run() } catch { return nil }
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { return nil }
    return imagePixelSize(tmp)
}

var argv = Array(CommandLine.arguments.dropFirst())
guard !argv.isEmpty else {
    fail("用法: ./ax <App> [--refs|--menus|--limit N] | ./ax find <App> <名字> | ./ax click <App> <ref|名字> | ./ax click-at <App> <x> <y> | ./ax pos|move|drag|scroll|shot（-h 看全部）")
}

// -h / --help
if let first = argv.first, first == "-h" || first == "--help" {
    print("""
用法:
  ./ax windows <App> [--json]                       # 列该 App 的窗口（窗口号/标题/位置大小/在屏）
  ./ax <App> [--window <号>] [--refs|--menus|--limit N]  # 只读指定窗口的界面树
  ./ax <App> --window <号> --tree [--json]            # 缩进层级树（--json: nodes 每项 depth/role/name/ref）
  ./ax find <App> <名字> [--window <号>] [--role AXLink]
  ./ax click <App> <ref|名字> [--window <号>] [--verify [--wait ms] [--expect 文] [--expect-not 文]] [--no-follow]
  ./ax click-at <App> <x> <y> [--window <号>] [--verify [--wait ms] [--expect 文] [--expect-not 文]] [--no-follow]
  ./ax type <App> <文本> [--window <号>] [--verify] [--json]     # 打字（中文走剪贴板+⌘V，完事还原剪贴板）
  ./ax key <App> <组合> [--window <号>] [--verify] [--json]    # 例：ax key Safari cmd+l / ax key 计算器 return
  ./ax keydown <App> <组合> [--window <号>] [--json]          # 按住不松（组合例 shift+a）；之后用同一个组合 keyup 松开
  ./ax keyup <App> <组合> [--window <号>] [--json]
  ./ax mousedown | mouseup [--right|--middle] [--at <x> <y>] [--json]  # 在当前指针处按住/松开（全局坐标）
  ./ax apps [--json] | ./ax launch|activate|show <App> [--json]  # 列运行中App / 打开 / 置前 / 取消最小化+置前
  ./ax hover <App> <ref|名字> [--window 号] [--json]          # 把鼠标移到元素中心悬停（不恢复，指针留那）
  ./ax actions <App> <ref|名字> [--window 号] [--json]        # 列该元素支持的全部 AX action
  ./ax action <App> <ref|名字> <AXAction> [--verify] [--json] # 执行一个 AX action（例 AXPress/AXShowMenu）
  ./ax setval <App> <ref|名字> <文本> [--verify] [--json]     # 直接写 AXValue（控件可写才行）
  ./ax select <App> <ref|名字> <文本> [--prefix 文] [--suffix 文] [--cursor before|after] [--window 号] [--json]  # 选中文字，或 --cursor 设零长光标
  ./ax at <App> <x> <y> [--window <号>] [--json]             # 这个坐标下是什么 AX 元素（--window 时是窗口截图像素）
  ./ax waitfor <App> <文字> [--window <号>] [--timeout ms] [--role AX...] [--json]  # 等元素出现；AXObserver 通知+0.2s fallback，默认5s
  # --verify 轮询最多 --wait ms（默认800，每100ms）：文本变了才 ok；--expect 文/--expect-not 文 等到出现/消失；超时 ok:false 退出1
  ./ax shot [<path>] [--window <号>]              # 只截该窗口（-o 无阴影）
  ./ax <App> --window latest                       # 用上次 --follow 记下的新窗口（窗口已关会报错）
  ./ax <App> --window prev                       # 上一次 --follow 的窗口（窗口已关会报错）
  # click/click-at 默认自动找新窗：点后最多 followWaitMs（默认500ms，每40ms）看同App+跨App新窗；只有1个可信候选(同App/前台/主窗)才记 latest；旧的 latest 若还活着就存到 prev；多个候选只列不记；--no-follow 可关；--follow-wait <ms> 调等待（0–5000）
  ./ax <App> [--refs|--menus|--limit N]              读文本 / 可点元素
  ./ax find <App> <名字> [--role AXLink]             找元素
  ./ax click <App> <ref|名字> [--verify [--wait ms]] [--no-restore] [--json]
  ./ax click-at <App> <x> <y> [--verify [--wait ms]] [--double] [--right] [--json]
  ./ax drag <x1> <y1> <x2> <y2> [--no-restore] [--verify] [--window <号>]   # 加了 --window 时四个数是窗口截图像素
  ./ax scroll <dy> [--at <x> <y>] [--window <号>]     # 加 --window 时 --at 是窗口截图像素；不给 --at 滚窗口中心
  ./ax scale                                      # 主屏逻辑尺寸/缩放比/像素尺寸
  ./ax pos | move <x> <y> | drag <x1> <y1> <x2> <y2> | scroll <dy> [--at <x> <y>] | shot [<path>]
  ./ax drag ... --window <号> / ./ax scroll <dy> --window <号> [--at <x> <y>]   # 窗口像素坐标版
  ./ax grid [<path>]                               # 截图并叠加坐标网格（逻辑 100pt/格，标刻度）
  ./ax ocr <图片> [--json] | ./ax ocr --window <号> [--json]  # Vision OCR 一步：--window 会先截图；文字+坐标框
  ./ax log [N]                                    # 最近 N 条行动日志（默认20；~/Library/Logs/ax/actions.jsonl）
  # --danger 强制触发危险确认；按钮名含 发送/支付/删除 等字也会触发。默认 exit2 输出 needs-confirmation，你同意后带 --confirmed 重跑；--dialog 才用 Mac 弹窗
""")
    exit(0)
}

// 纯鼠标命令：不需要 App，直接执行
let appFreeCommands = ["pos", "move", "drag", "scroll", "shot", "scale", "grid", "log", "ocr", "mousedown", "mouseup", "apps", "launch", "activate", "show"]
if let first = argv.first, appFreeCommands.contains(first) {
    runAppFree(first, Array(argv.dropFirst(1)))
}

func postEvent(_ type: CGEventType, _ p: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1) {
    guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: button) else {
        fail("创建鼠标事件失败")
    }
    e.setIntegerValueField(.mouseEventClickState, value: clicks)
    e.post(tap: .cghidEventTap)
}

func runAppFree(_ cmd: String, _ args: [String]) -> Never {
    func num(_ s: String) -> CGFloat {
        guard let d = Double(s) else { fail("不是数字：\(s)") }
        return CGFloat(d)
    }
    func moveCursor(_ p: CGPoint) { CGWarpMouseCursorPosition(p) }
    func takeScreenshot(_ path: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        p.arguments = ["-x", path]
        do { try p.run() } catch { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
    func dragMouse(_ a: CGPoint, _ b: CGPoint, restore: Bool) {
        let p0 = CGEvent(source: nil)?.location ?? .zero
        moveCursor(a)
        usleep(80_000)
        postEvent(.leftMouseDown, a)
        usleep(60_000)
        let steps = 12
        for i in 1...steps {
            let t = Double(i) / Double(steps)
            postEvent(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            usleep(20_000)
        }
        postEvent(.leftMouseUp, b)
        if restore { usleep(120_000); moveCursor(p0) }
    }
    if cmd == "ocr" {
        var path: String? = nil
        var wid: CGWindowID? = nil
        var asJSON = false
        var oi = 0
        while oi < args.count {
            if args[oi] == "--json" { asJSON = true; oi += 1; continue }
            if args[oi] == "--window" {
                guard oi + 1 < args.count, let n = UInt32(args[oi + 1]) else { fail("ocr --window 需要窗口号") }
                wid = n; oi += 2; continue
            }
            if path == nil { path = args[oi] } else { fail("ocr 多余参数：\(args[oi])") }
            oi += 1
        }
        if let w = wid {
            path = "/tmp/ax-ocr-\(w).png"
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", String(w), path!]
            do { try p.run() } catch { fail("截图失败：\(error.localizedDescription)") }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { fail("截图失败（需要屏幕录制权限？）") }
        }
        guard let imgPath = path else { fail("用法: ./ax ocr <图片> [--json] | ./ax ocr --window <号> [--json]") }
        guard let (iw, ih) = imagePixelSize(imgPath) else { fail("读不了图片：\(imgPath)") }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(url: URL(fileURLWithPath: imgPath), options: [:])
        do { try handler.perform([request]) } catch { fail("OCR 失败：\(error.localizedDescription)") }
        var rows: [[String: Any]] = []
        for o in (request.results ?? []) {
            guard let c = o.topCandidates(1).first else { continue }
            let b = o.boundingBox
            rows.append(["text": c.string, "confidence": Double(c.confidence),
                         "x": Double(b.minX) * Double(iw), "y": (1.0 - Double(b.maxY)) * Double(ih),
                         "w": Double(b.width) * Double(iw), "h": Double(b.height) * Double(ih)])
        }
        rows.sort { a, b in
            let ay = (a["y"] as? Double) ?? 0, by = (b["y"] as? Double) ?? 0
            if abs(ay - by) > 4 { return ay < by }
            return ((a["x"] as? Double) ?? 0) < ((b["x"] as? Double) ?? 0)
        }
        if asJSON {
            let obj: [String: Any] = ["ok": true, "path": imgPath, "width": iw, "height": ih, "lines": rows]
            if let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) { print(s) }
        } else {
            for r in rows { if let t = r["text"] as? String { print(t) } }
        }
        exit(0)
    }
    switch cmd {
    case "log":
        let n = args.compactMap { Int($0) }.first ?? 20
        let ls = axLogTail(n)
        if ls.isEmpty { print("（还没有日志）") } else { print(ls.joined(separator: "\n")) }
    case "pos":
        let p = CGEvent(source: nil)?.location ?? .zero
        print("\(Int(p.x)) \(Int(p.y))")
    case "move":
        guard args.count >= 2 else { fail("用法: ./ax move <x> <y>") }
        moveCursor(CGPoint(x: num(args[0]), y: num(args[1])))
    case "drag":
        var nums: [Double] = []
        var nrestore = true
        var nverify = false
        var dwin: CGWindowID? = nil
        var di = 0
        while di < args.count {
            let a = args[di]
            if a == "--no-restore" { nrestore = false }
            else if a == "--verify" { nverify = true }
            else if a == "--window" {
                guard di + 1 < args.count, let n = UInt32(args[di + 1]) else { fail("drag --window 需要窗口号") }
                dwin = n; di += 1
            }
            else if let d = Double(a) { nums.append(d) }
            else { fail("drag 参数不是数字：\(a)") }
            di += 1
        }
        guard nums.count >= 4 else { fail("用法: ./ax drag <x1> <y1> <x2> <y2> [--no-restore] [--verify] [--window <号>]") }
        var a0 = CGPoint(x: nums[0], y: nums[1])
        var b0 = CGPoint(x: nums[2], y: nums[3])
        if let wid = dwin {
            guard let wi = windowRecords().first(where: { $0.id == wid }) else { fail("找不到窗口号 \(wid)") }
            guard let (iw, ih) = windowPixelSize(wid), iw > 0, ih > 0 else { fail("拿不到窗口 \(wid) 的截图尺寸（需要屏幕录制）") }
            func toScreen(_ x: Double, _ y: Double) -> CGPoint {
                guard x >= 0, y >= 0, x < Double(iw), y < Double(ih) else { fail("窗口坐标超出：window \(wid) 截图是 \(iw)x\(ih) px（0-based）") }
                return CGPoint(x: wi.x + x * wi.w / Double(iw), y: wi.y + y * wi.h / Double(ih))
            }
            a0 = toScreen(nums[0], nums[1]); b0 = toScreen(nums[2], nums[3])
            print("window \(wid) pixel (\(nums[0]),\(nums[1]))->(\(nums[2]),\(nums[3])) -> screen (\(a0.x),\(a0.y))->(\(b0.x),\(b0.y))")
        }
        var beforeData: Data? = nil
        if nverify {
            guard takeScreenshot("/tmp/ax-verify-before.png") else { fail("截图失败（drag --verify 需要屏幕录制权限）") }
            beforeData = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/ax-verify-before.png"))
        }
        dragMouse(a0, b0, restore: nrestore)
        if nverify {
            usleep(500_000)
            guard takeScreenshot("/tmp/ax-verify-after.png") else { fail("截图失败") }
            let afterData = try? Data(contentsOf: URL(fileURLWithPath: "/tmp/ax-verify-after.png"))
            let changed = beforeData != afterData
            print("{\"changed\":\(changed ? "true" : "false")}")
        }
    case "scroll":
        guard args.count >= 1 else { fail("用法: ./ax scroll <dy> [--at <x> <y>] [--window <号>]") }
        guard let dy = Int32(args[0]) else { fail("滚轮步长不是数字：\(args[0])（负数向下）") }
        var at: CGPoint? = nil
        if let idx = args.firstIndex(of: "--at") {
            guard idx + 2 < args.count else { fail("--at 需要 x y 两个坐标") }
            at = CGPoint(x: num(args[idx + 1]), y: num(args[idx + 2]))
        }
        var swin: CGWindowID? = nil
        if let widx = args.firstIndex(of: "--window") {
            guard widx + 1 < args.count, let n = UInt32(args[widx + 1]) else { fail("scroll --window 需要窗口号") }
            swin = n
        }
        if let wid = swin {
            guard let wi = windowRecords().first(where: { $0.id == wid }) else { fail("找不到窗口号 \(wid)") }
            guard let (iw, ih) = windowPixelSize(wid), iw > 0, ih > 0 else { fail("拿不到窗口 \(wid) 的截图尺寸（需要屏幕录制）") }
            if let p = at {
                guard p.x >= 0, p.y >= 0, p.x < CGFloat(iw), p.y < CGFloat(ih) else { fail("窗口坐标超出：window \(wid) 截图是 \(iw)x\(ih) px（0-based）") }
                at = CGPoint(x: wi.x + Double(p.x) * wi.w / Double(iw), y: wi.y + Double(p.y) * wi.h / Double(ih))
            } else {
                at = CGPoint(x: wi.x + wi.w / 2, y: wi.y + wi.h / 2)
            }
            if let p = at { print("window \(wid) target screen (\(p.x),\(p.y))") }
        }
        if let p = at { moveCursor(p); usleep(60_000) }
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else {
            fail("创建滚轮事件失败")
        }
        e.post(tap: .cghidEventTap)
    case "scale":
        let f = NSScreen.main?.frame.size ?? .zero
        let s = NSScreen.main?.backingScaleFactor ?? 1.0
        print("logical \(Int(f.width))x\(Int(f.height)) scale \(s) pixel \(Int(f.width * s))x\(Int(f.height * s))")
    case "grid":
        let path = args.count >= 1 ? args[0] : "/tmp/ax-grid.png"
        let raw = "/tmp/ax-grid-raw.png"
        guard takeScreenshot(raw) else { fail("截图失败（需要屏幕录制权限）") }
        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        guard let out = drawGrid(raw: raw, out: path, scale: scale) else { fail("画网格失败") }
        print(out)
    case "shot":
        var path = "/tmp/ax-shot.png"
        var shotWindow: CGWindowID? = nil
        var gotPath = false
        var j = 0
        while j < args.count {
            if args[j] == "--window" {
                guard j + 1 < args.count, let n = UInt32(args[j + 1]) else { fail("shot --window 需要窗口号") }
                shotWindow = n; j += 2; continue
            }
            if !gotPath { path = args[j]; gotPath = true } else { fail("shot 多余参数：\(args[j])") }
            j += 1
        }
        if let wid = shotWindow {
            guard let wi = windowRecords().first(where: { $0.id == wid }) else { fail("找不到窗口号 \(wid)") }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", "-o", "-l", String(wid), path]
            do { try p.run() } catch { fail("截图失败：\(error.localizedDescription)") }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { fail("截图失败（退出码 \(p.terminationStatus)，需要「屏幕录制」权限？）") }
            print(path)
            if let (iw, ih) = imagePixelSize(path) {
                let sx = wi.w > 0 ? Double(iw) / wi.w : 0
                let sy = wi.h > 0 ? Double(ih) / wi.h : 0
                print("window \(wid) frame=\(Int(wi.x)),\(Int(wi.y)) \(Int(wi.w))x\(Int(wi.h)) pt image=\(iw)x\(ih) px scale=\(String(format: "%.2f", sx))x\(String(format: "%.2f", sy))")
            }
        } else {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            p.arguments = ["-x", path]
            do { try p.run() } catch { fail("截图失败：\(error.localizedDescription)") }
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { fail("截图失败（退出码 \(p.terminationStatus)，需要「屏幕录制」权限？）") }
            print(path)
        }
    case "apps":
        let aj = args.contains("--json")
        let all = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        if aj {
            let rows: [[String: Any]] = all.map { a in
                ["name": a.localizedName ?? "", "bundleId": a.bundleIdentifier ?? "", "pid": Int(a.processIdentifier), "active": a.isActive, "hidden": a.isHidden]
            }
            if let d = try? JSONSerialization.data(withJSONObject: ["apps": rows]), let s = String(data: d, encoding: .utf8) { print(s) }
        } else {
            for a in all { print("\(a.processIdentifier)  \(a.localizedName ?? "?")  \(a.bundleIdentifier ?? "")  \(a.isActive ? "active" : "")") }
        }
        exit(0)
    case "launch", "activate", "show":
        guard let an = args.first(where: { !$0.hasPrefix("--") }) else { fail("用法: ./ax \(cmd) <App> [--json]") }
        let aj = args.contains("--json")
        let low = an.lowercased()
        func findLaunchApp() -> NSRunningApplication? {
            let rs = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
            return rs.first(where: { $0.bundleIdentifier == an }) ?? rs.first(where: { ($0.localizedName ?? "") == an })
                ?? rs.first(where: { ($0.localizedName ?? "").lowercased() == low })
                ?? rs.first(where: { ($0.localizedName ?? "").lowercased().contains(low) })
                ?? rs.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains(low) })
        }
        var tr = findLaunchApp()
        if tr == nil && cmd == "launch" {
            let pp = Process()
            pp.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            pp.arguments = ["-a", an]
            do { try pp.run(); pp.waitUntilExit() } catch { fail("启动 open -a 失败：\(error)") }
            if pp.terminationStatus == 0 {
                for _ in 0..<50 { usleep(100_000); tr = findLaunchApp(); if tr != nil { break } }
                if tr == nil {
                    if aj { print("{\"ok\":true,\"app\":\"\(esc(an))\",\"launched\":true}") } else { print("launch → \(an) (已请求启动)") }
                    exit(0)
                }
            }
            for _ in 0..<20 { usleep(100_000); tr = findLaunchApp(); if tr != nil { break } }
        }
        guard let ta = tr else { fail("找不到/打不开 App：\(an)") }
        if cmd == "show" {
            ta.unhide()
            let tax = AXUIElementCreateApplication(ta.processIdentifier)
            var val: CFTypeRef? = nil
            if AXUIElementCopyAttributeValue(tax, kAXWindowsAttribute as CFString, &val) == .success, let ws = val as? [AXUIElement] {
                for w in ws { _ = AXUIElementSetAttributeValue(w, kAXMinimizedAttribute as CFString, kCFBooleanFalse) }
            }
        }
        if cmd != "launch" || !ta.isActive { ta.activate(options: []) }
        if aj { print("{\"ok\":true,\"app\":\"\(esc(ta.localizedName ?? an))\",\"pid\":\(ta.processIdentifier),\"bundleId\":\"\(esc(ta.bundleIdentifier ?? ""))\"}") }
        else { print("\(cmd) → \(ta.localizedName ?? an) (pid \(ta.processIdentifier))") }
        exit(0)
    case "mousedown", "mouseup":
        var mbtn: CGMouseButton = .left
        var mkind = "left"
        var mat: CGPoint? = nil
        var mjson = false
        var mi = 0
        while mi < args.count {
            if args[mi] == "--right" { mbtn = .right; mkind = "right" }
            else if args[mi] == "--middle" { mbtn = .center; mkind = "middle" }
            else if args[mi] == "--json" { mjson = true }
            else if args[mi] == "--at" {
                guard mi + 2 < args.count else { fail("--at 需要 x y") }
                mat = CGPoint(x: num(args[mi + 1]), y: num(args[mi + 2])); mi += 2
            } else { fail("用法: ./ax mousedown|mouseup [--right|--middle] [--at <x> <y>] [--json]") }
            mi += 1
        }
        if let p = mat { moveCursor(p); usleep(40000) }
        let mp = CGEvent(source: nil)!.location
        let down = cmd == "mousedown"
        let mt: CGEventType = mbtn == .left ? (down ? .leftMouseDown : .leftMouseUp) : (mbtn == .right ? (down ? .rightMouseDown : .rightMouseUp) : (down ? .otherMouseDown : .otherMouseUp))
        guard let me = CGEvent(mouseEventSource: nil, mouseType: mt, mouseCursorPosition: mp, mouseButton: mbtn) else { fail("创建鼠标事件失败") }
        me.setIntegerValueField(.mouseEventClickState, value: 1)
        me.post(tap: .cghidEventTap)
        if mjson { print("{\"ok\":true,\"action\":\"\(cmd)\",\"button\":\"\(mkind)\",\"x\":\(mp.x),\"y\":\(mp.y)}") }
        else { print("\(cmd) \(mkind) at (\(mp.x),\(mp.y))") }
        exit(0)
    default:
        fail("未知命令：\(cmd)")
    }
    exit(0)
}

/// 截图叠加坐标网格：格距 = 100 逻辑 pt，刻度标逻辑坐标
func drawGrid(raw: String, out: String, scale: CGFloat) -> String? {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: raw) as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
    let w = cg.width, h = cg.height
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                              space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    let step = max(1, Int(100 * scale))
    ctx.setStrokeColor(CGColor(red: 0.35, green: 1.0, blue: 0.35, alpha: 0.45))
    ctx.setLineWidth(1)
    for x in stride(from: step, to: w, by: step) {
        ctx.move(to: CGPoint(x: x, y: 0)); ctx.addLine(to: CGPoint(x: x, y: h)); ctx.strokePath()
    }
    for y in stride(from: step, to: h, by: step) {
        ctx.move(to: CGPoint(x: 0, y: y)); ctx.addLine(to: CGPoint(x: w, y: y)); ctx.strokePath()
    }
    let ns = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = ns
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedSystemFont(ofSize: 13 * scale, weight: .bold),
        .foregroundColor: NSColor(red: 0.65, green: 1, blue: 0.65, alpha: 1),
        .backgroundColor: NSColor(white: 0, alpha: 0.65)
    ]
    // 非翻转上下文：y 从底部算，标签放在网格线角落里
    for x in stride(from: 0, to: w, by: step) {
        ("\(x / Int(scale))" as NSString).draw(at: NSPoint(x: CGFloat(x) + 3, y: CGFloat(h) - 20 * scale), withAttributes: attrs)
    }
    for y in stride(from: 0, to: h, by: step) {
        ("\(y / Int(scale))" as NSString).draw(at: NSPoint(x: 3, y: CGFloat(h) - CGFloat(y) - 20 * scale), withAttributes: attrs)
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let img = ctx.makeImage() else { return nil }
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: out) as CFURL, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return out
}

let subcommands = ["find", "click", "click-at", "at", "waitfor", "windows", "type", "key", "keydown", "keyup", "actions", "action", "setval", "select", "hover"]
var mode = "read"
var appName = argv[0]
var rest: [String] = []
if subcommands.contains(argv[0]) {
    mode = argv[0]
    guard argv.count >= 2 else { fail("用法错误：\(mode) 需要 App 名") }
    appName = argv[1]
    rest = Array(argv.dropFirst(2))
} else {
    rest = Array(argv.dropFirst(1))
}

var includeMenus = false
var limit = 3000
var refsOnly = false
var restorePointer = true
var verify = false
var doubleClick = false
var rightClick = false
var roleFilter: String? = nil
var jsonOnly = false
var verifyWaitMs = 800
var waitTimeoutMs = 5000
var showTree = false
var expectSubs: [String] = []
var expectNotSubs: [String] = []
var lastVerifyOK: Bool? = nil
var dangerFlag = false
var dangerConfirmed = false
var dangerDialog = false
var target: String? = nil
var actionArg: String? = nil
var bodyParts: [String] = []
var clickX: Double? = nil
var clickY: Double? = nil
var windowIdOption: UInt32? = nil
var latestWindowFlag = false
var prevWindowFlag = false
var followNewWindow = false
var followAnyWindow = false
var noFollow = false
var followWaitMs = 500
var keyTokens: [String] = []
var selectPrefix: String? = nil
var selectSuffix: String? = nil
var selectCursor: String? = nil

var k = 0
while k < rest.count {
    switch rest[k] {
    case "--menus": includeMenus = true
    case "--refs": refsOnly = true
    case "--tree": showTree = true
    case "--no-restore": restorePointer = false
    case "--verify": verify = true
    case "--expect":
        if k + 1 < rest.count { expectSubs.append(rest[k + 1]); k += 1 } else { fail("--expect 需要文字") }
    case "--expect-not":
        if k + 1 < rest.count { expectNotSubs.append(rest[k + 1]); k += 1 } else { fail("--expect-not 需要文字") }
    case "--double": doubleClick = true
    case "--right": rightClick = true
    case "--json": jsonOnly = true
    case "--danger": dangerFlag = true
    case "--confirmed": dangerConfirmed = true
    case "--dialog": dangerDialog = true
    case "--timeout":
        if k + 1 < rest.count, let n = Int(rest[k + 1]), n > 0 { waitTimeoutMs = n; k += 1 } else { fail("--timeout 需要毫秒数（大于0）") }
    case "--wait":
        if k + 1 < rest.count, let n = Int(rest[k + 1]) { verifyWaitMs = n; k += 1 }
    case "--limit":
        if k + 1 < rest.count, let n = Int(rest[k + 1]) { limit = n; k += 1 }
    case "--role":
        if k + 1 < rest.count { roleFilter = rest[k + 1]; k += 1 }
    case "--window":
        if k + 1 < rest.count {
            let raw = rest[k + 1]; k += 1
            if raw == "latest" { latestWindowFlag = true }
            else if raw == "prev" { prevWindowFlag = true }
            else if let n = UInt32(raw) { windowIdOption = n }
            else { fail("--window 需要窗口号、latest 或 prev（先用 ax windows <App> 看）") }
        } else { fail("--window 需要窗口号（先用 ax windows <App> 看）") }
    case "--prefix":
        if k + 1 < rest.count { selectPrefix = rest[k + 1]; k += 1 } else { fail("--prefix 需要文字") }
    case "--suffix":
        if k + 1 < rest.count { selectSuffix = rest[k + 1]; k += 1 } else { fail("--suffix 需要文字") }
    case "--cursor":
        if k + 1 < rest.count, rest[k + 1] == "before" || rest[k + 1] == "after" { selectCursor = rest[k + 1]; k += 1 } else { fail("--cursor 需要 before 或 after") }
    case "--follow": followNewWindow = true
    case "--follow-any": followAnyWindow = true
    case "--no-follow": noFollow = true
    case "--follow-wait":
        if k + 1 < rest.count, let n = Int(rest[k + 1]), n >= 0, n <= 5000 { followWaitMs = n; k += 1 }
        else { fail("--follow-wait 需要 0–5000 的毫秒数") }
    default:
        if mode == "find" || mode == "click" || mode == "hover" || mode == "waitfor" {
            if target == nil { target = rest[k] }
        } else if mode == "click-at" || mode == "at" {
            if clickX == nil { clickX = Double(rest[k]) } else if clickY == nil { clickY = Double(rest[k]) }
        } else if mode == "type" {
            if let t = target { target = t + " " + rest[k] } else { target = rest[k] }
        } else if mode == "key" || mode == "keydown" || mode == "keyup" {
            keyTokens.append(rest[k])
        } else if mode == "actions" {
            if target == nil { target = rest[k] }
        } else if mode == "action" {
            if target == nil { target = rest[k] } else if actionArg == nil { actionArg = rest[k] }
        } else if mode == "setval" || mode == "select" {
            if target == nil { target = rest[k] } else { bodyParts.append(rest[k]) }
        }
    }
    k += 1
}

if !expectSubs.isEmpty || !expectNotSubs.isEmpty { verify = true }
if (followNewWindow || followAnyWindow) && mode != "click" && mode != "click-at" { fail("--follow / --follow-any 只能配 click 或 click-at 用") }
if mode == "click" || mode == "click-at" {
    if noFollow { followNewWindow = false; followAnyWindow = false }
    else if !followNewWindow && !followAnyWindow { followAnyWindow = true }
}
guard AXIsProcessTrusted() else {
    fail("没有辅助功能权限：系统设置 > 隐私与安全性 > 辅助功能，把运行它的程序（bash/终端/DSH）加进去")
}

// 进程匹配：优先 bundle id 精确匹配，再按显示名精确/包含匹配；排除自动填充、沙盒代理等辅助进程
let isAuxiliary = { (a: NSRunningApplication) -> Bool in
    let name = a.localizedName ?? ""
    let bid = (a.bundleIdentifier ?? "").lowercased()
    for bad in [".helper", ".appex", "findersync", "safariplatformsupport", "sandboxbroker",
                "webcontent", "webkit.networking", "webkit.gpu", "openandsavepanelservice",
                "quicklookuiservice", "xpcservice"] {
        if bid.contains(bad) { return true }
    }
    if name.contains("自动填充") || name.contains("AutoFill") || name.contains("FinderSync") { return true }
    return false
}
let appCandidates = NSWorkspace.shared.runningApplications.filter { !isAuxiliary($0) }
let wantedLower = appName.lowercased()
let pidOverride = Int32(appName)
let resolvedApp: NSRunningApplication? = pidOverride != nil ? nil : appCandidates.first(where: { ($0.bundleIdentifier ?? "") == appName })
    ?? appCandidates.first(where: { ($0.localizedName ?? "") == appName })
    ?? appCandidates.first(where: { ($0.bundleIdentifier ?? "").lowercased() == "com.apple." + wantedLower })
    ?? appCandidates.first(where: { ($0.localizedName ?? "").lowercased().contains(wantedLower) })
    ?? appCandidates.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains(wantedLower) })
if pidOverride == nil && resolvedApp == nil {
    fail("没找到正在运行的 App：\(appName)（用 App 的显示名，比如「抖音」「ChatGPT」；也可以直接写数字 PID）")
}
let app = resolvedApp ?? NSWorkspace.shared.frontmostApplication ?? NSRunningApplication.current
let appPid: pid_t = pidOverride ?? app.processIdentifier

if mode == "windows" {
    let wins = appWindowInfos(app: app, axApp: AXUIElementCreateApplication(appPid))
    if jsonOnly {
        let js = wins.map { w -> String in
            "{\"id\":\(w.id),\"title\":\"\(esc(w.title))\",\"x\":\(w.x),\"y\":\(w.y),\"w\":\(w.w),\"h\":\(w.h),\"onscreen\":\(w.onscreen ? "true" : "false"),\"layer\":\(w.layer)}"
        }
        print("{\"windows\":[\(js.joined(separator: ","))]}")
    } else {
        for w in wins { print("\(w.id)  \(w.onscreen ? "on" : "off")  \(Int(w.x)),\(Int(w.y))  \(Int(w.w))x\(Int(w.h))  \(w.title.replacingOccurrences(of: "\n", with: " "))") }
    }
    exit(0)
}
let axApp = AXUIElementCreateApplication(appPid)
if latestWindowFlag || prevWindowFlag {
    let which = latestWindowFlag ? "latest" : "prev"
    let fp = latestWindowFlag ? latestWindowFilePath(appPid) : previousWindowFilePath(appPid)
    guard let txt = try? String(contentsOfFile: fp, encoding: .utf8), let n = UInt32(txt.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        if latestWindowFlag {
            fail("还没有 --follow 记下的新窗口；先运行一次 click --follow")
        } else {
            fail("还没有 --window prev 的记录；先 click 跟过一个新窗口")
        }
    }
    guard let rec = windowRecords().first(where: { $0.id == n }) else {
        fail("--window \(which) 指向的窗口 #\(n) 已经不在了；用 ax windows \(appName) 看还开着的窗口")
    }
    guard rec.ownerPid == appPid else {
        fail("--window \(which) 指向的窗口 #\(n) 不属于这个 App（属于 pid \(rec.ownerPid)）；请用窗口所属的 App 名")
    }
    windowIdOption = n
}

func attr(_ el: AXUIElement, _ name: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success, let val = v else { return nil }
    if let s = val as? String { return s }
    if let n = val as? NSNumber { return n.stringValue }
    return nil
}

func kids(_ el: AXUIElement) -> [AXUIElement] {
    for key in [kAXChildrenAttribute, kAXContentsAttribute] {
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(el, key as CFString, &v) == .success,
           let arr = v as? [AXUIElement], !arr.isEmpty { return arr }
    }
    return []
}

func frame(_ el: AXUIElement) -> (x: Double, y: Double, w: Double, h: Double)? {
    var pv: CFTypeRef?
    var sv: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pv) == .success,
          AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sv) == .success else { return nil }
    var p = CGPoint.zero
    var s = CGSize.zero
    guard AXValueGetValue(pv as! AXValue, .cgPoint, &p), AXValueGetValue(sv as! AXValue, .cgSize, &s) else { return nil }
    return (Double(p.x), Double(p.y), Double(s.width), Double(s.height))
}

// 有些 App 的窗口由另一个 helper 进程拥有（如 系统设置/隐私与安全）；用 AXWindow 的 frame 去全量 CGWindow 里补回。
func appWindowInfos(app: NSRunningApplication, axApp: AXUIElement) -> [WinInfo] {
    var wins = windowInfos(pid: appPid)
    var av: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &av) == .success,
          let axWins = av as? [AXUIElement] else { return wins }
    let all = windowRecords()
    for w in axWins {
        guard let f = frame(w) else { continue }
        let tt = attr(w, kAXTitleAttribute) ?? ""
        for c in all {
            if c.layer != 0 || c.w < 40 || c.h < 40 { continue }
            if abs(c.x - f.x) > 3 || abs(c.y - f.y) > 3 || abs(c.w - f.w) > 3 || abs(c.h - f.h) > 3 { continue }
            if !wins.contains(where: { $0.id == c.id }) {
                wins.append(WinInfo(id: c.id, ownerPid: c.ownerPid, title: c.title.isEmpty ? tt : c.title,
                                    x: c.x, y: c.y, w: c.w, h: c.h, layer: c.layer, alpha: c.alpha, onscreen: c.onscreen))
            }
        }
    }
    return wins
}
func axStateDirectory() -> String {
    var d = ProcessInfo.processInfo.environment["AX_STATE_DIR"] ?? NSTemporaryDirectory()
    if !d.hasSuffix("/") { d += "/" }
    return d
}
func latestWindowFilePath(_ pid: Int32) -> String {
    return axStateDirectory() + "ax-latest-window-\(pid).txt"
}
func previousWindowFilePath(_ pid: Int32) -> String {
    return axStateDirectory() + "ax-prev-window-\(pid).txt"
}

func followAnyCandidates() -> [WinInfo] {
    return windowRecords().filter { w in
        if w.layer != 0 || w.w < 40 || w.h < 40 || w.alpha <= 0 { return false }
        let nm = NSRunningApplication(processIdentifier: w.ownerPid)?.localizedName ?? ""
        if nm == "WindowManager" || nm == "Window Server" { return false }
        if w.title.hasPrefix("Gesture Blocking Overlay") || w.title == "App Icon Window" { return false }
        return true
    }
}
func followSpaceIDs(app: NSRunningApplication, axApp: AXUIElement, any: Bool) -> Set<CGWindowID> {
    let ws = any ? followAnyCandidates() : appWindowInfos(app: app, axApp: axApp)
    return Set(ws.map { $0.id })
}

func followFindNew(app: NSRunningApplication, axApp: AXUIElement, before: Set<CGWindowID>, any: Bool) -> [WinInfo] {
    let deadline = Date().addingTimeInterval(Double(followWaitMs) / 1000.0)
    while true {
        let cur = any ? followAnyCandidates() : appWindowInfos(app: app, axApp: axApp)
        let news = cur.filter { !before.contains($0.id) }
        if !news.isEmpty { return news }
        if Date() >= deadline { break }
        usleep(40000)
    }
    return []
}

func isMainOrFocusedWindow(_ w: WinInfo) -> Bool {
    let a = AXUIElementCreateApplication(w.ownerPid)
    for key in [kAXMainWindowAttribute, kAXFocusedWindowAttribute] {
        var v: CFTypeRef?
        if AXUIElementCopyAttributeValue(a, key as CFString, &v) == .success, let val = v {
            let el = val as! AXUIElement
            var id: CGWindowID = 0
            if axGetWindowID(el, &id) == .success && id == w.id { return true }
        }
    }
    return false
}

func doFollow(app: NSRunningApplication, axApp: AXUIElement, before: Set<CGWindowID>, any: Bool, frontBefore: pid_t) -> String {
    let news = followFindNew(app: app, axApp: axApp, before: before, any: any)
    if news.isEmpty {
        if !jsonOnly { print("follow: 没有看到新窗口") }
        return "{\"found\":false}"
    }
    let frontAfter = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    let strong = news.filter { w in
        if w.ownerPid == appPid { return true }
        if w.ownerPid == frontBefore || w.ownerPid == frontAfter { return true }
        return isMainOrFocusedWindow(w)
    }
    if strong.count == 1 {
        let w = strong[0]
        if let oldTxt = try? String(contentsOfFile: latestWindowFilePath(w.ownerPid), encoding: .utf8),
           let old = UInt32(oldTxt.trimmingCharacters(in: .whitespacesAndNewlines)),
           old != w.id,
           let oldRec = windowRecords().first(where: { $0.id == old }),
           oldRec.ownerPid == w.ownerPid {
            try? String(old).write(toFile: previousWindowFilePath(w.ownerPid), atomically: true, encoding: .utf8)
        }
        try? String(w.id).write(toFile: latestWindowFilePath(w.ownerPid), atomically: true, encoding: .utf8)
        let ownerName = NSRunningApplication(processIdentifier: w.ownerPid)?.localizedName ?? ""
        let j = "{\"found\":true,\"id\":\(w.id),\"title\":\"\(esc(w.title))\",\"owner\":\"\(esc(ownerName))\",\"ownerPid\":\(w.ownerPid),\"confidence\":\"strong\"}"
        if !jsonOnly {
            print("→ 新窗口 #\(w.id) 《\(w.title)》 \(ownerName)（可信：前台/主窗口/同App）")
            print(ownerName.isEmpty ? "以后可用 ax <该App> --window latest 使用它" : "以后可用 ax \(ownerName) --window latest 使用它")
        }
        return j
    }
    // 不能确定是哪次点击开的：给候选，不写 latest
    let vals = news.map { w -> String in
        let on = NSRunningApplication(processIdentifier: w.ownerPid)?.localizedName ?? ""
        return "{\"id\":\(w.id),\"title\":\"\(esc(w.title))\",\"owner\":\"\(esc(on))\",\"ownerPid\":\(w.ownerPid)}"
    }.joined(separator: ",")
    let j = "{\"found\":false,\"ambiguous\":true,\"candidates\":[\(vals)]}"
    if !jsonOnly {
        print("有 \(news.count) 个疑似新窗口，不能确认哪个是这次点击开的（未记 latest）：")
        for w in news {
            let on = NSRunningApplication(processIdentifier: w.ownerPid)?.localizedName ?? ""
            print("  #\(w.id) 《\(w.title)》 \(on)")
        }
    }
    return j
}


let keyCodeMap: [String: CGKeyCode] = [
    "a": CGKeyCode(kVK_ANSI_A), "s": CGKeyCode(kVK_ANSI_S), "d": CGKeyCode(kVK_ANSI_D), "f": CGKeyCode(kVK_ANSI_F),
    "h": CGKeyCode(kVK_ANSI_H), "g": CGKeyCode(kVK_ANSI_G), "z": CGKeyCode(kVK_ANSI_Z), "x": CGKeyCode(kVK_ANSI_X),
    "c": CGKeyCode(kVK_ANSI_C), "v": CGKeyCode(kVK_ANSI_V), "b": CGKeyCode(kVK_ANSI_B), "q": CGKeyCode(kVK_ANSI_Q),
    "w": CGKeyCode(kVK_ANSI_W), "e": CGKeyCode(kVK_ANSI_E), "r": CGKeyCode(kVK_ANSI_R), "y": CGKeyCode(kVK_ANSI_Y),
    "t": CGKeyCode(kVK_ANSI_T), "1": CGKeyCode(kVK_ANSI_1), "2": CGKeyCode(kVK_ANSI_2), "3": CGKeyCode(kVK_ANSI_3),
    "4": CGKeyCode(kVK_ANSI_4), "6": CGKeyCode(kVK_ANSI_6), "5": CGKeyCode(kVK_ANSI_5), "=": CGKeyCode(kVK_ANSI_Equal),
    "9": CGKeyCode(kVK_ANSI_9), "7": CGKeyCode(kVK_ANSI_7), "-": CGKeyCode(kVK_ANSI_Minus), "8": CGKeyCode(kVK_ANSI_8),
    "0": CGKeyCode(kVK_ANSI_0), "]": CGKeyCode(kVK_ANSI_RightBracket), "o": CGKeyCode(kVK_ANSI_O), "u": CGKeyCode(kVK_ANSI_U),
    "[": CGKeyCode(kVK_ANSI_LeftBracket), "i": CGKeyCode(kVK_ANSI_I), "p": CGKeyCode(kVK_ANSI_P), "return": CGKeyCode(kVK_Return),
    "l": CGKeyCode(kVK_ANSI_L), "j": CGKeyCode(kVK_ANSI_J), "'": CGKeyCode(kVK_ANSI_Quote), "k": CGKeyCode(kVK_ANSI_K),
    ";": CGKeyCode(kVK_ANSI_Semicolon), "\\": CGKeyCode(kVK_ANSI_Backslash), ",": CGKeyCode(kVK_ANSI_Comma), "/": CGKeyCode(kVK_ANSI_Slash),
    "n": CGKeyCode(kVK_ANSI_N), "m": CGKeyCode(kVK_ANSI_M), ".": CGKeyCode(kVK_ANSI_Period), "tab": CGKeyCode(kVK_Tab),
    "space": CGKeyCode(kVK_Space), "`": CGKeyCode(kVK_ANSI_Grave), "delete": CGKeyCode(kVK_Delete), "escape": CGKeyCode(kVK_Escape),
    "left": CGKeyCode(kVK_LeftArrow), "right": CGKeyCode(kVK_RightArrow), "down": CGKeyCode(kVK_DownArrow), "up": CGKeyCode(kVK_UpArrow),
    "home": CGKeyCode(kVK_Home), "end": CGKeyCode(kVK_End), "pageup": CGKeyCode(kVK_PageUp), "pagedown": CGKeyCode(kVK_PageDown),
    "forwarddelete": CGKeyCode(kVK_ForwardDelete),
    "f1": CGKeyCode(kVK_F1), "f2": CGKeyCode(kVK_F2), "f3": CGKeyCode(kVK_F3), "f4": CGKeyCode(kVK_F4),
    "f5": CGKeyCode(kVK_F5), "f6": CGKeyCode(kVK_F6), "f7": CGKeyCode(kVK_F7), "f8": CGKeyCode(kVK_F8),
    "f9": CGKeyCode(kVK_F9), "f10": CGKeyCode(kVK_F10), "f11": CGKeyCode(kVK_F11), "f12": CGKeyCode(kVK_F12)
]
let keyAliases = ["enter": "return", "esc": "escape", "backspace": "delete", "del": "delete", "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down"]
let keyModifierMap: [String: CGEventFlags] = [
    "cmd": .maskCommand, "command": .maskCommand, "⌘": .maskCommand,
    "shift": .maskShift, "⇧": .maskShift,
    "ctrl": .maskControl, "control": .maskControl, "⌃": .maskControl,
    "alt": .maskAlternate, "opt": .maskAlternate, "option": .maskAlternate, "⌥": .maskAlternate,
    "fn": .maskSecondaryFn
]
func normalizeKeyName(_ s: String) -> String {
    let l = s.lowercased()
    return keyAliases[l] ?? l
}
func sendKeyEvent(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, app: NSRunningApplication, global: Bool) {
    guard let e = CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState), virtualKey: code, keyDown: down) else { fail("创建键盘事件失败") }
    e.flags = flags
    e.setIntegerValueField(.keyboardEventAutorepeat, value: 0)
    if global { e.post(tap: .cghidEventTap) } else { e.postToPid(appPid) }
}
func sendKeyboardCombo(code: CGKeyCode, flags: CGEventFlags, app: NSRunningApplication, global: Bool) {
    sendKeyEvent(code, down: true, flags: flags, app: app, global: global)
    usleep(20_000)
    sendKeyEvent(code, down: false, flags: flags, app: app, global: global)
}
func prepareKeyboardTarget() {
    if focusedWindow != nil {
        app.activate(options: [])
        usleep(150_000)
        _ = AXUIElementSetAttributeValue(axApp, kAXFocusedWindowAttribute as CFString, walkRoot)
        _ = AXUIElementSetAttributeValue(walkRoot, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementPerformAction(walkRoot, kAXRaiseAction as CFString)
        usleep(180_000)
        return
    }
    if NSWorkspace.shared.frontmostApplication?.processIdentifier != appPid {
        app.activate(options: [])
        usleep(260_000)
        if !jsonOnly { print("注意：没传 --window，已激活 \(appName) 到前台（键盘事件只到前台）") }
    }
}
func snapshotPasteboard() -> [[NSPasteboard.PasteboardType: Data]] {
    var out: [[NSPasteboard.PasteboardType: Data]] = []
    if let its = NSPasteboard.general.pasteboardItems {
        for it in its {
            var d: [NSPasteboard.PasteboardType: Data] = [:]
            for t in it.types { if let data = it.data(forType: t) { d[t] = data } }
            out.append(d)
        }
    }
    return out
}
func restorePasteboard(_ saved: [[NSPasteboard.PasteboardType: Data]]) {
    NSPasteboard.general.clearContents()
    if saved.isEmpty { return }
    var its: [NSPasteboardItem] = []
    for d in saved {
        let it = NSPasteboardItem()
        for (t, data) in d { it.setData(data, forType: t) }
        its.append(it)
    }
    NSPasteboard.general.writeObjects(its)
}
func typeViaPasteboard(_ text: String, app: NSRunningApplication, global: Bool) {
    let pb = NSPasteboard.general
    let saved = snapshotPasteboard()
    pb.clearContents()
    pb.setString(text, forType: .string)
    let mineCount = pb.changeCount
    usleep(80_000)
    sendKeyboardCombo(code: CGKeyCode(kVK_ANSI_V), flags: .maskCommand, app: app, global: global)
    usleep(300_000)
    if pb.changeCount == mineCount { restorePasteboard(saved) } else { fputs("ax: 剪贴板已被别人改过，没还原（不改回去）\n", stderr) }
}

let interactiveRoles: Set<String> = [
    "AXLink", "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox",
    "AXTextField", "AXTextArea", "AXMenuItem", "AXTab", "AXCell", "AXRow", "AXSlider", "AXToggle"
]

// --window：先用同 PID 的 CGWindow 记录校验，再找 frame 最接近的 AXWindow 作为读树根
var walkRoot: AXUIElement = axApp
var focusedWindow: WinInfo? = nil
if let wid = windowIdOption {
    guard let wi = appWindowInfos(app: app, axApp: axApp).first(where: { $0.id == wid }) else {
        fail("窗口号 \(wid) 不是 \(appName) 的正常窗口（先用 ax windows \(appName) 看）")
    }
    focusedWindow = wi
    var av: CFTypeRef?
    guard AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &av) == .success,
          let axWins = av as? [AXUIElement], !axWins.isEmpty else {
        fail("读不到这个 App 的 AX 窗口列表（可能没有权限或窗口已关）")
    }
    // 先用私有的 _AXUIElementGetWindow 直接拿 AXWindow 的 CGWindowID（Stage Manager 下 frame 会差很多）
    var byID: AXUIElement? = nil
    for w in axWins {
        var awid: CGWindowID = 0
        if axGetWindowID(w, &awid) == .success && awid == wid { byID = w; break }
    }
    if let bw = byID {
        walkRoot = bw
    } else {
        var best: AXUIElement? = nil
        var bestScore = Double.greatestFiniteMagnitude
        for w in axWins {
            if let f = frame(w) {
                let score = abs(f.x - wi.x) + abs(f.y - wi.y) + abs(f.w - wi.w) + abs(f.h - wi.h)
                if score < bestScore { bestScore = score; best = w }
            }
        }
        guard let bw = best, bestScore <= 30.0 else {
            fail("窗口号 \(wid) 找不到对应的 AX 窗口（可能被最小化）；可以不加 --window 读整 App")
        }
        walkRoot = bw
    }
}
struct Item {
    let ref: Int
    let el: AXUIElement
    let role: String
    let name: String
    let x: Double
    let y: Double
    let w: Double
    let h: Double
}
struct TreeNode {
    let depth: Int
    let role: String
    let name: String
    let ref: Int?
}

var items: [Item] = []
var treeNodes: [TreeNode] = []
var textLines: [String] = []
var seenText = Set<String>()
var refCounter = 0
var stopWalk = false

func walk(_ el: AXUIElement, _ depth: Int) {
    if depth > 30 || stopWalk || items.count >= limit { return }
    let role = attr(el, kAXRoleAttribute) ?? "?"
    if role == "AXMenuBar" && !includeMenus { return }
    let text = [attr(el, kAXTitleAttribute), attr(el, kAXValueAttribute), attr(el, kAXDescriptionAttribute)]
        .compactMap { $0 }.first { !$0.isEmpty } ?? ""
    if !refsOnly, !text.isEmpty {
        let line = "\(role) :: \(text.replacingOccurrences(of: "\n", with: " "))"
        if !seenText.contains(line) { seenText.insert(line); textLines.append(line) }
    }
    var thisRef: Int? = nil
    if interactiveRoles.contains(role), let f = frame(el), f.w > 0, f.h > 0 {
        refCounter += 1; thisRef = refCounter
        items.append(Item(ref: refCounter, el: el, role: role, name: text, x: f.x, y: f.y, w: f.w, h: f.h))
    }
    treeNodes.append(TreeNode(depth: depth, role: role, name: text, ref: thisRef))
    for c in kids(el) { walk(c, depth + 1) }
}

func esc(_ s: String) -> String {
    s.replacingOccurrences(of: "\\", with: "\\\\")
        .replacingOccurrences(of: "\"", with: "\\\"")
        .replacingOccurrences(of: "\n", with: " ")
}

func itemJSON(_ it: Item) -> String {
    "{\"ref\":\(it.ref),\"role\":\"\(esc(it.role))\",\"name\":\"\(esc(it.name))\",\"x\":\(it.x),\"y\":\(it.y),\"w\":\(it.w),\"h\":\(it.h)}"
}
func treeJSON() -> String {
    treeNodes.map { n in
        "{\"depth\":\(n.depth),\"role\":\"\(esc(n.role))\",\"name\":\"\(esc(n.name))\"" + (n.ref != nil ? ",\"ref\":\(n.ref!)" : "") + "}"
    }.joined(separator: ",")
}

walk(walkRoot, 0)

let snapSig = stableHash(items.map { "\($0.role)|\($0.name)|\($0.x)|\($0.y)|\($0.w)|\($0.h)" }.joined(separator: "\n"))
let snapPath = NSTemporaryDirectory() + "ax-snap-\(appPid)-\(focusedWindow?.id ?? 0).txt"
if let prev = try? String(contentsOfFile: snapPath, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), !prev.isEmpty, prev != snapSig {
    fputs("ax: 提示：界面自上次读后变过，旧 ref 可能已失效，请重新 --refs\n", stderr)
}
try? snapSig.write(toFile: snapPath, atomically: true, encoding: .utf8)

func collectTexts() -> [String] {
    var out: [String] = []
    var seen = Set<String>()
    func rec(_ el: AXUIElement, _ d: Int) {
        if d > 30 || out.count > 3000 { return }
        let role = attr(el, kAXRoleAttribute) ?? "?"
        if role == "AXMenuBar" { return }
        let t = [attr(el, kAXTitleAttribute), attr(el, kAXValueAttribute), attr(el, kAXDescriptionAttribute)]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        if !t.isEmpty {
            let line = "\(role)::\(t.replacingOccurrences(of: "\n", with: " "))"
            if !seen.contains(line) { seen.insert(line); out.append(line) }
        }
        for c in kids(el) { rec(c, d + 1) }
    }
    rec(walkRoot, 0)
    return out
}

func verifyChange(before: [String], waitMs: Int = 800) -> String {
    let deadline = Date().addingTimeInterval(Double(max(0, waitMs)) / 1000.0)
    var after = collectTexts()
    var ok = false
    while true {
        let joined = after.joined(separator: "\n")
        let cond = (expectSubs.isEmpty && expectNotSubs.isEmpty) ? (after != before) : (expectSubs.allSatisfy { joined.contains($0) } && expectNotSubs.allSatisfy { !joined.contains($0) })
        ok = cond
        if ok { break }
        if Date() >= deadline { break }
        usleep(100_000)
        after = collectTexts()
    }
    let changed = after != before
    let added = after.filter { !before.contains($0) }.prefix(5).map(esc)
    let removed = before.filter { !after.contains($0) }.prefix(5).map(esc)
    let s = "{\"ok\":\(ok ? "true" : "false"),\"changed\":\(changed ? "true" : "false"),\"added\":[\(added.map { "\"\($0)\"" }.joined(separator: ","))],\"removed\":[\(removed.map { "\"\($0)\"" }.joined(separator: ","))]}"
    lastVerifyOK = ok
    if !jsonOnly { print(s) }
    return s
}
func findItems(name: String, role: String?) -> [Item] {
    items.filter {
        (role == nil || $0.role == role!) &&
        !$0.name.isEmpty &&
        ($0.name == name || $0.name.contains(name) || name.contains($0.name))
    }
}

func resolveItem(_ t: String) -> Item? {
    if let n = Int(t), let it = items.first(where: { $0.ref == n }) { return it }
    return findItems(name: t, role: roleFilter).first
}
func axActions(_ el: AXUIElement) -> [String] {
    var cf: CFArray?
    let e = AXUIElementCopyActionNames(el, &cf)
    guard e == .success, let arr = cf as? [String] else { return [] }
    return arr
}
func stableHash(_ s: String) -> String {
    var h: UInt64 = 14695981039346656037
    for b in s.utf8 { h ^= UInt64(b); h = h &* 1099511628211 }
    return String(h, radix: 16)
}
func jsonStrArray(_ xs: [String]) -> String {
    var a: [String] = []
    for x in xs { a.append("\"" + esc(x) + "\"") }
    return "[" + a.joined(separator: ",") + "]"
}
func physicalClick(x: Double, y: Double, restore: Bool, button: CGMouseButton = .left, double: Bool = false, quiet: Bool = false) {
    let p0 = CGEvent(source: nil)!.location
    let pt = CGPoint(x: x, y: y)
    CGWarpMouseCursorPosition(pt)
    usleep(60000)
    let down: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
    let up: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp
    let count = double ? 2 : 1
    for i in 1...count {
        postEvent(down, pt, button: button, clicks: Int64(i))
        usleep(30000)
        postEvent(up, pt, button: button, clicks: Int64(i))
        if i < count { usleep(80000) }
    }
    usleep(120000)
    if restore {
        CGWarpMouseCursorPosition(p0)
        usleep(80000)
    }
    let p1 = CGEvent(source: nil)!.location
    if !quiet {
        print("clicked (\(x),\(y))\(double ? " x2" : "") pointer \(p0.x),\(p0.y) -> \(restore ? "restored" : "moved") \(p1.x),\(p1.y)")
    }
}


func dangerGate(_ action: String, _ appName: String, _ windowID: CGWindowID?, _ target: String, _ what: String) {
    if dangerConfirmed { return }
    if dangerDialog {
        if confirmDanger(what) { return }
        axLog(action, app: appName, window: windowID, target: target, ok: false)
        if jsonOnly { print("{\"ok\":false,\"blocked\":\"danger-denied\"}") } else { print("✋ 危险操作被取消") }
        exit(1)
    }
    var rec: [String: Any] = ["ok": false, "blocked": "needs-confirmation", "action": action, "app": appName, "target": String(target.prefix(160)), "hint": "Ask the user in chat. After they say yes, rerun the same command with --confirmed."]
    if let w = windowID { rec["window"] = Int(w) }
    if let d = try? JSONSerialization.data(withJSONObject: rec), let st = String(data: d, encoding: .utf8) { print(st) }
    axLog(action, app: appName, window: windowID, target: target, ok: false)
    exit(2)
}

var waitWake = false
func axWaitCallback(_ observer: AXObserver, _ element: AXUIElement, _ notification: CFString, _ refcon: UnsafeMutableRawPointer?) {
    waitWake = true
}
switch mode {
case "read":
    if showTree {
        if jsonOnly {
            print("{\"app\":\"\(esc(appName))\",\"snapshot\":\"\(snapSig)\",\"nodes\":[\(treeJSON())]}")
        } else {
            for n in treeNodes {
                let pad = String(repeating: "  ", count: min(n.depth, 30))
                let nm = n.name.replacingOccurrences(of: "\n", with: " ")
                print(pad + n.role + (nm.isEmpty ? "" : " :: " + nm) + (n.ref != nil ? " [ref \(n.ref!)]" : ""))
            }
        }
    } else if refsOnly {
        print("{\"app\":\"\(esc(appName))\",\"refs\":[\(items.map(itemJSON).joined(separator: ","))],\"snapshot\":\"\(snapSig)\"}")
    } else {
        print(textLines.joined(separator: "\n"))
    }
case "find":
    guard let name = target, !name.isEmpty else { fail("用法: ./ax find <App> <名字> [--role AXLink]") }
    let hits = findItems(name: name, role: roleFilter)
    if hits.isEmpty { print("{\"matches\":[]}"); exit(0) }
    print("{\"matches\":[\(hits.map(itemJSON).joined(separator: ","))]}")
case "click":
    guard let t = target, !t.isEmpty else { fail("用法: ./ax click <App> <ref|名字>") }
    var hit: Item? = nil
    if let n = Int(t) {
        hit = items.first { $0.ref == n }
    }
    if hit == nil {
        hit = findItems(name: t, role: roleFilter).first
    }
    guard let it = hit else { fail("没找到要点的元素：\(t)") }
    if dangerFlag || looksDangerous(it.name) { dangerGate("click", appName, focusedWindow?.id, it.name, "点击 \(appName) 的「\(it.name.prefix(80))」") }
let before = verify ? collectTexts() : []
    let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    let beforeWins = (followNewWindow || followAnyWindow) ? followSpaceIDs(app: app, axApp: axApp, any: followAnyWindow) : Set<CGWindowID>()
    physicalClick(x: it.x + it.w / 2, y: it.y + it.h / 2, restore: restorePointer, quiet: jsonOnly)
    if !jsonOnly { print(itemJSON(it)) }
    var verifyJSON: String? = nil
    if verify { verifyJSON = verifyChange(before: before, waitMs: verifyWaitMs) }
    var followJSON: String? = nil
    if followNewWindow || followAnyWindow { followJSON = doFollow(app: app, axApp: axApp, before: beforeWins, any: followAnyWindow, frontBefore: frontBefore) }
    if jsonOnly {
        var line = itemJSON(it); line.removeLast()
        if let v = verifyJSON { line += ",\"verify\":\(v)" }
        if let f = followJSON { line += ",\"follow\":\(f)" }
        print(line + "}")
    }
    axLog("click", app: appName, window: focusedWindow?.id, target: it.name, ok: true, verifyOk: lastVerifyOK)
case "click-at":
    guard let x = clickX, let y = clickY else { fail("用法: ./ax click-at <App> <x> <y>") }
    var screenX = x
    var screenY = y
    if let wi = focusedWindow {
        guard let (iw, ih) = windowPixelSize(wi.id), iw > 0, ih > 0 else { fail("拿不到窗口 \(wi.id) 的截图尺寸（需要屏幕录制）") }
        if x < 0 || y < 0 || x >= Double(iw) || y >= Double(ih) { fail("窗口坐标超出：window \(wi.id) 截图是 \(iw)x\(ih) px（0-based）") }
        screenX = wi.x + x * wi.w / Double(iw)
        screenY = wi.y + y * wi.h / Double(ih)
        if !jsonOnly { print("window \(wi.id) pixel (\(x),\(y)) -> screen (\(screenX),\(screenY))") }
    }
    let hitItem = items.first { screenX >= $0.x && screenX <= $0.x + $0.w && screenY >= $0.y && screenY <= $0.y + $0.h }
    let hitName = hitItem?.name ?? ""
    if dangerFlag || looksDangerous(hitName) { dangerGate("click-at", appName, focusedWindow?.id, hitName, "点击 \(appName) 的「\(hitName.prefix(80))」") }
let before = verify ? collectTexts() : []
    let frontBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
    let beforeWins = (followNewWindow || followAnyWindow) ? followSpaceIDs(app: app, axApp: axApp, any: followAnyWindow) : Set<CGWindowID>()
    physicalClick(x: screenX, y: screenY, restore: restorePointer, button: rightClick ? .right : .left, double: doubleClick, quiet: jsonOnly)
    var clickedLine: String? = nil
    if jsonOnly {
        if focusedWindow != nil {
            clickedLine = "{\"clicked\":true,\"x\":\(x),\"y\":\(y),\"screenX\":\(screenX),\"screenY\":\(screenY),\"double\":\(doubleClick ? "true" : "false"),\"right\":\(rightClick ? "true" : "false")}"
        } else {
            clickedLine = "{\"clicked\":true,\"x\":\(x),\"y\":\(y),\"double\":\(doubleClick ? "true" : "false"),\"right\":\(rightClick ? "true" : "false")}"
        }
    }
    var verifyJSON: String? = nil
    if verify { verifyJSON = verifyChange(before: before, waitMs: verifyWaitMs) }
    var followJSON: String? = nil
    if followNewWindow || followAnyWindow { followJSON = doFollow(app: app, axApp: axApp, before: beforeWins, any: followAnyWindow, frontBefore: frontBefore) }
    if jsonOnly {
        var line = clickedLine!; line.removeLast()
        if let v = verifyJSON { line += ",\"verify\":\(v)" }
        if let f = followJSON { line += ",\"follow\":\(f)" }
        print(line + "}")
    }

    axLog("click-at", app: appName, window: focusedWindow?.id, target: hitName, ok: true, verifyOk: lastVerifyOK)
case "at":
    guard let x = clickX, let y = clickY else { fail("用法: ./ax at <App> <x> <y> [--window <号>] [--json]") }
    var screenX = x
    var screenY = y
    if let wi = focusedWindow {
        guard let (iw, ih) = windowPixelSize(wi.id), iw > 0, ih > 0 else { fail("拿不到窗口 \(wi.id) 的截图尺寸（需要屏幕录制）") }
        if x < 0 || y < 0 || x >= Double(iw) || y >= Double(ih) { fail("窗口坐标超出：window \(wi.id) 截图是 \(iw)x\(ih) px（0-based）") }
        screenX = wi.x + x * wi.w / Double(iw); screenY = wi.y + y * wi.h / Double(ih)
        if !jsonOnly { print("window \(wi.id) pixel (\(x),\(y)) -> screen (\(screenX),\(screenY))") }
    }
    var el: AXUIElement?
    let axerr = AXUIElementCopyElementAtPosition(axApp, Float(screenX), Float(screenY), &el)
    guard axerr == .success, let he = el else { fail("这个点 (\(screenX),\(screenY)) 没找到可访问的元素") }
    let hrole = attr(he, kAXRoleAttribute) ?? "?"
    let hsub = attr(he, kAXSubroleAttribute) ?? ""
    let hname = [attr(he, kAXTitleAttribute), attr(he, kAXValueAttribute), attr(he, kAXDescriptionAttribute)].compactMap { $0 }.first { !$0.isEmpty } ?? ""
    let hacts = axActions(he)
    let hf = frame(he)
    let hx = hf?.x ?? 0, hy = hf?.y ?? 0, hw = hf?.w ?? 0, hh = hf?.h ?? 0
    if jsonOnly {
        print("{\"ok\":true,\"app\":\"\(esc(appName))\",\"role\":\"\(esc(hrole))\",\"subrole\":\"\(esc(hsub))\",\"name\":\"\(esc(hname))\",\"actions\":\(jsonStrArray(hacts)),\"x\":\(screenX),\"y\":\(screenY),\"elX\":\(hx),\"elY\":\(hy),\"elW\":\(hw),\"elH\":\(hh)}")
    } else {
        print("\(hrole)\(hsub.isEmpty ? "" : "/" + hsub) 「\(hname)」 screen(\(screenX),\(screenY)) frame=\(hx),\(hy) \(hw)x\(hh) actions=[\(hacts.joined(separator: ","))]")
    }
case "waitfor":
    guard let needle = target, !needle.isEmpty else { fail("用法: ./ax waitfor <App> <文字> [--window <号>] [--timeout ms] [--role AX...] [--json]") }
    let wt0 = Date()
    let deadline = Date().addingTimeInterval(Double(waitTimeoutMs) / 1000.0)
    var found = findItems(name: needle, role: roleFilter).first
    if found == nil {
        var obs: AXObserver?
        if AXObserverCreate(appPid, axWaitCallback, &obs) == .success, let ob = obs {
            let notes: [String] = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXFocusedUIElementChangedNotification, kAXValueChangedNotification, kAXTitleChangedNotification, kAXLayoutChangedNotification, kAXSelectedTextChangedNotification, kAXApplicationActivatedNotification, kAXWindowMovedNotification]
            for n in notes { _ = AXObserverAddNotification(ob, axApp, n as CFString, nil) }
            CFRunLoopAddSource(CFRunLoopGetCurrent(), AXObserverGetRunLoopSource(ob), .defaultMode)
        }
        while found == nil && Date() < deadline {
            waitWake = false
            _ = CFRunLoopRunInMode(.defaultMode, 0.20, false)
            items.removeAll(); textLines.removeAll(); seenText.removeAll(); refCounter = 0; treeNodes.removeAll(); stopWalk = false
            walk(walkRoot, 0)
            found = findItems(name: needle, role: roleFilter).first
        }
    }
    let waited = Int(Date().timeIntervalSince(wt0) * 1000)
    if let fi = found {
        if jsonOnly { var line = itemJSON(fi); line.removeLast(); line += ",\"found\":true,\"waitedMs\":\(waited),\"ok\":true}"; print(line) }
        else { print("found after \(waited)ms: \(itemJSON(fi))") }
        exit(0)
    } else {
        if jsonOnly { print("{\"found\":false,\"ok\":false,\"timeout\":true,\"waitedMs\":\(waited)}") }
        else { fputs("ax: 超时前没等到元素：\(needle)（\(waited)ms）\n", stderr) }
        exit(1)
    }
case "type":
    guard let txt = target, !txt.isEmpty else { fail("用法: ./ax type <App> <文本> [--window <号>]") }
    if dangerFlag || looksDangerous(txt) { dangerGate("type", appName, focusedWindow?.id, txt, "在 \(appName) 输入文字（\(txt.count) 字）：\(txt.prefix(60))") }
let before = verify ? collectTexts() : []
    prepareKeyboardTarget()
    typeViaPasteboard(txt, app: app, global: true)
    var verifyJSON: String? = nil
    if verify { verifyJSON = verifyChange(before: before, waitMs: verifyWaitMs) }
    if jsonOnly {
        var line = "{\"typed\":\(txt.count),\"app\":\"\(esc(appName))\""
        if let w = focusedWindow { line += ",\"window\":\(w.id)" }
        if let v = verifyJSON { line += ",\"verify\":\(v)" }
        print(line + "}")
    } else if !verify {
        print("typed \(txt.count) chars -> \(appName) (paste, clipboard restored)")
    }
    axLog("type", app: appName, window: focusedWindow?.id, target: "\(txt.count) chars", ok: true, verifyOk: lastVerifyOK)
case "key":
    guard !keyTokens.isEmpty else { fail("用法: ./ax key <App> <组合>（例：cmd+l / cmd+shift+t / return）") }
    let comboRaw = keyTokens.joined(separator: "+")
    if dangerFlag { dangerGate("key", appName, focusedWindow?.id, comboRaw, "在 \(appName) 按键：\(comboRaw)") }
let parts = comboRaw.split(separator: "+").map { String($0) }
    guard let klast = parts.last, !klast.isEmpty else { fail("按键组合为空") }
    let keyName = normalizeKeyName(klast)
    guard let code = keyCodeMap[keyName] else { fail("不认得这个键：\(klast)（有 a-z、0-9、return、tab、space、esc、delete、方向键、F1-F12 等）") }
    var flags: CGEventFlags = []
    for p in parts.dropLast() {
        guard let m = keyModifierMap[p.lowercased()] else { fail("不认得这个修饰键：\(p)") }
        flags.insert(m)
    }
    let before = verify ? collectTexts() : []
    prepareKeyboardTarget()
    sendKeyboardCombo(code: code, flags: flags, app: app, global: true)
    var verifyJSON: String? = nil
    if verify { verifyJSON = verifyChange(before: before, waitMs: verifyWaitMs) }
    if jsonOnly {
        var line = "{\"key\":\"\(esc(comboRaw))\",\"app\":\"\(esc(appName))\""
        if let w = focusedWindow { line += ",\"window\":\(w.id)" }
        if let v = verifyJSON { line += ",\"verify\":\(v)" }
        print(line + "}")
    } else if !verify { print("key \(comboRaw) -> \(appName)") }
    axLog("key", app: appName, window: focusedWindow?.id, target: comboRaw, ok: true, verifyOk: lastVerifyOK)

case "keydown", "keyup":
    guard !keyTokens.isEmpty else { fail("用法: ./ax keydown <App> <组合> | ./ax keyup <App> <组合>（例: cmd+shift+a、shift、return）") }
    let kdRaw = keyTokens.joined(separator: "+")
    if dangerFlag { dangerGate(mode, appName, focusedWindow?.id, kdRaw, "在 \(appName) \(mode): \(kdRaw)") }
    let kdParts = kdRaw.split(separator: "+").map { String($0) }
    guard let kdLast = kdParts.last, !kdLast.isEmpty else { fail("按键组合为空") }
    let kdName = normalizeKeyName(kdLast)
    let kdDown = mode == "keydown"
    var kdFlags: CGEventFlags = []
    if kdParts.count == 1, let mf = keyModifierMap[kdName.lowercased()] {
        let modCode: [String: CGKeyCode] = ["cmd": CGKeyCode(kVK_Command), "command": CGKeyCode(kVK_Command), "⌘": CGKeyCode(kVK_Command), "shift": CGKeyCode(kVK_Shift), "⇧": CGKeyCode(kVK_Shift), "ctrl": CGKeyCode(kVK_Control), "control": CGKeyCode(kVK_Control), "⌃": CGKeyCode(kVK_Control), "alt": CGKeyCode(kVK_Option), "opt": CGKeyCode(kVK_Option), "option": CGKeyCode(kVK_Option), "⌥": CGKeyCode(kVK_Option)]
        guard let mc = modCode[kdName.lowercased()] else { fail("这个修饰键不支持按住：\(kdLast)") }
        prepareKeyboardTarget()
        sendKeyEvent(mc, down: kdDown, flags: mf, app: app, global: true)
    } else {
        for p in kdParts.dropLast() {
            guard let m = keyModifierMap[p.lowercased()] else { fail("不认得这个修饰键：\(p)") }
            kdFlags.insert(m)
        }
        guard let code = keyCodeMap[kdName] else { fail("不认得这个键：\(kdLast)") }
        prepareKeyboardTarget()
        sendKeyEvent(code, down: kdDown, flags: kdFlags, app: app, global: true)
    }
    if jsonOnly {
        var line = "{\"key\":\"\(esc(kdRaw))\",\"app\":\"\(esc(appName))\",\"direction\":\"\(kdDown ? "down" : "up")\""
        if let w = focusedWindow { line += ",\"window\":\(w.id)" }
        print(line + "}")
    } else { print("\(mode) \(kdRaw) -> \(appName)") }
    axLog(mode, app: appName, window: focusedWindow?.id, target: kdRaw, ok: true)
case "hover":
    guard let t = target, !t.isEmpty else { fail("用法: ./ax hover <App> <ref|名字> [--window 号] [--verify] [--json]") }
    guard let it = resolveItem(t) else { fail("没找到这个元素：\(t)") }
    let before = verify ? collectTexts() : []
    let pt = CGPoint(x: it.x + it.w / 2, y: it.y + it.h / 2)
    CGWarpMouseCursorPosition(pt)
    usleep(40000)
    if let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: pt, mouseButton: .left) { e.post(tap: .cghidEventTap) }
    usleep(120000)
    var vj: String? = nil
    if verify { vj = verifyChange(before: before, waitMs: verifyWaitMs) }
    if jsonOnly { var line = itemJSON(it); line.removeLast(); line += ",\"hovered\":true"; if let v = vj { line += ",\"verify\":\(v)" }; print(line + "}") }
    else { print("hover → (\(pt.x),\(pt.y)) \(it.role) 「\(it.name)」（指针留在这里）") }
    axLog("hover", app: appName, window: focusedWindow?.id, target: it.name, ok: true, verifyOk: lastVerifyOK)
case "actions":
    guard let t = target, !t.isEmpty else { fail("用法: ./ax actions <App> <ref|名字> [--window 号] [--json]") }
    guard let it = resolveItem(t) else { fail("没找到这个元素：\(t)") }
    let acts = axActions(it.el)
    if jsonOnly { print("{\"ref\":\(it.ref),\"role\":\"\(esc(it.role))\",\"name\":\"\(esc(it.name))\",\"actions\":\(jsonStrArray(acts))}") }
    else { print("ref \(it.ref) \(it.role) 「\(it.name)」 actions: \(acts.joined(separator: " "))"); for a in acts { print(a) } }
case "action":
    guard let t = target, !t.isEmpty, let an = actionArg, !an.isEmpty else { fail("用法: ./ax action <App> <ref|名字> <AXAction> [--window 号] [--verify] [--json]") }
    guard let it = resolveItem(t) else { fail("没找到这个元素：\(t)") }
    if dangerFlag || looksDangerous(it.name) || looksDangerous(an) { dangerGate("action", appName, focusedWindow?.id, "\(it.name) [\(an)]", "对 \(appName) 的「\(it.name.prefix(60))」执行 \(an)") }
    let before = verify ? collectTexts() : []
    let ae = AXUIElementPerformAction(it.el, an as CFString)
    if ae != .success { fail("AX action \(an) 失败（AXError \(ae.rawValue)）。先用 ./ax actions … 看它支持什么动作") }
    var vj: String? = nil
    if verify { vj = verifyChange(before: before, waitMs: verifyWaitMs) }
    if jsonOnly { var line = itemJSON(it); line.removeLast(); line += ",\"action\":\"\(esc(an))\""; if let v = vj { line += ",\"verify\":\(v)" }; print(line + "}") }
    else { print("action \(an) ✓ ref \(it.ref) \(it.role) 「\(it.name)」") }
    axLog("action", app: appName, window: focusedWindow?.id, target: "\(it.name) [\(an)]", ok: true, verifyOk: lastVerifyOK)
case "setval":
    guard let t = target, !t.isEmpty, !bodyParts.isEmpty else { fail("用法: ./ax setval <App> <ref|名字> <文本> [--window 号] [--verify] [--json]") }
    let txt = bodyParts.joined(separator: " ")
    guard let it = resolveItem(t) else { fail("没找到这个元素：\(t)") }
    if dangerFlag || looksDangerous(txt) { dangerGate("setval", appName, focusedWindow?.id, txt, "在 \(appName) 把「\(it.name.prefix(60))」的 AXValue 设为：\(txt.prefix(60))") }
    let before = verify ? collectTexts() : []
    let se = AXUIElementSetAttributeValue(it.el, kAXValueAttribute as CFString, txt as CFString)
    if se != .success { fail("AXValue 写入失败（AXError \(se.rawValue)）：这个元素可能只读/不可写，或要先聚焦。可改用 ax type …") }
    var vj2: String? = nil
    if verify { vj2 = verifyChange(before: before, waitMs: verifyWaitMs) }
    if jsonOnly { var line = itemJSON(it); line.removeLast(); line += ",\"setChars\":\(txt.count)"; if let v = vj2 { line += ",\"verify\":\(v)" }; print(line + "}") }
    else { print("setval ✓ ref \(it.ref) \(it.role) 「\(it.name)」 (\(txt.count) chars)") }
    axLog("setval", app: appName, window: focusedWindow?.id, target: "\(txt.count) chars", ok: true, verifyOk: lastVerifyOK)
case "select":
    guard let t = target, !t.isEmpty, !bodyParts.isEmpty else { fail("用法: ./ax select <App> <ref|名字> <文本> [--prefix 文] [--suffix 文] [--cursor before|after] [--window 号] [--json]") }
    let needle = bodyParts.joined(separator: " ")
    guard let it = resolveItem(t) else { fail("没找到这个元素：\(t)") }
    guard let val = attr(it.el, kAXValueAttribute) else { fail("这个元素没有可读的 AXValue，不能 select") }
    let ns = val as NSString
    let pre = selectPrefix ?? "", suf = selectSuffix ?? ""
    let preLen = (pre as NSString).length, sufLen = (suf as NSString).length
    var r = NSRange(location: NSNotFound, length: 0)
    var from = 0
    while from <= ns.length {
        let q = ns.range(of: needle, options: [], range: NSRange(location: from, length: ns.length - from))
        if q.location == NSNotFound { break }
        var ok = true
        if preLen > 0 { ok = q.location >= preLen && ns.substring(with: NSRange(location: q.location - preLen, length: preLen)) == pre }
        if ok && sufLen > 0 { let after = q.location + q.length; ok = after + sufLen <= ns.length && ns.substring(with: NSRange(location: after, length: sufLen)) == suf }
        if ok { r = q; break }
        from = q.location + max(q.length, 1)
    }
    if r.location == NSNotFound { fail("在 AXValue 里找不到符合上下文的文字：\(needle.prefix(60))") }
    let cur = selectCursor ?? ""
    var loc = r.location, len = r.length
    if cur == "before" { len = 0 } else if cur == "after" { loc = r.location + r.length; len = 0 }
    var rng = CFRange(location: loc, length: len)
    guard let av = AXValueCreate(.cfRange, &rng) else { fail("创建范围失败") }
    let sle = AXUIElementSetAttributeValue(it.el, kAXSelectedTextRangeAttribute as CFString, av)
    if sle != .success { fail("设置 selected text range 失败（AXError \(sle.rawValue)）") }
    let got = attr(it.el, kAXSelectedTextAttribute) ?? ""
    if cur.isEmpty { if got != needle { fail("已设选区但读回的 selectedText 不同（\(got.count) vs \(needle.count)）；该 App 可能不支持 AX 选区") } }
    else if got != "" { fail("设了光标但读回 selectedText 不是空（\(got.count) chars）") }
    if jsonOnly { print("{\"ok\":true,\"ref\":\(it.ref),\"role\":\"\(esc(it.role))\",\"location\":\(loc),\"length\":\(len),\"selectedChars\":\(got.count)}") }
    else { print("select ✓ ref \(it.ref) 「\(needle)」 UTF-16 [\(loc),+\(len)]\(pre.isEmpty ? "" : " prefix✓")\(suf.isEmpty ? "" : " suffix✓")\(cur.isEmpty ? "" : " cursor " + cur)") }
    axLog("select", app: appName, window: focusedWindow?.id, target: "\(needle.count) chars", ok: true)
default:
    fail("未知命令")
}
if let vok = lastVerifyOK, !vok { exit(1) }