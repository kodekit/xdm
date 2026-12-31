import AppKit
import ServiceManagement
import XDMCore

/// The settings, one part at a time.
@MainActor
final class SettingsPage: NSViewController {
    private static let parts: [(title: String, symbol: String, page: Screen.Page)] = [
        ("General", "gearshape", .general), ("Downloads", "arrow.down.circle", .downloads), ("Tools", "wrench.and.screwdriver", .tools), ("Sign-ins", "person.badge.key", .signIns), ("Browser", "globe", .browser)]
    private let tabs = TabBar(parts.map { ($0.title, $0.symbol) }, height: 32, size: 12, label: "Settings"), box = NSView()
    private var panes: [Int: Pane] = [:]
    private var shown: Pane?

    override func loadView() {
        view = NSView()
        for part in [tabs, box] { part.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(part) }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: view.topAnchor, constant: 6), tabs.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            box.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 4), box.leadingAnchor.constraint(equalTo: view.leadingAnchor), box.trailingAnchor.constraint(equalTo: view.trailingAnchor), box.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        tabs.onChoose = { [weak self] in self?.show($0) }
        show(tabs.chosen)
    }

    func choose(_ page: Screen.Page) { tabs.choose(Self.parts.firstIndex { $0.page == page } ?? 0) }

    private func show(_ n: Int) {
        guard isViewLoaded else { return }
        let pane = panes[n] ?? [GeneralPane.init, DownloadsPane.init, ToolsPane.init, SignInsPane.init, BrowserPane.init][n]()
        guard pane !== shown else { return }
        panes[n] = pane
        shown?.view.removeFromSuperview()
        shown?.removeFromParent()
        addChild(pane)
        box.fill(with: pane.view)
        shown = pane
    }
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
    var width: CGFloat { 580 }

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
            box.widthAnchor.constraint(equalToConstant: width), grid.centerXAnchor.constraint(equalTo: box.centerXAnchor),
            grid.widthAnchor.constraint(lessThanOrEqualToConstant: width - 40),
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

/// What reads the websites and converts files, where each of them is up to, and the options for them.
@MainActor
final class ToolsPane: Pane, NSTextFieldDelegate {
    private struct Line { let state: NSTextField, act: NSButton, remove: NSButton }
    private var lines: [Package: Line] = [:]
    private let options = NSTextField(string: ""), which = NSPopUpButton()
    private var tool: Tool { Tool.allCases[max(0, which.indexOfSelectedItem)] }

    override func build() {
        let now = model.settings, model = model
        for package in Package.allCases {
            let state = NSTextField(labelWithString: ""), act = NSButton(title: "Install", target: nil, action: nil)
            let remove = NSButton(image: .symbol("trash", "Remove \(package.name)"), target: nil, action: nil)
            for button in [act, remove] { button.controlSize = .small }
            state.lineBreakMode = .byTruncatingTail
            act.setAccessibilityLabel("Install or update \(package.name)")
            act.whenUsed { [weak self] in model.tend(to: package, self?.isThere[package] == true ? .update(package) : .install(package)) }
            remove.whenUsed { model.tend(to: package, .uninstall(package)) }
            remove.toolTip = "Remove. It comes back when it is needed."
            let line = NSStackView(views: [state, act, remove])
            line.alignment = .firstBaseline
            state.setContentHuggingPriority(.defaultLow, for: .horizontal)
            state.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            line.widthAnchor.constraint(equalToConstant: 390).isActive = true
            lines[package] = Line(state: state, act: act, remove: remove)
            row(package.name + ":", line)
        }
        row("", text("XDM fetches each of them from its makers when it is needed for the first time.", isNote: true))
        row("Updates:", checkbox("Keep them up to date", now.updatesTools) { on in model.change { $0.updatesTools = on } })
        let channels: [(String, Tool.Channel)] = [("Stable versions of yt-dlp", .stable), ("Nightly versions of yt-dlp, with the latest fixes", .nightly)]
        row("", choice(channels, now.ytdlpChannel) { channel in
            model.change { $0.ytdlpChannel = channel }
            model.tend(to: .ytdlp, .update(.ytdlp))
        })
        let preferences: [(String, Preference)] = [("H.264, which plays on every Mac", .compatible), ("Best picture for its size (VP9, AV1)", .efficient)]
        row("Offer first:", choice(preferences, now.preference) { p in model.change { $0.preference = p } })

        which.addItems(withTitles: Tool.allCases.map(\.name))
        which.setAccessibilityLabel("Tool")
        which.whenUsed { [weak self] in self?.showOptions() }
        options.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        options.delegate = self
        options.setAccessibilityLabel("Options")
        let line = NSStackView(views: [which, options])
        line.alignment = .firstBaseline
        line.widthAnchor.constraint(equalToConstant: 390).isActive = true
        row("Options:", line)
        row("", text("Used for every download with this tool, which then does the downloading itself, without XDM's parallel connections.", isNote: true))
        let config = NSButton(title: "Edit gallery-dl Configuration…", target: nil, action: nil).whenUsed { Self.editConfiguration() }
        config.controlSize = .small
        row("", config)
        showOptions()
    }

