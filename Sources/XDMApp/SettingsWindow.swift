import AppKit
import ServiceManagement
import XDMCore

@MainActor
final class SettingsWindow: NSWindowController {
    enum Tab: Int { case general, downloads, videos, browser }
    private let tabs: NSTabViewController

    init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        let panes: [(String, String, Pane)] = [("General", "gearshape", GeneralPane()), ("Downloads", "arrow.down.circle", DownloadsPane()),
                                               ("Videos", "film", VideosPane()), ("Browser", "globe", BrowserPane())]
        for (title, symbol, pane) in panes {
            pane.title = title
            let item = NSTabViewItem(viewController: pane)
            item.label = title
            item.image = .symbol(symbol, title)
            tabs.addTabViewItem(item)
        }
        self.tabs = tabs
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func select(_ tab: Tab) { tabs.selectedTabViewItemIndex = tab.rawValue }
}

/// One page of the settings: labels on the left, controls on the right.
@MainActor
class Pane: NSViewController {
    let model = Model.shared
    private var rows: [[NSView]] = []

    /// Adds the rows, from top to bottom.
    func build() {}
    /// Brings changing texts up to date.
    func refresh() {}
    func row(_ label: String, _ content: NSView) { rows.append([NSTextField(labelWithString: label), content]) }

    override func loadView() {
        build()
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 12
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        for (i, row) in rows.enumerated() where row[1] is FolderChooser { grid.row(at: i).center() }
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(grid)
        NSLayoutConstraint.activate([
            box.widthAnchor.constraint(equalToConstant: 580), grid.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            grid.widthAnchor.constraint(lessThanOrEqualToConstant: 540),
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 22), grid.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -22),
        ])
        view = box
        refresh()
        preferredContentSize = box.fittingSize
        model.observe { [weak self] in if self?.view.window?.isVisible == true { self?.refresh() } }
    }
    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
        preferredContentSize = view.fittingSize
    }
    /// What was just typed counts, also if the window is closed or another page chosen right afterwards.
    override func viewWillDisappear() {
        view.window?.makeFirstResponder(nil)
        super.viewWillDisappear()
    }

    func checkbox(_ title: String, _ isOn: Bool, _ change: @escaping (Bool) -> Void) -> NSButton {
        let box = NSButton(checkboxWithTitle: title, target: nil, action: nil)
        box.state = isOn ? .on : .off
        return box.whenUsed { [weak box] in change(box?.state == .on) }
    }
    func choice<T: Equatable>(_ options: [(String, T)], _ now: T, _ change: @escaping (T) -> Void) -> NSPopUpButton {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: options.map { $0.0 })
        menu.selectItem(at: options.firstIndex { $0.1 == now } ?? 0)
        return menu.whenUsed { [weak menu] in if let i = menu?.indexOfSelectedItem, options.indices.contains(i) { change(options[i].1) } }
    }
    func numbers(_ values: [Int], _ now: Int, _ change: @escaping (Int) -> Void) -> NSPopUpButton { choice(values.map { ("\($0)", $0) }, now, change) }
    /// A text that may take several lines.
    func text(_ string: String, isNote: Bool = false) -> NSTextField {
        let label = isNote ? note(string) : NSTextField(wrappingLabelWithString: string)
        label.isSelectable = !isNote
        label.preferredMaxLayoutWidth = 390
        label.widthAnchor.constraint(lessThanOrEqualToConstant: 390).isActive = true
        return label
    }
}

@MainActor
final class GeneralPane: Pane {
    private var atLogin: NSButton?

    override func build() {
        let now = model.settings, model = model
        let folder = FolderChooser(now.folder) { url in model.change { $0.folder = url } }
        folder.widthAnchor.constraint(equalToConstant: 390).isActive = true
        row("Save to:", folder)
        row("", checkbox("Sort files into Videos, Music, Documents and so on", now.usesCategoryFolders) { on in model.change { $0.usesCategoryFolders = on } })
        row("When finished:", checkbox("Show a notification", now.showsNotifications) { on in model.change { $0.showsNotifications = on } })
        let box = checkbox("Open XDM in the menu bar", false) { [weak self] in self?.openAtLogin($0) }
        atLogin = box
        row("At login:", box)
    }
    override func viewWillAppear() {
        super.viewWillAppear()
        showLogin()
    }

