import AppKit
@preconcurrency import UserNotifications
import XDMCore

/// The menu bar item. Its menu is put together when it opens, so it costs nothing while closed.
@MainActor
final class StatusMenu: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model = Model.shared
    private let list: ListController
    private let showWindow: () -> Void, add: () -> Void, showSettings: () -> Void
    private var isBusy: Bool?

    init(_ list: ListController, showWindow: @escaping () -> Void, add: @escaping () -> Void, showSettings: @escaping () -> Void) {
        (self.list, self.showWindow, self.add, self.showSettings) = (list, showWindow, add, showSettings)
        super.init()
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        model.observe { [weak self] in self?.refresh() }
        refresh()
    }

    private func refresh() {
        let busy = model.snapshot.items.contains(where: \.state.isActive)
        guard busy != isBusy else { return }
        isBusy = busy
        item.button?.image = .symbol(busy ? "arrow.down.circle.fill" : "arrow.down.circle", "XDM")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let snapshot = model.snapshot, active = snapshot.items.filter(\.state.isActive)
        for item in active.prefix(6) {
            let name = item.displayName, short = name.count > 46 ? String(name.prefix(45)) + "…" : name
            let share = snapshot.activities[item.id]?.fraction.map { "\(Int($0 * 100)) %  " } ?? ""
            menu.addItem(NSMenuItem(share + short, showWindow))
        }
        if active.count > 6 { menu.addItem(NSMenuItem("\(active.count - 6) more", showWindow)) }
        if !active.isEmpty {
            menu.addItem(NSMenuItem(title: "\(Format.bytes(Int64(snapshot.speed)))/s in total", action: nil, keyEquivalent: ""))
            menu.addItem(.separator())
        }
        menu.addItem(NSMenuItem("Show XDM", showWindow))
        menu.addItem(NSMenuItem("Add Download…", add))
        menu.addItem(.separator())
        for (title, action) in [("Resume All", #selector(ListController.resumeAll(_:))), ("Pause All", #selector(ListController.pauseAll(_:)))] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = list
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem("Settings…", showSettings))
        menu.addItem(NSMenuItem("Quit XDM") { NSApp.terminate(nil) }) // for `terminate` itself macOS would draw a symbol, here alone
    }
}

/// Tells the user when a download has ended, unless the window is in front anyway.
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
        guard !NSApp.isActive, let center else { return }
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

@MainActor
enum MainMenu {
    static func make(_ list: ListController, showSettings: @escaping () -> Void, setUpBrowser: @escaping () -> Void, showWindow: @escaping () -> Void) -> NSMenu {
        func command(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, to target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title), item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            for item in items { menu.addItem(item) }
            item.submenu = menu
            return item
        }
        let services = submenu("Services", []), delete = String(UnicodeScalar(UInt8(NSBackspaceCharacter)))
        let bar = NSMenu()
        bar.addItem(submenu("XDM", [
            NSMenuItem("About XDM") { about() }, .separator(), NSMenuItem("Settings…", key: ",", showSettings), .separator(), services, .separator(),
            command("Hide XDM", #selector(NSApplication.hide(_:)), "h"), command("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            command("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(), command("Quit XDM", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        bar.addItem(submenu("File", [
            command("Add Download…", #selector(ListController.addDownload(_:)), "n", to: list), .separator(),
            command("Open", #selector(ListController.openSelected(_:)), "o", to: list), command("Show in Finder", #selector(ListController.revealSelected(_:)), "r", to: list), .separator(),
            command("Move File to Trash", #selector(ListController.trashSelected(_:)), delete, to: list), command("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        bar.addItem(submenu("Edit", [
            command("Undo", Selector(("undo:")), "z"), command("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            command("Cut", #selector(NSText.cut(_:)), "x"), command("Copy", #selector(NSText.copy(_:)), "c"), command("Paste", #selector(NSText.paste(_:)), "v"),
            command("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))
        bar.addItem(submenu("Downloads", [
            command("Resume", #selector(ListController.resumeSelected(_:)), to: list), command("Pause", #selector(ListController.pauseSelected(_:)), to: list),
            command("Download Again", #selector(ListController.restartSelected(_:)), to: list), .separator(),
            command("Resume All", #selector(ListController.resumeAll(_:)), to: list), command("Pause All", #selector(ListController.pauseAll(_:)), ".", to: list), .separator(),
            command("Open Web Page", #selector(ListController.openPage(_:)), to: list), command("Remove from List", #selector(ListController.removeSelected(_:)), to: list),
            command("Clear Finished", #selector(ListController.clearFinished(_:)), "k", to: list),
        ]))
        bar.addItem(submenu("View", [command("Show or Hide Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])]))
        let window = submenu("Window", [
            command("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), command("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            NSMenuItem("Downloads", key: "0", showWindow), .separator(), command("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        bar.addItem(window)
        let help = submenu("Help", [NSMenuItem("Set Up Browser…", setUpBrowser)])
        bar.addItem(help)
        NSApp.servicesMenu = services.submenu
        NSApp.windowsMenu = window.submenu
        NSApp.helpMenu = help.submenu
        return bar
    }

    private static func about() {
        let credits = NSMutableAttributedString(string: "Videos from websites are found with yt-dlp (public domain).\nFFmpeg (LGPL 2.1) and LAME (LGPL 2) join and convert them.",
                                                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: credits.length))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
