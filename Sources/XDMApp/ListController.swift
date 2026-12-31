import AppKit
import XDMCore

/// The downloads, and everything that can be done with the selected ones.
@MainActor
final class ListController: NSViewController {
    /// What the tabs above the list narrow it down to.
    enum Scope { case all, videos, galleries }

    private let model = Model.shared
    let table = Table()
    private let empty = EmptyView(), everything = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    private let strip = NSStackView(), link = NSTextField(string: ""), get = NSButton(title: "Get Videos…", target: nil, action: nil)
    private var rows: [Item] = []
    private var isFilling = false

    var filter = Filter.all { didSet { if filter != oldValue { refresh(); toTop() } } }
    var search = "" { didSet { if search != oldValue { refresh() } } }
    var scope = Scope.all { didSet { if scope != oldValue { showStrip(); refresh(); toTop() } } }
    /// Opens the window for new links, with some text to start from and the tool that is to read them.
    var onAdd: (String, Tool?) -> Void = { _, _ in }
    var onSetUpBrowser: () -> Void = {}
    /// The second value is true if the user is after another link.
    var onProperties: ([Item], Bool) -> Void = { _, _ in }
    var onSelection: () -> Void = {}

    override func loadView() {
        for column in Column.allCases {
            let new = NSTableColumn(identifier: column.id)
            (new.title, new.width, new.minWidth) = (column.look.title, column.look.width, column.look.least)
            new.resizingMask = column == .name ? [.autoresizingMask, .userResizingMask] : .userResizingMask
            if column.look.title.isEmpty { new.maxWidth = column.look.width; new.resizingMask = [] }
            if [.name, .size, .progress, .folder].contains(column) { new.sortDescriptorPrototype = NSSortDescriptor(key: column.rawValue, ascending: true) }
            new.headerCell.alignment = column.isNumber ? .right : .left
            table.addTableColumn(new)
        }
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.style = .plain
        (table.rowHeight, table.intercellSpacing, table.backgroundColor) = (42, NSSize(width: 6, height: 0), .clear)
        (table.gridStyleMask, table.gridColor) = (.solidHorizontalGridLineMask, .line)
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openOrResume(_:))
        table.onKey = { [weak self] in self?.pressed($0) ?? false }
        table.registerForDraggedTypes([.URL, .string])
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.menu = contextMenu()
        table.setAccessibilityLabel("Downloads")
        everything.whenUsed { [weak self] in
            guard let self else { return }
            if table.selectedRowIndexes.count == rows.count { table.deselectAll(nil) } else { table.selectAll(nil) }
            showChecks()
        }
        (everything.allowsMixedState, everything.toolTip) = (true, "Select all")
        everything.setAccessibilityLabel("Select all")
        everything.sizeToFit()
        everything.setFrameOrigin(NSPoint(x: 9, y: 6))
        table.headerView?.addSubview(everything)
        table.cornerView = nil

