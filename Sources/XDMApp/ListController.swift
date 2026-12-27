import AppKit
import XDMCore

/// The downloads, and everything that can be done with the selected ones.
@MainActor
final class ListController: NSViewController {
    private let model = Model.shared
    let table = Table()
    private let empty = EmptyView()
    private var rows: [Item] = []

    var filter = Filter.all { didSet { if filter != oldValue { refresh(); if !rows.isEmpty { table.scrollRowToVisible(0) } } } }
    var search = "" { didSet { if search != oldValue { refresh() } } }
    /// Opens the window for new links, with some text to start from.
    var onAdd: (String) -> Void = { _ in }
    var onSetUpBrowser: () -> Void = {}
    /// The second value is true if the user is after another link.
    var onProperties: ([Item], Bool) -> Void = { _, _ in }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("download")))
        table.headerView = nil
        table.style = .inset
        table.rowHeight = 60
        table.allowsMultipleSelection = true
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openOrResume(_:))
        table.onKey = { [weak self] in self?.pressed($0) ?? false }
        table.registerForDraggedTypes([.URL, .string])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.menu = contextMenu()
        table.setAccessibilityLabel("Downloads")

        let scroll = NSScrollView()
        scroll.documentView = table
        (scroll.hasVerticalScroller, scroll.autohidesScrollers) = (true, true)
        scroll.drawsBackground = false
        empty.onAdd = { [weak self] in self?.onAdd("") }
        empty.onSetUpBrowser = { [weak self] in self?.onSetUpBrowser() }

        let box = NSView(frame: NSRect(x: 0, y: 0, width: 660, height: 480))
        for view in [scroll, empty] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: box.topAnchor), scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: box.trailingAnchor),
            empty.centerXAnchor.constraint(equalTo: box.centerXAnchor), empty.centerYAnchor.constraint(equalTo: box.safeAreaLayoutGuide.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualTo: box.widthAnchor, constant: -40),
        ])
        view = box
        model.observe { [weak self] in if self?.view.window?.isVisible == true { self?.refresh() } }
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    private func refresh() {
        guard isViewLoaded else { return }
        let words = search.lowercased().split(separator: " ")
        let new = model.snapshot.items.filter { item in
            let text = (item.displayName + " " + (item.page ?? item.url).absoluteString.prefix(300)).lowercased()
            return filter.matches(item) && words.allSatisfy { text.contains($0) }
        }
        let isSameList = new.map(\.id) == rows.map(\.id), selected = Set(selection.map(\.id))
        rows = new
        if isSameList {
            table.enumerateAvailableRowViews { view, row in
                if row >= 0, row < rows.count, let cell = view.view(atColumn: 0) as? DownloadCell { fill(cell, row) }
            }
        } else {
            table.reloadData()
            table.selectRowIndexes(IndexSet(new.indices.filter { selected.contains(new[$0].id) }), byExtendingSelection: false)
        }
        empty.isHidden = !new.isEmpty
        empty.show(isFirstTime: model.snapshot.items.isEmpty)
    }

    private func fill(_ cell: DownloadCell, _ row: Int) {
        let item = rows[row]
        cell.show(item, model.snapshot.activities[item.id])
        cell.onButton = { [weak self] in self?.pressedButton(of: item.id) }
        cell.onProperties = { [weak self] in if let item = self?.rows.first(where: { $0.id == item.id }) { self?.onProperties([item], false) } }
    }

    private func pressedButton(of id: UUID) {
        guard let item = rows.first(where: { $0.id == id }) else { return }
        switch item.state {
        case .completed: reveal([item])
        case .failed where item.needsLink: onProperties([item], true)
        case .paused, .failed: model.send(.resume([id]))
        default: model.send(.pause([id]))
        }
    }

    private var selection: [Item] { isViewLoaded ? table.selectedRowIndexes.filter { $0 < rows.count }.map { rows[$0] } : [] }

    private func pressed(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }
        switch event.charactersIgnoringModifiers?.unicodeScalars.first.map({ Int($0.value) }) {
        case NSDeleteCharacter, NSBackspaceCharacter, NSDeleteFunctionKey: removeSelected(nil)
        case NSCarriageReturnCharacter, NSEnterCharacter: openOrResume(nil)
        case 32:
            let active = selection.filter { $0.state.isActive || $0.state == .queued }
            if active.isEmpty { resumeSelected(nil) } else { pauseSelected(nil) }
        default: return false
        }
        return true
    }
}