    /// The system keeps this setting, and the user can change it in the System Settings as well.
    private func showLogin() { atLogin?.state = SMAppService.mainApp.status == .enabled ? .on : .off }
    private func openAtLogin(_ isOn: Bool) {
        let app = SMAppService.mainApp
        do {
            if isOn { try app.register() } else { try app.unregister() }
        } catch { if app.status != .requiresApproval { NSApp.presentError(error) } }
        if isOn, app.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() } // switched off there, so it has to be switched on there
        showLogin()
    }
}

@MainActor
final class DownloadsPane: Pane, NSTextFieldDelegate {
    private let limit = NSTextField(string: "")
    private var isLimited: NSButton?

    override func build() {
        let now = model.settings, model = model
        row("Connections per file:", numbers([1, 2, 4, 6, 8, 12, 16, 24, 32], now.connections) { n in model.change { $0.connections = n } })
        row("", text("More connections help when a server limits each of them. Eight suits most. Some servers refuse many at once; XDM then makes do with fewer.", isNote: true))
        row("Files at the same time:", numbers([1, 2, 3, 4, 5, 6, 8, 10], now.maximumActive) { n in model.change { $0.maximumActive = n } })
        let box = checkbox("Limit to", now.speedLimit > 0) { [weak self] _ in self?.changeLimit() }
        isLimited = box
        limit.stringValue = String(format: "%g", Double(now.speedLimit > 0 ? now.speedLimit : 5_000_000) / 1e6)
        limit.widthAnchor.constraint(equalToConstant: 56).isActive = true
        limit.delegate = self
        limit.setAccessibilityLabel("Megabytes per second")
        let speed = NSStackView(views: [box, limit, NSTextField(labelWithString: "MB per second in total")])
        speed.alignment = .firstBaseline
        row("Speed:", speed)
    }

    func controlTextDidEndEditing(_ notification: Notification) { changeLimit() }
    private func changeLimit() {
        let megabytes = Double(limit.stringValue.replacingOccurrences(of: ",", with: ".")) ?? 0
        let bytes = isLimited?.state == .on && megabytes > 0 ? Int64(max(0.01, min(10_000, megabytes)) * 1e6) : 0
        if model.settings.speedLimit != bytes { model.change { $0.speedLimit = bytes } }
    }
}

@MainActor
final class VideosPane: Pane, NSTextFieldDelegate {
    private let version = NSTextField(labelWithString: ""), options = NSTextField(string: ""), update = NSButton(title: "Update Now", target: nil, action: nil)

    override func build() {
        let now = model.settings, model = model
        let preferences: [(String, Preference)] = [("H.264, which plays on every Mac", .compatible), ("Best picture for its size (VP9, AV1)", .efficient)]
        row("Offer first:", choice(preferences, now.preference) { p in model.change { $0.preference = p } })
        row("Private videos:", checkbox("Use the browser's sign-in when a site asks for one", now.usesBrowserSession) { on in model.change { $0.usesBrowserSession = on } })

        update.whenUsed { model.updateTool(force: true) }
        version.lineBreakMode = .byTruncatingTail
        version.widthAnchor.constraint(lessThanOrEqualToConstant: 290).isActive = true
        let tool = NSStackView(views: [version, update])
        tool.alignment = .firstBaseline
        row("yt-dlp:", tool)
        row("", checkbox("Keep it up to date", now.updatesTools) { on in model.change { $0.updatesTools = on } })
        let channels: [(String, Tool.Channel)] = [("Stable versions", .stable), ("Nightly versions, with the latest fixes", .nightly)]
        row("", choice(channels, now.ytdlpChannel) { channel in
            model.change { $0.ytdlpChannel = channel }
            model.updateTool(force: true)
        })
        options.stringValue = now.options[.ytdlp] ?? ""
        options.placeholderString = "--embed-metadata --write-subs"
        options.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        options.widthAnchor.constraint(equalToConstant: 390).isActive = true
        options.delegate = self
        row("yt-dlp options:", options)
        row("", text("Added to every video. yt-dlp then does the downloading itself, without XDM's parallel connections.", isNote: true))
    }