        link.whenUsed { [weak self] in self?.getFromPage() }
        get.whenUsed { [weak self] in self?.getFromPage() }
        link.bezelStyle = .roundedBezel
        (link.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        strip.setViews([link, get], in: .leading)
        strip.edgeInsets = NSEdgeInsets(top: 0, left: 10, bottom: 0, right: 10)
        strip.isHidden = true
        empty.onAdd = { [weak self] in self?.addDownload(nil) }
        empty.onSetUpBrowser = { [weak self] in self?.onSetUpBrowser() }

        let card = Card(), scroll = scroller(table), all = NSStackView(views: [strip, scroll])
        (all.orientation, all.spacing) = (.vertical, 6)
        all.edgeInsets = NSEdgeInsets(top: 4, left: 0, bottom: 0, right: 0)
        all.detachesHiddenViews = true
        card.fill(with: all, 4)
        empty.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(empty)
        NSLayoutConstraint.activate([
            strip.widthAnchor.constraint(equalTo: all.widthAnchor), scroll.widthAnchor.constraint(equalTo: all.widthAnchor), strip.heightAnchor.constraint(equalToConstant: 34),
            empty.centerXAnchor.constraint(equalTo: card.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor, constant: 10),
            empty.widthAnchor.constraint(lessThanOrEqualTo: card.widthAnchor, constant: -40),
        ])
        view = card
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(widthChanged), name: NSView.frameDidChangeNotification, object: scroll.contentView)
        model.observe { [weak self] in if let self, isInView { refresh() } }
    }

    private var isInView: Bool { view.window?.isVisible == true && !view.isHiddenOrHasHiddenAncestor }

    override func viewWillAppear() {
        super.viewWillAppear()
        refresh()
    }

    /// The name gets the room that the others leave. The least important column goes if that is too little.
    @objc private func widthChanged() {
        guard let room = table.enclosingScrollView?.contentView.bounds.width, room > 100, let folder = table.tableColumn(withIdentifier: Column.folder.id) else { return }
        if folder.isHidden != (room < 780) { folder.isHidden = room < 780 }
        let others = table.tableColumns.filter { !$0.isHidden && $0.identifier != Column.name.id }.reduce(0) { $0 + $1.width + table.intercellSpacing.width }
        let width = max(Column.name.look.least, room - others - table.intercellSpacing.width)
        if let name = table.tableColumn(withIdentifier: Column.name.id), abs(name.width - width) > 0.5 { name.width = width }
    }

    private func toTop() { if isViewLoaded, !rows.isEmpty { table.scrollRowToVisible(0) } }

    private func isInScope(_ item: Item) -> Bool {
        switch scope {
        case .all: return true
        case .videos: return item.reader == .ytdlp
        case .galleries: return item.reader == .gallery
        }
    }

    func refresh() {
        guard isViewLoaded else { return }
        let words = search.lowercased().split(separator: " "), settings = model.settings
        var new = model.snapshot.items.filter { isInScope($0) && filter.matches($0, settings) }
        if !words.isEmpty {
            new = new.filter { item in
                let text = (item.displayName + " " + (item.page ?? item.url).absoluteString.prefix(300)).lowercased()
                return words.allSatisfy { text.contains($0) }
            }
        }
        if let order = table.sortDescriptors.first { new = sorted(new, order) }
        let isSameList = new.map(\.id) == rows.map(\.id), selected = Set(selection.map(\.id))
        rows = new
        if isSameList {
            table.enumerateAvailableRowViews { view, row in
                guard row >= 0, row < rows.count else { return }
                for n in 0..<view.numberOfColumns { if let cell = view.view(atColumn: n) as? NSView { fill(cell, row) } }
            }
        } else {
            isFilling = true
            table.reloadData()
            table.selectRowIndexes(IndexSet(new.indices.filter { selected.contains(new[$0].id) }), byExtendingSelection: false)
            isFilling = false
            showChecks()
            onSelection()
        }
        empty.isHidden = !new.isEmpty
        if new.isEmpty { empty.show(scope, isFirstTime: !model.snapshot.items.contains(where: isInScope)) }
    }

    private func sorted(_ items: [Item], _ order: NSSortDescriptor) -> [Item] {
        func text(_ key: @escaping (Item) -> String) -> (Item, Item) -> ComparisonResult { { key($0).localizedStandardCompare(key($1)) } }
        func number(_ key: @escaping (Item) -> Int64) -> (Item, Item) -> ComparisonResult { { key($0) < key($1) ? .orderedAscending : key($0) > key($1) ? .orderedDescending : .orderedSame } }
        let states: [Item.State] = [.downloading, .finishing, .looking, .queued, .paused, .failed, .completed]
        let compare: (Item, Item) -> ComparisonResult
        switch Column(rawValue: order.key ?? "") {
        case .name: compare = text(\.displayName)
        case .folder: compare = text(\.folder.path)
        case .size: compare = number { $0.total ?? 0 }
        default: compare = number { Int64(states.firstIndex(of: $0.state) ?? 0) }
        }
        // Equal ones keep their order, which `sorted` alone does not promise.
        return items.enumerated().sorted { a, b in
            let result = compare(a.element, b.element)
            return result == .orderedSame ? a.offset < b.offset : (result == .orderedAscending) == order.ascending
        }.map(\.element)
    }

    private func fill(_ cell: NSView, _ row: Int) {
        let item = rows[row], activity = model.snapshot.activities[item.id]
        switch cell {
        case let cell as CheckCell:
            cell.show(table.selectedRowIndexes.contains(row), item.displayName)
            cell.onChange = { [weak self] in self?.toggle(item.id) }
        case let cell as NameCell: cell.show(item)
        case let cell as ProgressCell: cell.show(item, activity, model.settings)
        case let cell as ActCell:
            cell.show(item)
            cell.onButton = { [weak self] in self?.pressedButton(of: item.id) }
        case let cell as TextCell:
            switch Column(rawValue: cell.identifier?.rawValue ?? "") {
            case .size: cell.show((activity?.total ?? item.total ?? (item.received > 0 ? item.received : nil)).map(Format.bytes) ?? "")
            case .speed: cell.show(activity.map { Format.speed($0.speed) } ?? "")
            case .left: cell.show(activity?.secondsLeft.map(Format.countdown) ?? "")
            default: cell.show(item.folderName)
            }
        default: break
        }
    }

    // MARK: Checkboxes, which are another way to see and change the selection

    private func toggle(_ id: UUID) {
        guard let row = rows.firstIndex(where: { $0.id == id }) else { return }
        if table.selectedRowIndexes.contains(row) { table.deselectRow(row) } else { table.selectRowIndexes([row], byExtendingSelection: true) }
        showChecks()
    }
    private func showChecks() {
        let selected = table.selectedRowIndexes
        table.enumerateAvailableRowViews { view, row in
            if row >= 0, row < rows.count { (view.view(atColumn: 0) as? CheckCell)?.show(selected.contains(row), rows[row].displayName) }
        }
        everything.state = selected.isEmpty ? .off : selected.count == rows.count ? .on : .mixed
    }

    // MARK: Videos and galleries

    private func showStrip() {
        guard isViewLoaded else { return }
        strip.isHidden = scope == .all
        link.placeholderString = scope == .galleries ? "Link of a post, album or profile, for example on Instagram" : "Link of a page with a video, or of a playlist"
        link.setAccessibilityLabel(link.placeholderString)
        get.title = scope == .galleries ? "Get Photos…" : "Get Video…"
    }
    private func getFromPage() {
        onAdd(link.stringValue, scope == .galleries ? .gallery : .ytdlp)
        link.stringValue = ""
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

    var selection: [Item] { isViewLoaded ? table.selectedRowIndexes.filter { $0 < rows.count }.map { rows[$0] } : [] }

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
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SoftRow() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, let column = Column(rawValue: id.rawValue) else { return nil }
        let cell = tableView.makeView(withIdentifier: id, owner: nil) ?? {
            switch column {
            case .check: return CheckCell()
            case .name: return NameCell()
            case .progress: return ProgressCell()
            case .act: return ActCell()
            default: return TextCell(column)
            }
        }()
        fill(cell, row)
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isFilling else { return }
        showChecks()
        onSelection()
    }

    /// A third click on a heading brings back the newest first.
    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) {
        if let before = old.first, let now = tableView.sortDescriptors.first, before.key == now.key, !before.ascending, now.ascending { tableView.sortDescriptors = [] }
        refresh()
    }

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
        DispatchQueue.main.async { self.onAdd(found.map(\.absoluteString).joined(separator: "\n"), nil) }
        return !found.isEmpty
    }

    private func links(in pasteboard: NSPasteboard) -> [URL] {
        let urls = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []).map(\.absoluteString)
        return Links.find(in: (urls.isEmpty ? [pasteboard.string(forType: .string) ?? ""] : urls).joined(separator: "\n"))
    }
}