// MARK: Table

extension ListController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: DownloadCell.id, owner: nil) as? DownloadCell ?? DownloadCell()
        fill(cell, row)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { view.window?.toolbar?.validateVisibleItems() }

    /// Finished downloads can be dragged to other apps as files, the others as links.
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> (any NSPasteboardWriting)? {
        let item = rows[row]
        if let file = item.file, FileManager.default.fileExists(atPath: file.path) { return file as NSURL }
        return item.link as NSURL?
    }

    func tableView(_ tableView: NSTableView, validateDrop info: any NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingSource as? NSTableView !== table, !links(in: info.draggingPasteboard).isEmpty else { return [] }
        table.setDropRow(-1, dropOperation: .on)
        return .copy
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: any NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        let found = links(in: info.draggingPasteboard)
        DispatchQueue.main.async { self.onAdd(found.map(\.absoluteString).joined(separator: "\n")) }
        return !found.isEmpty
    }

    private func links(in pasteboard: NSPasteboard) -> [URL] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).map(\.absoluteString)
        return Links.find(in: (urls.isEmpty ? [pasteboard.string(forType: .string) ?? ""] : urls).joined(separator: "\n"))
    }
}

// MARK: Commands

extension ListController: NSMenuItemValidation, NSToolbarItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // What acts on the selection needs the list in front. Otherwise a shortcut meant for some text would reach files nobody is looking at.
        let general = [#selector(addDownload(_:)), #selector(paste(_:)), #selector(resumeAll(_:)), #selector(pauseAll(_:)), #selector(clearFinished(_:))]
        if let action = item.action, !general.contains(action) {
            guard let window = view.window, window.isKeyWindow else { return false }
            if action == #selector(trashSelected(_:)), window.firstResponder is NSText { return false }
        }
        return isPossible(item.action)
    }
    func validateToolbarItem(_ item: NSToolbarItem) -> Bool { isPossible(item.action) }

    private func isPossible(_ action: Selector?) -> Bool {
        let items = selection, all = model.snapshot.items
        switch action {
        case #selector(resumeSelected(_:)): return items.contains { [.paused, .failed].contains($0.state) }
        case #selector(pauseSelected(_:)): return items.contains { $0.state.isActive || $0.state == .queued }
        case #selector(openSelected(_:)), #selector(revealSelected(_:)), #selector(trashSelected(_:)): return items.contains { $0.file != nil }
        case #selector(restartSelected(_:)): return items.contains { [.completed, .failed].contains($0.state) }
        case #selector(removeSelected(_:)), #selector(showProperties(_:)): return !items.isEmpty
        case #selector(copy(_:)): return items.contains { $0.link != nil }
        case #selector(openPage(_:)): return items.count == 1 && items[0].site != nil
        case #selector(fetchLink(_:)): return items.count == 1 && items[0].state.isUnfinished && items[0].site != nil
        case #selector(convertSelected(_:)): return items.contains(where: \.isConvertible)
        case #selector(resumeAll(_:)): return all.contains { [.paused, .failed].contains($0.state) }
        case #selector(pauseAll(_:)): return all.contains { $0.state.isActive || $0.state == .queued }
        case #selector(clearFinished(_:)): return all.contains { $0.state == .completed }
        default: return true
        }
    }

    func contextMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, action) in [
            ("Open", #selector(openSelected(_:))), ("Show in Finder", #selector(revealSelected(_:))), ("Convert To", nil), ("", nil),
            ("Resume", #selector(resumeSelected(_:))), ("Pause", #selector(pauseSelected(_:))), ("Download Again", #selector(restartSelected(_:))), ("", nil),
            ("Copy Link", #selector(copy(_:))), ("Open Web Page", #selector(openPage(_:))), ("Get New Link from Web Page", #selector(fetchLink(_:))), ("", nil),
            ("Remove from List", #selector(removeSelected(_:))), ("Move File to Trash", #selector(trashSelected(_:))), ("", nil),
            ("Properties", #selector(showProperties(_:))),
        ] as [(String, Selector?)] {
            let item = title.isEmpty ? NSMenuItem.separator() : NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if action == nil, !title.isEmpty { item.submenu = conversionMenu() }
            menu.addItem(item)
        }
        return menu
    }

    /// Filled when it opens, because what makes sense depends on the selection.
    func conversionMenu() -> NSMenu {
        let menu = NSMenu(title: "Convert To")
        menu.delegate = self
        return menu
    }

    @objc func addDownload(_ sender: Any?) { onAdd("") }
    @objc func paste(_ sender: Any?) { onAdd(Links.find(in: NSPasteboard.general.string(forType: .string) ?? "").map(\.absoluteString).joined(separator: "\n")) }

    @objc func resumeSelected(_ sender: Any?) { model.send(.resume(selection.map(\.id))) }
    @objc func pauseSelected(_ sender: Any?) { model.send(.pause(selection.map(\.id))) }
    @objc func resumeAll(_ sender: Any?) { model.send(.resume(model.snapshot.items.reversed().map(\.id))) }
    @objc func pauseAll(_ sender: Any?) { model.send(.pause(model.snapshot.items.map(\.id))) }
    @objc func clearFinished(_ sender: Any?) { model.send(.clearFinished) }
    @objc func restartSelected(_ sender: Any?) { model.send(.restart(selection.map(\.id))) }
    @objc func showProperties(_ sender: Any?) { onProperties(selection, false) }
    @objc func convertSelected(_ sender: Any?) {
        guard let format = (sender as? NSMenuItem)?.representedObject as? String, let conversion = Conversion(rawValue: format) else { return }
        model.send(.convert(selection.filter { $0.isConvertible && existing($0) != nil }.map(\.id), conversion))
    }
    /// What starts on the page next goes on with this download.
    @objc func fetchLink(_ sender: Any?) {
        guard let item = selection.first, let page = item.site else { return }
        model.send(.awaitLink(item.id))
        NSWorkspace.shared.open(page)
    }

    @objc func openOrResume(_ sender: Any?) { if selection.contains(where: { $0.file != nil }) { openSelected(nil) } else { resumeSelected(nil) } }
    @objc func openSelected(_ sender: Any?) {
        for item in selection { if let file = existing(item) { NSWorkspace.shared.open(file) } }
    }
    @objc func revealSelected(_ sender: Any?) { reveal(selection) }
    @objc func openPage(_ sender: Any?) { if let page = selection.first?.site { NSWorkspace.shared.open(page) } }
    @objc func copy(_ sender: Any?) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(selection.compactMap { $0.link?.absoluteString }.joined(separator: "\n"), forType: .string)
    }

    @objc func removeSelected(_ sender: Any?) {
        let items = selection, begun = items.filter { $0.state.isUnfinished && ($0.received > 0 || $0.state.isActive) }
        guard !items.isEmpty else { return }
        guard !begun.isEmpty, let window = view.window else { return remove(items) }
        NSAlert(begun.count == 1 ? "Remove the unfinished download?" : "Remove \(begun.count) unfinished downloads?",
                "The part that has already arrived will be deleted.", buttons: ["Remove", "Cancel"])
            .beginSheetModal(for: window) { [weak self] in if $0 == .alertFirstButtonReturn { self?.remove(items) } }
    }
    private func remove(_ items: [Item]) { model.send(.remove(items.map(\.id))) }

    @objc func trashSelected(_ sender: Any?) {
        let items = selection.filter { $0.file != nil }
        NSWorkspace.shared.recycle(items.compactMap(\.file).filter { FileManager.default.fileExists(atPath: $0.path) }) { _, error in
            DispatchQueue.main.async { if let error { NSApp.presentError(error) } else { self.remove(items) } }
        }
    }

    private func reveal(_ items: [Item]) {
        let files = items.compactMap { existing($0) }
        if !files.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(files) }
    }

    /// The finished file, or a word about where it went.
    private func existing(_ item: Item) -> URL? {
        guard let file = item.file else { return nil }
        if FileManager.default.fileExists(atPath: file.path) { return file }
        NSAlert("“\(file.lastPathComponent)” is no longer there", "It was moved, renamed or deleted. Choose Download Again to get it back.").runModal()
        return nil
    }
}

extension ListController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let files = selection.filter(\.isConvertible).compactMap(\.file)
        // A video can become everything that a sound file can.
        guard let file = files.first(where: { XDMCore.Category(filename: $0.lastPathComponent) == .video }) ?? files.first else {
            return menu.addItem(NSMenuItem(title: "Choose a Finished Video or Sound File", action: nil, keyEquivalent: ""))
        }
        for (group, formats) in Conversion.choices(for: file) {
            if menu.numberOfItems > 0 { menu.addItem(.separator()) }
            menu.addItem(NSMenuItem(title: group.name, action: nil, keyEquivalent: ""))
            for format in formats {
                let item = NSMenuItem(title: format.name, action: #selector(convertSelected(_:)), keyEquivalent: "")
                (item.target, item.representedObject, item.indentationLevel) = (self, format.rawValue, 1)
                menu.addItem(item)
            }
        }
    }
}

