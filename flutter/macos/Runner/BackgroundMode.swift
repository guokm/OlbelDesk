import Cocoa
import FlutterMacOS
import ServiceManagement

/// Keeps the app reachable from the menu bar while its main window is closed. Without the system
/// service this process is what makes the computer available, so closing the window must not end it.
final class BackgroundMode: NSObject {
    static let shared = BackgroundMode()
    private var channel: FlutterMethodChannel?
    private var item: NSStatusItem?
    private var menu = NSMenu()
    private let statusLine = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    /// The main window answers on the channel. Other processes of this app never say so.
    private var ready = false
    private var asking = false
    /// Nothing left to ask: quit.
    var quitConfirmed = false

    func attach(messenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: "com.olbel.desk/background", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            guard let self = self else { return result(nil) }
            switch call.method {
            case "ready":
                self.ready = true
                result(nil)
            case "enter":
                self.showItem(call.arguments as? [String: String] ?? [:])
                result(nil)
            case "leave":
                self.hideItem()
                result(nil)
            case "setStatus":
                self.statusLine.title = call.arguments as? String ?? ""
                result(nil)
            case "quit":
                result(nil)
                DispatchQueue.main.async { NSApp.terminate(nil) }
            case "loginItem":
                result(Self.loginItemState())
            case "setLoginItem":
                do {
                    try Self.setLoginItem(call.arguments as? Bool ?? false)
                    result(Self.loginItemState())
                } catch {
                    result(FlutterError(code: "login_item", message: error.localizedDescription, details: nil))
                }
            default:
                result(FlutterMethodNotImplemented)
            }
        }
        self.channel = channel
    }

    // MARK: Login item, only ever changed by the user's switch

    private static func loginItemState() -> String {
        guard #available(macOS 13.0, *) else { return "unsupported" }
        switch SMAppService.mainApp.status {
        case .enabled: return "enabled"
        case .requiresApproval: return "needsApproval"
        default: return "disabled"
        }
    }

    private static func setLoginItem(_ enabled: Bool) throws {
        guard #available(macOS 13.0, *) else { return }
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    // MARK: Quitting

    /// Whether the app may end now. If not, the user is asked, and quitting starts again on a yes.
    func mayQuit() -> Bool {
        if quitConfirmed || !ready { return true }
        // Logging out, restarting and shutting down have their own confirmation.
        let event = NSAppleEventManager.shared().currentAppleEvent
        if event?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason)) != nil { return true }
        if !asking {
            asking = true
            ask()
        }
        return false
    }

    private func ask() {
        call("confirmQuit") { [weak self] answer in
            guard let self = self else { return }
            let question = answer as? String ?? ""
            if !question.isEmpty {
                NSApp.activate(ignoringOtherApps: true)
                let alert = NSAlert()
                alert.messageText = "退出 olbel Desk？"
                alert.informativeText = question
                alert.addButton(withTitle: "退出")
                alert.addButton(withTitle: "取消")
                guard alert.runModal() == .alertFirstButtonReturn else {
                    self.asking = false
                    return
                }
            }
            self.call("prepareQuit") { _ in
                self.quitConfirmed = true
                NSApp.terminate(nil)
            }
        }
    }

    /// Calls `done` exactly once, after three seconds at the latest: a hung window must not make it
    /// impossible to quit.
    private func call(_ method: String, done: @escaping (Any?) -> Void) {
        var finished = false
        let finish: (Any?) -> Void = { value in
            if finished { return }
            finished = true
            done(value)
        }
        channel?.invokeMethod(method, arguments: nil, result: finish)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { finish(nil) }
    }

    // MARK: Menu bar item

    /// Asks the main window to come back (works from both menu bar and Dock reopen).
    @objc func open() {
        channel?.invokeMethod("open", arguments: nil)
    }

    @objc private func openStatus() {
        channel?.invokeMethod("status", arguments: nil)
    }

    @objc private func openSettings() {
        channel?.invokeMethod("settings", arguments: nil)
    }

    private func showItem(_ labels: [String: String]) {
        guard item == nil else { return }
        menu = NSMenu()
        func add(_ title: String?, _ action: Selector, _ target: AnyObject?, key: String = "") {
            let entry = NSMenuItem(title: title ?? "", action: action, keyEquivalent: key)
            entry.target = target
            menu.addItem(entry)
        }
        statusLine.title = "菜单栏后台运行中"
        statusLine.isEnabled = false
        statusLine.menu?.removeItem(statusLine)
        menu.addItem(statusLine)
        menu.addItem(.separator())
        add(labels["open"], #selector(open), self)
        add(labels["status"], #selector(openStatus), self)
        add(labels["settings"], #selector(openSettings), self)
        menu.addItem(.separator())
        add(labels["quit"], #selector(NSApplication.terminate(_:)), NSApp, key: "q")
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Self.mark()
        item.button?.toolTip = labels["name"]
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseUp, .rightMouseDown])
        self.item = item
    }

    /// Left click opens the window, right click or control click shows the menu.
    @objc private func clicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseDown || event?.type == .rightMouseUp ||
            event?.modifierFlags.contains(.control) == true {
            guard let button = item?.button else { return }
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        } else {
            open()
        }
    }

    private func hideItem() {
        if let item = item {
            NSStatusBar.system.removeStatusItem(item)
        }
        item = nil
    }

    /// The olbel mark, same geometry as res/brand/gen_icons.py.
    private static func mark() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            let k = rect.width / 430
            func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint {
                NSPoint(x: rect.midX + (x - 256) * k, y: rect.midY + (y - 245) * k)
            }
            let path = NSBezierPath()
            path.lineWidth = 44 * k
            path.lineCapStyle = .round
            for x in [CGFloat(146), 366] {
                path.move(to: p(x + 58, 181))
                path.appendArc(withCenter: p(x, 181), radius: 58 * k, startAngle: 0, endAngle: 360)
            }
            path.move(to: p(88, 181))
            path.line(to: p(88, 251))
            path.move(to: p(424, 181))
            path.line(to: p(424, 221))
            path.appendArc(withCenter: p(256, 221), radius: 168 * k, startAngle: 0, endAngle: 150)
            NSColor.black.setStroke()
            path.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }
}