// MARK: Commands

extension ListController: NSMenuItemValidation {
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        // What acts on the selection needs the list in front. Otherwise a shortcut meant for some text would reach files nobody is looking at.
        let general = [#selector(addDownload(_:)), #selector(paste(_:)), #selector(resumeAll(_:)), #selector(pauseAll(_:)), #selector(clearFinished(_:))]
        if let action = item.action, !general.contains(action) {
            guard let window = view.window, window.isKeyWindow else { return false }
            if action == #selector(trashSelected(_:)), window.firstResponder is NSText { return false }
        }
        return isPossible(item.action)
    }

    func isPossible(_ action: Selector?) -> Bool {
        let items = selection, all = model.snapshot.items
        switch action {
        case #selector(resumeSelected(_:)): return items.contains { [.paused, .failed, .queued].contains($0.state) }
        case #selector(pauseSelected(_:)): return items.contains { $0.state.isActive || $0.state == .queued }
        case #selector(openSelected(_:)), #selector(revealSelected(_:)), #selector(trashSelected(_:)): return items.contains { $0.file != nil }
        case #selector(restartSelected(_:)): return items.contains { [.completed, .failed].contains($0.state) }
        case #selector(removeSelected(_:)), #selector(showProperties(_:)): return !items.isEmpty
        case #selector(copy(_:)): return items.contains { $0.link != nil }
        case #selector(openPage(_:)): return items.count == 1 && items[0].site != nil
        case #selector(fetchLink(_:)): return items.count == 1 && items[0].state.isUnfinished && items[0].site != nil
        case #selector(preferSelected(_:)): return items.contains { $0.state == .queued }
        case #selector(assignSelected(_:)), #selector(classifySelected(_:)): return !items.isEmpty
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
            ("Start", #selector(resumeSelected(_:))), ("Pause", #selector(pauseSelected(_:))), ("Download Again", #selector(restartSelected(_:))), ("Download Next", #selector(preferSelected(_:))), ("Queue", nil), ("Category", nil), ("", nil),
            ("Copy Link", #selector(copy(_:))), ("Open Web Page", #selector(openPage(_:))), ("Get New Link from Web Page", #selector(fetchLink(_:))), ("", nil),
            ("Remove from List", #selector(removeSelected(_:))), ("Move File to Trash", #selector(trashSelected(_:))), ("", nil),
            ("Properties…", #selector(showProperties(_:))),
        ] as [(String, Selector?)] {
            let item = title.isEmpty ? NSMenuItem.separator() : NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            if action == nil, !title.isEmpty { item.submenu = title == "Queue" ? queueMenu() : title == "Category" ? kindMenu() : conversionMenu() }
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

    func queueMenu() -> NSMenu { lazyMenu("Queue") }
    func kindMenu() -> NSMenu { lazyMenu("Category") }
    private func lazyMenu(_ title: String) -> NSMenu {
        let menu = NSMenu(title: title)
        menu.delegate = self
        return menu
    }
    @objc func preferSelected(_ sender: Any?) { model.send(.prefer(selection.filter { $0.state == .queued }.map(\.id))) }
    @objc func assignSelected(_ sender: Any?) {
        guard let text = (sender as? NSMenuItem)?.representedObject as? String, let queue = UUID(uuidString: text) else { return }
        model.send(.assign(selection.map(\.id), queue: queue))
    }
    @objc func classifySelected(_ sender: Any?) {
        guard let text = (sender as? NSMenuItem)?.representedObject as? String else { return }
        model.send(.classify(selection.map(\.id), XDMCore.Category(rawValue: text)))
    }

    @objc func addDownload(_ sender: Any?) { onAdd("", scope == .galleries ? .gallery : scope == .videos ? .ytdlp : nil) }
    @objc func paste(_ sender: Any?) { onAdd(Links.find(in: NSPasteboard.general.string(forType: .string) ?? "").map(\.absoluteString).joined(separator: "\n"), nil) }

    @objc func resumeSelected(_ sender: Any?) { model.send(.resume(selection.map(\.id))) }
    @objc func pauseSelected(_ sender: Any?) { model.send(.pause(selection.map(\.id))) }
    @objc func resumeAll(_ sender: Any?) { model.send(.resume(model.snapshot.items.reversed().filter { [.paused, .failed].contains($0.state) }.map(\.id))) }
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
        func add(_ title: String, _ value: String, _ action: Selector, isOn: Bool) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            (item.target, item.representedObject, item.state) = (self, value, isOn ? .on : .off)
            menu.addItem(item)
        }
        if menu.title == "Queue" {
            let settings = model.settings, now = Set(selection.map { settings.queue(of: $0).id })
            return settings.queues.forEach { add($0.name, $0.id.uuidString, #selector(assignSelected(_:)), isOn: now.contains($0.id)) }
        } else if menu.title == "Category" {
            let now = Set(selection.map(\.kind))
            add("By File Name", "", #selector(classifySelected(_:)), isOn: now.contains(nil))
            menu.addItem(.separator())
            return XDMCore.Category.shown.forEach { add($0.look.title, $0.rawValue, #selector(classifySelected(_:)), isOn: now.contains($0)) }
        }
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
    /// Lines between downloads, but none in the empty space below them.
    override func drawGrid(inClipRect clipRect: NSRect) {
        guard numberOfRows > 0 else { return }
        super.drawGrid(inClipRect: clipRect.intersection(NSRect(x: clipRect.minX, y: 0, width: clipRect.width, height: rect(ofRow: numberOfRows - 1).maxY)))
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
        buttons.setViews([NSButton(title: "New Download…", target: nil, action: nil).whenUsed { [weak self] in self?.onAdd() },
                          NSButton(title: "Set Up Browser…", target: nil, action: nil).whenUsed { [weak self] in self?.onSetUpBrowser() }], in: .center)
        setViews([picture, heading, hint, buttons], in: .center)
        setCustomSpacing(16, after: hint)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ scope: ListController.Scope, isFirstTime: Bool) {
        let texts = [ListController.Scope.all: ("No downloads yet", "Paste a link with ⌘V, or use the button that XDM puts on videos and photos in your browser."),
                     .videos: ("No videos yet", "Paste the link of a page with a video above. yt-dlp reads it and shows the qualities."),
                     .galleries: ("No galleries yet", "Paste the link of a post, album or profile above. gallery-dl fetches its photos.")]
        heading.show(isFirstTime ? texts[scope]!.0 : "Nothing here")
        hint.show(texts[scope]!.1)
        hint.isHidden = !isFirstTime
        buttons.isHidden = !isFirstTime || scope != .all
    }
}