    override func refresh() {
        update.isEnabled = !model.isUpdatingTool
        if let share = model.installing {
            version.stringValue = "Downloading… \(Int(share * 100)) %"
        } else {
            version.stringValue = model.isUpdatingTool ? "Checking…" : model.toolError ?? Toolbox.shared.version(of: .ytdlp) ?? "Not installed yet"
        }
        version.toolTip = version.stringValue
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        let text = options.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.settings.options[.ytdlp] ?? "" != text { model.change { $0.options[.ytdlp] = text.isEmpty ? nil : text } }
    }
}

@MainActor
final class BrowserPane: Pane {
    private let state = NSTextField(labelWithString: "")

    override func build() {
        let open = NSPopUpButton(frame: .zero, pullsDown: true)
        open.addItem(withTitle: "Open Extensions Page")
        for browser in BrowserSetup.installed() { open.menu?.addItem(NSMenuItem(browser.name) { BrowserSetup.openExtensionsPage(of: browser.app) }) }
        open.isEnabled = open.numberOfItems > 1
        row("", text("XDM puts a download button on videos in Chrome, Edge, Brave and the other browsers of that family. Setting it up takes a minute:"))
        row("1.", text("Open the page chrome://extensions and turn on Developer mode at the top right. In Edge the switch is in the bar on the left, which a small window hides behind ☰."))
        row("", open)
        row("2.", text("Drag the folder “\(BrowserSetup.folder.lastPathComponent)” onto that page. Or click Load unpacked there, press ⇧⌘G, paste the folder's path and press Return twice."))
        row("", NSStackView(views: [NSButton(title: "Show Folder in Finder", target: nil, action: nil).whenUsed { BrowserSetup.showFolder() },
                                    NSButton(title: "Copy Path", target: nil, action: nil).whenUsed { BrowserSetup.copyPath() }]))
        row("3.", text("Reload pages that were already open. The button appears when the pointer is over a video."))
        row("Status:", state)
    }

    override func refresh() {
        state.stringValue = model.lastCall == nil ? "The extension has not called yet." : "Connected ✓"
        state.textColor = model.lastCall == nil ? .secondaryLabelColor : .systemGreen
    }
}

/// Everything the browser needs from the app.
@MainActor
enum BrowserSetup {
    static var folder: URL { Paths.home.appendingPathComponent("Chrome Extension", isDirectory: true) }
    /// True on the disk image, and for the read-only copy from which macOS runs a downloaded app until it has been moved.
    static var isInTemporaryPlace: Bool { (try? Bundle.main.bundleURL.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true }

    static func prepare() {
        if let source = Bundle.main.resourceURL?.appendingPathComponent("Extension") { _ = try? Browsers.copyExtension(from: source, to: folder) }
        let host = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/xdm-host")
        if FileManager.default.isExecutableFile(atPath: host.path) { Browsers.register(host: host, installed: installed().map(\.name)) }
    }

    static func installed() -> [(name: String, app: URL)] {
        Browsers.known.compactMap { browser in NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundle).map { (browser.name, $0) } }
    }

    static func openExtensionsPage(of app: URL) {
        prepare()
        NSWorkspace.shared.open([URL(string: "chrome://extensions/")!], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
    }

    static func showFolder() {
        prepare()
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    /// The folder is inside ~/Library, which the window for choosing a folder does not show.
    static func copyPath() {
        prepare()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(folder.path, forType: .string)
    }
}
