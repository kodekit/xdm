// One app bundle, two programs: a small one that stays in the menu bar and one for the window that comes and goes.
import AppKit
let isWindow = CommandLine.arguments.contains("--window"), name = isWindow ? "window" : "agent"
func note(_ text: String) { let h = fopen("/tmp/t/twins.log", "a")!; fputs("\(name) \(getpid()): \(text)\n", h); fclose(h) }
@MainActor final class D: NSObject, NSApplicationDelegate {
    var item: NSStatusItem?, window: NSWindow?, child: pid_t = 0
    func spawn() {
        if child > 0, kill(child, 0) == 0, waitpid(child, nil, WNOHANG) == 0 { note("the window is there; signal"); kill(child, SIGUSR1); return }
        let path = Bundle.main.executablePath!; let args: [UnsafeMutablePointer<CChar>?] = [strdup(path), strdup("--window"), nil]
        note("spawn \(posix_spawn(&child, path, nil, nil, args, environ))")
    }
    func applicationDidFinishLaunching(_ n: Notification) {
        note("launched, policy \(NSApp.activationPolicy().rawValue), bundle \(Bundle.main.bundleIdentifier ?? "-"), arguments \(CommandLine.arguments.dropFirst())")
        if isWindow {
            NSApp.setActivationPolicy(.regular); signal(SIGUSR1, SIG_IGN)
            let bar = NSMenu(), m = NSMenuItem(), s = NSMenu(title: "Twins"); s.addItem(withTitle: "Quit Twins", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"); m.submenu = s; bar.addItem(m); NSApp.mainMenu = bar
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true); window?.isReleasedWhenClosed = false; window?.title = "Twins"; window?.center(); show()
            let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main); source.setEventHandler { note("asked to show"); self.show() }; source.resume(); keep = source
        } else {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item?.button?.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Twins")
            if !CommandLine.arguments.contains("--background") { spawn() }
        }
    }
    var keep: Any?
    func show() { window?.makeKeyAndOrderFront(nil); window?.orderFrontRegardless(); NSApp.activate(ignoringOtherApps: true) }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows: Bool) -> Bool { note("reopen"); if isWindow { show() } else { spawn() }; return false }
    func applicationDidBecomeActive(_ n: Notification) { note("active") }
    func applicationDidResignActive(_ n: Notification) { note("not active any more") }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { isWindow }
    func applicationWillTerminate(_ n: Notification) { note("ends") }
}
MainActor.assumeIsolated { let d = D(); NSApplication.shared.delegate = d; withExtendedLifetime(d) { NSApp.run() } }
