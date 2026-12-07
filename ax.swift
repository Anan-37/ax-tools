// ax.swift — 读/找/点 任意 App 的辅助功能（AX）元素。
// 读：默认输出文本列表；--refs 输出 JSON（带 ref 编号 + 屏幕坐标）。
// 找：./ax find <App> <名字> [--role AXLink]   → 输出匹配元素的 ref/bounds。
// 点：./ax click <App> <ref|名字> [--no-restore] → 物理点击元素中心（CGEvent），默认点完把光标挪回原处。
// 坐标点：./ax click-at <App> <x> <y> [--no-restore]
// 说明：物理点击对 WebView（抖音等）有效；AXPress 不一定触发导航。坐标是全局屏幕坐标。
// 需要：系统设置 > 隐私与安全性 > 辅助功能 给运行它的程序权限。
// 编译：swiftc -O tools/ax.swift -o tools/ax

import Cocoa
import ApplicationServices

func fail(_ msg: String) -> Never {
    FileHandle.standardError.write(("ax: " + msg + "\n").data(using: .utf8)!)
    exit(1)
}

var argv = Array(CommandLine.arguments.dropFirst())
guard !argv.isEmpty else {
    fail("用法: ./ax <App> [--refs|--menus|--limit N] | ./ax find <App> <名字> | ./ax click <App> <ref|名字> | ./ax click-at <App> <x> <y>")
}

let subcommands = ["find", "click", "click-at"]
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
var roleFilter: String? = nil
var target: String? = nil
var clickX: Double? = nil
var clickY: Double? = nil

var k = 0
while k < rest.count {
    switch rest[k] {
    case "--menus": includeMenus = true
    case "--refs": refsOnly = true
    case "--no-restore": restorePointer = false
    case "--verify": verify = true
    case "--limit":
        if k + 1 < rest.count, let n = Int(rest[k + 1]) { limit = n; k += 1 }
    case "--role":
        if k + 1 < rest.count { roleFilter = rest[k + 1]; k += 1 }
    default:
        if mode == "find" || mode == "click" {
            if target == nil { target = rest[k] }
        } else if mode == "click-at" {
            if clickX == nil { clickX = Double(rest[k]) } else if clickY == nil { clickY = Double(rest[k]) }
        }
    }
    k += 1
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
guard let app = appCandidates.first(where: { ($0.bundleIdentifier ?? "") == appName })
    ?? appCandidates.first(where: { ($0.localizedName ?? "") == appName })
    ?? appCandidates.first(where: { ($0.bundleIdentifier ?? "").lowercased() == "com.apple." + wantedLower })
    ?? appCandidates.first(where: { ($0.localizedName ?? "").lowercased().contains(wantedLower) })
    ?? appCandidates.first(where: { ($0.bundleIdentifier ?? "").lowercased().contains(wantedLower) })
else {
    fail("没找到正在运行的 App：\(appName)（用 App 的显示名，比如「抖音」「ChatGPT」）")
}

let axApp = AXUIElementCreateApplication(app.processIdentifier)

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

let interactiveRoles: Set<String> = [
    "AXLink", "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXComboBox",
    "AXTextField", "AXTextArea", "AXMenuItem", "AXTab", "AXCell", "AXRow", "AXSlider", "AXToggle"
]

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

var items: [Item] = []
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
    if interactiveRoles.contains(role), let f = frame(el), f.w > 0, f.h > 0 {
        refCounter += 1
        items.append(Item(ref: refCounter, el: el, role: role, name: text, x: f.x, y: f.y, w: f.w, h: f.h))
    }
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

walk(axApp, 0)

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
    rec(axApp, 0)
    return out
}

func verifyChange(before: [String]) {
    usleep(800_000)
    let after = collectTexts()
    let changed = before != after
    let added = after.filter { !before.contains($0) }.prefix(5).map(esc)
    let removed = before.filter { !after.contains($0) }.prefix(5).map(esc)
    print("{\"changed\":\(changed ? "true" : "false"),\"added\":[\(added.map { "\"\($0)\"" }.joined(separator: ","))],\"removed\":[\(removed.map { "\"\($0)\"" }.joined(separator: ","))]}")
}

func findItems(name: String, role: String?) -> [Item] {
    items.filter {
        (role == nil || $0.role == role!) &&
        ($0.name == name || $0.name.contains(name) || name.contains($0.name))
    }
}

func physicalClick(x: Double, y: Double, restore: Bool) {
    let p0 = CGEvent(source: nil)!.location
    let pt = CGPoint(x: x, y: y)
    let down = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: pt, mouseButton: .left)!
    let up = CGEvent(mouseEventSource: nil, mouseType: .leftMouseUp, mouseCursorPosition: pt, mouseButton: .left)!
    down.post(tap: .cghidEventTap)
    usleep(60000)
    up.post(tap: .cghidEventTap)
    usleep(120000)
    if restore {
        CGWarpMouseCursorPosition(p0)
        usleep(80000)
    }
    let p1 = CGEvent(source: nil)!.location
    print("clicked (\(x),\(y)) pointer \(p0.x),\(p0.y) -> \(restore ? "restored" : "moved") \(p1.x),\(p1.y)")
}

switch mode {
case "read":
    if refsOnly {
        print("{\"app\":\"\(esc(appName))\",\"refs\":[\(items.map(itemJSON).joined(separator: ","))]}")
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
    let before = verify ? collectTexts() : []
    physicalClick(x: it.x + it.w / 2, y: it.y + it.h / 2, restore: restorePointer)
    print(itemJSON(it))
    if verify { verifyChange(before: before) }
case "click-at":
    guard let x = clickX, let y = clickY else { fail("用法: ./ax click-at <App> <x> <y>") }
    let before = verify ? collectTexts() : []
    physicalClick(x: x, y: y, restore: restorePointer)
    if verify { verifyChange(before: before) }
default:
    fail("未知命令")
}