extension Item {
    /// What to copy as its link. Some streams only exist inside their page, and a file made here has no address at all.
    fileprivate var link: URL? { ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? url : site }
    /// Trying again would not help.
    var needsLink: Bool { state == .failed && errorKind == .expired && source == .file }
}

/// Selects the row under a right-click, and passes keys on.
@MainActor
final class Table: NSTableView {
    var onKey: (NSEvent) -> Bool = { _ in false }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return menu
    }
    override func keyDown(with event: NSEvent) { if !onKey(event) { super.keyDown(with: event) } }
}

@MainActor
final class EmptyView: NSStackView {
    var onAdd: () -> Void = {}, onSetUpBrowser: () -> Void = {}
    private let heading = NSTextField(labelWithString: ""), hint = note(""), buttons = NSStackView()

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        spacing = 8
        let picture = NSImageView(image: .symbol("arrow.down.circle"))
        picture.symbolConfiguration = .init(pointSize: 46, weight: .light)
        picture.contentTintColor = .tertiaryLabelColor
        heading.font = .systemFont(ofSize: 17, weight: .semibold)
        hint.font = .systemFont(ofSize: 13)
        hint.alignment = .center
        hint.preferredMaxLayoutWidth = 380
        buttons.setViews([NSButton(title: "Add Download…", target: nil, action: nil).whenUsed { [weak self] in self?.onAdd() },
                          NSButton(title: "Set Up Browser…", target: nil, action: nil).whenUsed { [weak self] in self?.onSetUpBrowser() }], in: .center)
        setViews([picture, heading, hint, buttons], in: .center)
        setCustomSpacing(16, after: hint)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(isFirstTime: Bool) {
        heading.stringValue = isFirstTime ? "No downloads yet" : "Nothing here"
        hint.stringValue = "Paste a link with ⌘V, or use the button that XDM puts on videos in your browser."
        hint.isHidden = !isFirstTime
        buttons.isHidden = !isFirstTime
    }
}
