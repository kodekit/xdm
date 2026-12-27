// proto WHAT...: the smallest programs of their kind, to see what each part costs. Runs until it is ended.
import AppKit
let what = Set(CommandLine.arguments.dropFirst())
if what.contains("nothing") { RunLoop.main.run(until: .distantFuture) }
final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in t: NSTableView) -> Int { 8 }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let a = NSTextField(labelWithString: "Big Buck Bunny - Official Blender Foundation Short Film \(row).mp4"), b = NSTextField(labelWithString: "12.3 MB of 356.1 MB · 3 % · 4.1 MB/s · 1 min left · 8 connections"), s = NSStackView(views: [a, b])
        b.font = .systemFont(ofSize: 11); b.textColor = .secondaryLabelColor; s.orientation = .vertical; s.alignment = .leading; return s
    }
}
final class Drawn: NSView {
    override var isFlipped: Bool { true }
    override func draw(_ r: NSRect) {
        NSColor.windowBackgroundColor.setFill(); r.fill()
        for i in 0..<8 {
            let y = Double(i) * 60
            ("Big Buck Bunny - Official Blender Foundation Short Film \(i).mp4" as NSString).draw(at: NSPoint(x: 50, y: y + 10), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: NSColor.labelColor])
            ("12.3 MB of 356.1 MB · 3 % · 4.1 MB/s · 1 min left · 8 connections" as NSString).draw(at: NSPoint(x: 50, y: y + 34), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        }
    }
}
@MainActor final class D: NSObject, NSApplicationDelegate {
    var item: NSStatusItem?, window: NSWindow?, rows = Rows()
    func applicationDidFinishLaunching(_ n: Notification) {
        if what.contains("symbol") { item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item?.button?.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "XDM"); item?.menu = NSMenu() }
        if what.contains("drawn") {
            item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength); item?.menu = NSMenu()
            let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in let p = NSBezierPath(ovalIn: NSRect(x: 2, y: 2, width: 14, height: 14)); p.move(to: NSPoint(x: 9, y: 13)); p.line(to: NSPoint(x: 9, y: 5)); p.stroke(); return true }
            image.isTemplate = true; item?.button?.image = image
        }
        guard what.contains(where: { $0.hasPrefix("window") }) else { return }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 500), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: true)
        if what.contains("8bit") { w.depthLimit = .twentyfourBitRGB }
        let table = NSTableView(); table.addTableColumn(NSTableColumn(identifier: .init("a"))); table.headerView = nil; table.rowHeight = 60; table.dataSource = rows; table.delegate = rows
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 660, height: 500)); scroll.documentView = table; scroll.hasVerticalScroller = true
        if what.contains("window-table") { w.contentView = scroll }
        if what.contains("window-drawn") { w.contentView = Drawn() }
        if what.contains("window-full") || what.contains("window-split") {
            let split = NSSplitViewController(), left = NSViewController(), right = NSViewController(), list = NSTableView()
            list.addTableColumn(NSTableColumn(identifier: .init("b"))); list.headerView = nil; list.style = .sourceList; let s = NSScrollView(frame: NSRect(x: 0, y: 0, width: 190, height: 500)); s.documentView = list; s.drawsBackground = false
            left.view = s; right.view = scroll; split.addSplitViewItem(NSSplitViewItem(sidebarWithViewController: left)); split.addSplitViewItem(NSSplitViewItem(viewController: right)); w.contentViewController = split; w.setContentSize(NSSize(width: 860, height: 500))
            if what.contains("window-full") { w.styleMask.insert(.fullSizeContentView); w.toolbarStyle = .unified; w.toolbar = NSToolbar(identifier: "a") }
        }
        w.center(); w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); window = w
        if what.contains("closes") { DispatchQueue.main.asyncAfter(deadline: .now() + 2) { w.close(); self.window = nil } }
    }
}
MainActor.assumeIsolated {
    let d = D(); NSApplication.shared.delegate = d; NSApp.setActivationPolicy(what.contains { $0.hasPrefix("window") } ? .regular : .accessory); withExtendedLifetime(d) { NSApp.run() }
}