    private var isThere: [Package: Bool] = [:]
    override func refresh() {
        for (package, line) in lines {
            let version = Toolbox.shared.version(of: package), isBusy = model.busy.contains(package) || model.installing[package] != nil
            isThere[package] = version != nil
            var text = version.map { [$0, Toolbox.shared.size(of: package).map(Format.bytes)].compactMap { $0 }.joined(separator: " · ") } ?? package.summary
            if let share = model.installing[package] { text = "Installing… \(Int(share * 100)) %" } else if isBusy { text = "Checking…" } else if let problem = model.problems[package] { text = problem }
            if line.state.stringValue != text { (line.state.stringValue, line.state.toolTip) = (text, text + (version == nil ? "" : "\n" + package.summary)) }
            line.state.textColor = model.problems[package] != nil && !isBusy ? .systemRed : version == nil ? .secondaryLabelColor : .labelColor
            let title = version == nil ? "Install" : "Update"
            if line.act.title != title { line.act.title = title }
            line.act.isEnabled = !isBusy
            // Python never changes.
            line.act.isHidden = version != nil && package == .python
            // Without yt-dlp and what runs it XDM would only fetch them again.
            line.remove.isHidden = version == nil || [.python, .ytdlp].contains(package)
            line.remove.isEnabled = !isBusy
        }
    }

    private func showOptions() {
        save()
        shown = tool
        (options.stringValue, options.placeholderString) = (model.settings.options[tool] ?? "", tool.sample)
    }
    /// Whose options the field holds.
    private var shown: Tool?
    private func save() {
        let text = options.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let shown, model.settings.options[shown] ?? "" != text { model.change { $0.options[shown] = text.isEmpty ? nil : text } }
    }
    func controlTextDidEndEditing(_ notification: Notification) { save() }

