import Cocoa

final class AppDelegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    var count = 0

    @discardableResult
    func makeWindow() -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 200 + count * 30, y: 200, width: 360, height: 160),
                         styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.title = "Window \(count)"
        let b = NSButton(title: "Open Next Window", target: self, action: #selector(openNextWindow))
        b.frame = NSRect(x: 80, y: 40, width: 200, height: 32)
        w.contentView?.addSubview(b)
        windows.append(w)
        count += 1
        w.makeKeyAndOrderFront(nil)
        return w
    }

    @objc func openNextWindow() {
        _ = makeWindow()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        _ = makeWindow()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
