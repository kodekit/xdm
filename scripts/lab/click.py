# Puts a log and three ways of answering a click on "Download finished" into the sources, for one experiment.
import sys
def edit(path, pairs):
    s = open(path, encoding='utf-8').read()
    for a, b in pairs:
        assert s.count(a) == 1, (path, s.count(a), a[:80])
        s = s.replace(a, b, 1)
    open(path, 'w', encoding='utf-8').write(s)
edit('Sources/XDMApp/Menus.swift', [
('''        let file = response.notification.request.content.userInfo["file"] as? String
        DispatchQueue.main.async { if let file { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) } }
''', '''        let file = response.notification.request.content.userInfo["file"] as? String
        lab("click arrives, main thread: \\(Thread.isMainThread)"); labClicked = Date()
        DispatchQueue.main.async {
            guard let file else { return }
            func show() { lab("asks the Finder, XDM active: \\(NSApp.isActive)"); NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file)]) }
            switch labWay {
            case "wait": // until XDM has come to the front, at most half a second
                @MainActor func look(_ left: Int) { if NSApp.isActive || left == 0 { show() } else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { look(left - 1) } } }
                look(10)
            default: show()
            }
        }
'''),
('''/// Tells the user when a download has ended, unless the window is in front anyway.
''', '''let labWay = ProcessInfo.processInfo.environment["XDM_LAB"] ?? "?"
nonisolated(unsafe) var labClicked = Date.distantPast
func lab(_ text: String) {
    guard let log = FileHandle(forWritingAtPath: "/tmp/xdm-lab.log") else { return }
    log.seekToEndOfFile(); log.write(Data("      \\(Int(Date().timeIntervalSince(labClicked) * 1000)) ms: \\(text)\\n".utf8)); try? log.close()
}

/// Tells the user when a download has ended, unless the window is in front anyway.
'''),
])
edit('Sources/XDMApp/Main.swift', [
('''    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
''', '''    func applicationDidBecomeActive(_ notification: Notification) { lab("XDM is in front") }
    func applicationDidResignActive(_ notification: Notification) { lab("XDM is no longer in front") }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        let pid = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value ?? 0
        lab("told to open, windows: \\(hasVisibleWindows), by \\(pid) \\(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "?")")
        if labWay != "now", Date().timeIntervalSince(labClicked) < 1 { return false }
'''),
])
