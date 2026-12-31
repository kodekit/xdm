import AppKit
import XDMCore

/// Lists the files a web page links to and downloads the chosen ones.
@MainActor
final class GrabWindow: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let model = Model.shared
    private let link = NSTextField(string: ""), find = NSButton(title: "Find Files", target: nil, action: nil), spinner = NSProgressIndicator(), status = note("")
    private let kinds = NSPopUpButton(), everything = NSButton(checkboxWithTitle: "All", target: nil, action: nil), table = NSTableView()
    private let folder: FolderChooser, start = NSButton(title: "Download", target: nil, action: nil)
    private var found: [Grabber.Link] = [], shown: [Grabber.Link] = [], chosen: Set<URL> = [], page: URL?
    private var asking: Task<Void, Never>?

    init(_ text: String) {
        folder = FolderChooser(Model.shared.settings.folder)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 460), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Grabber"
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 480, height: 340)
        link.stringValue = text
        link.placeholderString = "https://example.com/downloads"
        link.setAccessibilityLabel("Web page")
        (link.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        link.whenUsed { [weak self] in self?.look() }
        find.whenUsed { [weak self] in self?.look() }
        (spinner.style, spinner.controlSize, spinner.isDisplayedWhenStopped) = (.spinning, .small, false)
        kinds.setAccessibilityLabel("Kind")
        kinds.whenUsed { [weak self] in self?.filter() }
        everything.allowsMixedState = true
        everything.whenUsed { [weak self] in self?.toggleAll() }
        for (id, width) in [("check", 24), ("name", 330), ("site", 190)] as [(String, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            column.width = width
            if id == "check" { column.maxWidth = width }
            table.addTableColumn(column)
        }
        (table.headerView, table.dataSource, table.delegate, table.style, table.rowHeight, table.usesAlternatingRowBackgroundColors) = (nil, self, self, .plain, 24, true)
        (table.selectionHighlightStyle, table.columnAutoresizingStyle) = (.none, .uniformColumnAutoresizingStyle)
        table.setAccessibilityLabel("Files")
        start.keyEquivalent = "\r"
        start.whenUsed { [weak self] in self?.download() }

        let scroll = NSScrollView()
        (scroll.documentView, scroll.borderType, scroll.hasVerticalScroller, scroll.autohidesScrollers) = (table, .bezelBorder, true, true)
        let top = NSStackView(views: [link, find]), middle = NSStackView(views: [everything, kinds, spinner, status]), bottom = NSStackView(views: [folder, start])
        folder.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentHuggingPriority(.defaultLow, for: .horizontal)
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let all = NSStackView(views: [top, middle, scroll, bottom]), box = NSView()
        (all.orientation, all.alignment, all.spacing) = (.vertical, .leading, 12)
        box.fill(with: all, 18)
        for row in [top, middle, scroll, bottom] { row.widthAnchor.constraint(equalTo: all.widthAnchor).isActive = true }
        window.contentView = box
        window.setContentSize(NSSize(width: 620, height: 460))
        window.initialFirstResponder = link
        window.center()
        show([])
        say("Enter the address of a page to list the files it links to. For videos and galleries, use New Download.")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func say(_ text: String, isError: Bool = false) {
        status.stringValue = text
        status.textColor = isError ? .systemRed : .secondaryLabelColor
    }

    private func look() {
        guard let url = Links.find(in: link.stringValue).first ?? Links.find(in: "https://" + link.stringValue).first else { return say("This is not a web address.", isError: true) }
        asking?.cancel()
        spinner.startAnimation(nil)
        say("Reading the page…")
        show([])
        asking = Task {
            do {
                guard case .grabbed(let links) = try await model.ask(.grab(url)), !Task.isCancelled else { return }
                spinner.stopAnimation(nil)
                page = url
                show(links)
                say(links.isEmpty ? "This page has no links to files. Pages that need JavaScript show theirs only in the browser." : "")
            } catch {
                guard !Task.isCancelled else { return }
                spinner.stopAnimation(nil)
                say(error.localizedDescription, isError: true)
            }
        }
    }

    private func show(_ links: [Grabber.Link]) {
        found = links
        // Pictures are mostly decoration, unless there is nothing else.
        let files = links.filter { $0.kind != .pictures }
        chosen = Set((files.isEmpty ? links : files).map(\.url))
        kinds.menu?.items = [NSMenuItem(title: "All kinds (\(links.count))", action: nil, keyEquivalent: "")] + XDMCore.Category.shown.compactMap { kind in
            let count = links.filter { $0.kind == kind }.count
            guard count > 0 else { return nil }
            let item = NSMenuItem(title: "\(kind.look.title) (\(count))", action: nil, keyEquivalent: "")
            item.representedObject = kind.rawValue
            return item
        }
        kinds.selectItem(at: 0)
        filter()
    }

    private func filter() {
        let kind = kinds.selectedItem?.representedObject as? String
        shown = found.filter { kind == nil || $0.kind.rawValue == kind }
        table.reloadData()
        count()
    }

    /// Only what can be seen is downloaded.
    private var wanted: [Grabber.Link] { shown.filter { chosen.contains($0.url) } }
    private func count() {
        let n = wanted.count
        start.title = n == 0 ? "Download" : "Download \(n) \(n == 1 ? "File" : "Files")"
        start.isEnabled = n > 0
        everything.state = n == 0 ? .off : n == shown.count ? .on : .mixed
        (everything.isEnabled, kinds.isEnabled) = (!shown.isEmpty, !found.isEmpty)
    }
    private func toggleAll() {
        if wanted.count == shown.count { chosen.subtract(shown.map(\.url)) } else { chosen.formUnion(shown.map(\.url)) }
        table.reloadData()
        count()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = shown[row]
        guard tableColumn?.identifier.rawValue == "check" else {
            let field = label(tableColumn?.identifier.rawValue == "name" ? entry.name : entry.url.host ?? "", size: 12.5, color: tableColumn?.identifier.rawValue == "name" ? .labelColor : .secondaryLabelColor)
            field.lineBreakMode = .byTruncatingMiddle
            field.toolTip = entry.url.absoluteString
            return cell(field)
        }
        let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        box.state = chosen.contains(entry.url) ? .on : .off
        box.setAccessibilityLabel(entry.name)
        return box.whenUsed { [weak self, weak box] in
            if box?.state == .on { self?.chosen.insert(entry.url) } else { self?.chosen.remove(entry.url) }
            self?.count()
        }
    }

    private func download() {
        let items = wanted.reversed().map { entry -> Item in
            var item = Item(url: entry.url, title: entry.name, folder: folder.folder)
            item.page = page
            return item
        }
        guard !items.isEmpty else { return NSSound.beep() }
        model.send(.add(items, start: true))
        close()
    }

    override func close() {
        asking?.cancel()
        super.close()
    }
}
