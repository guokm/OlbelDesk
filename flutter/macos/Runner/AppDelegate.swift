import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
    var launched = false;

    static func main() {
        // `rustdesk --mcp` serves an MCP client over stdio until it exits.
        // Started after AppKit, it would register as RustDesk with Launch
        // Services without handling events, and Finder could not open RustDesk.
        if CommandLine.arguments.dropFirst().elementsEqual(["--mcp"]) {
            rustdesk_core_main()
        }
        exit(NSApplicationMain(CommandLine.argc, CommandLine.unsafeArgv))
    }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
      dummy_method_to_enforce_bundling()
    // https://github.com/leanflutter/window_manager/issues/214
    return false
  }
    
    override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        BackgroundMode.shared.open()
        if !flag {
            sender.activate(ignoringOtherApps: true)
            if let win = sender.windows.first(where: { $0.canBecomeMain }) {
                win.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if let mainWin = sender.mainWindow as? MainFlutterWindow {
            mainWin.ensureRelativeMouseReleased()
        }
        return BackgroundMode.shared.mayQuit() ? .terminateNow : .terminateCancel
    }

    override func applicationDidFinishLaunching(_ aNotification: Notification) {
        launched = true;
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            if let mainWin = NSApp.mainWindow as? MainFlutterWindow {
                mainWin.ensureRelativeMouseReleased()
            }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            NotificationCenter.default.post(name: NSNotification.Name("olbelDeskDidWake"), object: nil)
        }
        NSApplication.shared.activate(ignoringOtherApps: true);
    }
}
