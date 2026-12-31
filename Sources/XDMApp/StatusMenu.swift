import AppKit
@preconcurrency import UserNotifications
import XDMCore

/// The menu bar item. Its menu is put together when it opens, so it costs nothing while closed.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let snapshot: () -> DownloadManager.Snapshot, show: (Screen) -> Void
    private let order: (@escaping @Sendable (DownloadManager) async -> Void) -> Void
    private var isBusy: Bool?

    init(snapshot: @escaping () -> DownloadManager.Snapshot, show: @escaping (Screen) -> Void, order: @escaping (@escaping @Sendable (DownloadManager) async -> Void) -> Void) {
        (self.snapshot, self.show, self.order) = (snapshot, show, order)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        mark(isBusy: false)
    }

    func mark(isBusy: Bool) {
        guard isBusy != self.isBusy else { return }
        self.isBusy = isBusy
        item.button?.image = Self.icon(isFilled: isBusy)
    }

    /// An arrow in a circle. Drawn here because the system's symbols take more memory than the rest of the menu bar item.
    private static func icon(isFilled: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            let circle = NSBezierPath(ovalIn: NSRect(x: 1.75, y: 1.75, width: 14.5, height: 14.5)), arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 9, y: 12.9))
            arrow.line(to: NSPoint(x: 9, y: 5.4))
            arrow.move(to: NSPoint(x: 5.9, y: 8.4))
            arrow.line(to: NSPoint(x: 9, y: 5.3))
            arrow.line(to: NSPoint(x: 12.1, y: 8.4))
            (circle.lineWidth, arrow.lineWidth, arrow.lineCapStyle, arrow.lineJoinStyle) = (1.4, 1.6, .round, .round)
            NSColor.black.set()
            circle.stroke()
            if isFilled {
                circle.fill()
                NSGraphicsContext.current?.compositingOperation = .destinationOut
            }
            arrow.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "XDM"
        return image
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let snapshot = snapshot(), active = snapshot.items.filter(\.state.isActive), show = show, order = order
        for item in active.prefix(6) {
            let name = item.displayName, short = name.count > 46 ? String(name.prefix(45)) + "…" : name
            let share = snapshot.activities[item.id]?.fraction.map { "\(Int($0 * 100)) %  " } ?? ""
            menu.addItem(NSMenuItem(share + short) { show(.list) })
        }
        if active.count > 6 { menu.addItem(NSMenuItem("\(active.count - 6) more") { show(.list) }) }
        if !active.isEmpty {
            menu.addItem(NSMenuItem(title: "\(Format.bytes(Int64(snapshot.speed)))/s in total", action: nil, keyEquivalent: ""))
            menu.addItem(.separator())
        }
        menu.addItem(NSMenuItem("Show XDM") { show(.list) })
        menu.addItem(NSMenuItem("Add Download…") { show(.add("")) })
        menu.addItem(.separator())
        let isWaiting = snapshot.items.contains { [.paused, .failed].contains($0.state) }, isRunning = snapshot.items.contains { $0.state.isActive || $0.state == .queued }
        let resume = NSMenuItem("Resume All") { order { manager in await manager.resume(manager.snapshot.items.reversed().filter { [.paused, .failed].contains($0.state) }.map(\.id)) } }
        let pause = NSMenuItem("Pause All") { order { manager in await manager.pause(manager.snapshot.items.map(\.id)) } }
        menu.autoenablesItems = false
        (resume.isEnabled, pause.isEnabled) = (isWaiting, isRunning)
        [resume, pause, .separator()].forEach(menu.addItem)
        menu.addItem(NSMenuItem("Settings…") { show(.settings(.general)) })
        menu.addItem(NSMenuItem("Quit XDM") { NSApp.leave() }) // for `terminate` itself macOS would draw a symbol, here alone
    }

    func menuDidClose(_ menu: NSMenu) { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { releaseFreeMemory() } }
}

/// Tells the user when a download has ended.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// When the Finder was last asked to show a file because someone clicked a notification.
    private(set) var clicked = Date.distantPast
    private lazy var center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleIdentifier != nil else { return nil } // only apps have one
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        return center
    }()

    func tell(about item: Item) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = item.state == .completed ? "Download finished" : "Download failed"
        content.body = item.state == .completed ? item.displayName : "\(item.displayName): \(item.error ?? "")"
        if let file = item.file { content.userInfo = ["file": file.path] }
        let request = UNNotificationRequest(identifier: item.id.uuidString, content: content, trigger: nil)
        center.requestAuthorization(options: [.alert]) { isAllowed, _ in if isAllowed { UNUserNotificationCenter.current().add(request) } }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse, withCompletionHandler done: @escaping () -> Void) {
        let file = response.notification.request.content.userInfo["file"] as? String
        DispatchQueue.main.async { if let file { self.show(URL(fileURLWithPath: file)) } }
        done()
    }

    private func show(_ file: URL) {
        clicked = Date()
        NSWorkspace.shared.activateFileViewerSelecting([file])
    }
}