    /// Opens gallery-dl's own settings, for everything that its options cannot say.
    private static func editConfiguration() {
        let file = GalleryDL.config
        if !FileManager.default.fileExists(atPath: file.path) {
            try? Data("""
                {
                    "#": "All settings are described at https://gdl-org.github.io/docs/configuration.html",
                    "extractor": {
                    }
                }

                """.utf8).write(to: file)
        }
        let editor = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.TextEdit")
        guard let editor else { return NSWorkspace.shared.activateFileViewerSelecting([file]) }
        NSWorkspace.shared.open([file], withApplicationAt: editor, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// The accounts XDM may use, one for each site.
@MainActor
final class SignInsPane: Pane, NSTableViewDataSource, NSTableViewDelegate {
    private let table = NSTableView(), remove = NSButton(title: "Remove", target: nil, action: nil)
    private var entries: [SignIns.Entry] = []

    override func build() {
        let now = model.settings, model = model
        row("Browser:", checkbox("Use its sign-in when a site asks for one", now.usesBrowserSession) { on in model.change { $0.usesBrowserSession = on } })
        row("", text("For downloads that start in the browser. XDM then keeps nothing.", isNote: true))
        for (id, title, width) in [("site", "Site", 120), ("cookies", "Cookies", 52), ("saved", "Saved", 84), ("always", "Use Always", 68)] as [(String, String, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            (column.title, column.width) = (title, width)
            table.addTableColumn(column)
        }
        (table.dataSource, table.delegate, table.usesAlternatingRowBackgroundColors) = (self, self, true)
        (table.style, table.intercellSpacing.width, table.columnAutoresizingStyle) = (.plain, 10, .firstColumnOnlyAutoresizingStyle)
        table.setAccessibilityLabel("Sign-ins")
        let scroll = NSScrollView()
        (scroll.documentView, scroll.borderType, scroll.hasVerticalScroller) = (table, .bezelBorder, true)
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalToConstant: 390), scroll.heightAnchor.constraint(equalToConstant: 150)])
        row("Kept by XDM:", scroll)
        remove.whenUsed { [weak self] in self?.removeSelected() }
        row("", NSStackView(views: [NSButton(title: "Add…", target: nil, action: nil).whenUsed { [weak self] in self?.add() }, remove]))
        row("", text("The easy way: open the site in your browser, click the XDM button in its toolbar, and turn on “Keep my sign-in”. Both tools then use it, also for links you paste here. "
                     + "It stays on this Mac, in a file only you can read. Anyone who has these cookies can use your account.", isNote: true))
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        reload()
    }
    override func refresh() { if view.window != nil { reload() } }
    private func reload() {
        let new = SignIns.all
        if new != entries || table.numberOfRows != new.count {
            entries = new
            table.reloadData()
        }
        remove.isEnabled = table.selectedRow >= 0
    }

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }
    func tableViewSelectionDidChange(_ notification: Notification) { remove.isEnabled = table.selectedRow >= 0 }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = entries[row]
        switch tableColumn?.identifier.rawValue {
        case "always":
            return checkbox("", entry.isAlways) { [weak self] on in
                var entry = entry
                entry.isAlways = on
                self?.keep(entry)
            }
        case "cookies": return NSTextField(labelWithString: "\(entry.cookies.count)")
        case "saved":
            let label = NSTextField(labelWithString: entry.saved.formatted(date: .abbreviated, time: .omitted))
            label.toolTip = entry.expires.map { "Lasts until \($0.formatted(date: .abbreviated, time: .omitted)) at most" }
            return label
        default:
            let label = NSTextField(labelWithString: entry.site)
            label.toolTip = entry.userAgent == nil ? "Pasted" : "From the browser"
            return label
        }
    }

    private func keep(_ entry: SignIns.Entry) {
        do { try SignIns.save(entry) } catch { NSApp.presentError(error) }
        reload()
    }
    private func removeSelected() {
        guard entries.indices.contains(table.selectedRow) else { return }
        do { try SignIns.remove(entries[table.selectedRow].site) } catch { NSApp.presentError(error) }
        reload()
    }

    /// Asks for a site and its cookies in whatever form the user has them.
    private func add() {
        guard let window = view.window else { return }
        let site = NSTextField(string: ""), scroll = NSTextView.scrollableTextView(), text = scroll.documentView as! NSTextView
        site.placeholderString = "instagram.com"
        site.setAccessibilityLabel("Site")
        text.isRichText = false
        text.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        text.setAccessibilityLabel("Cookies")
        scroll.borderType = .bezelBorder
        let always = checkbox("Use it for every download from this site, not only when it asks", false) { _ in }
        let stack = NSStackView(views: [NSTextField(labelWithString: "Site:"), site, NSTextField(labelWithString: "Cookies, as a cookies.txt file, as JSON, or as one line:"), scroll,
                                        NSButton(title: "Choose File…", target: nil, action: nil).whenUsed {
                                            let panel = NSOpenPanel()
                                            if panel.runModal() == .OK, let file = panel.url, let content = try? String(contentsOf: file, encoding: .utf8) { text.string = content }
                                        }, always])
        (stack.orientation, stack.alignment, stack.spacing) = (.vertical, .leading, 6)
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalToConstant: 380), scroll.heightAnchor.constraint(equalToConstant: 110), site.widthAnchor.constraint(equalToConstant: 380)])
        stack.frame.size = stack.fittingSize
        let alert = NSAlert("Add a Sign-in", "Paste the cookies that your browser has for a site.", buttons: ["Add", "Cancel"])
        alert.accessoryView = stack
        alert.window.initialFirstResponder = site
        alert.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .alertFirstButtonReturn, let self else { return }
            let typed = site.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), host = Links.find(in: typed).first?.host ?? typed
            let name = SignIns.site(of: host), cookies = SignIns.cookies(in: text.string, for: name)
            guard !name.isEmpty, !cookies.isEmpty else {
                return DispatchQueue.main.async { NSAlert("There are no cookies for \(name.isEmpty ? "this site" : name) in this text", "Export them while you are signed in there, and paste all of the text.").beginSheetModal(for: window) }
            }
            keep(.init(site: name, cookies: cookies, isAlways: always.state == .on))
        }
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
        state.stringValue = model.isBrowserConnected ? "Connected ✓" : "The extension has not called yet."
        state.textColor = model.isBrowserConnected ? .systemGreen : .secondaryLabelColor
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
