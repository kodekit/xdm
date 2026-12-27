import AppKit
import XDMCore

/// Which downloads the list shows.
enum Filter: Equatable {
    case all, unfinished, finished, kind(XDMCore.Category)

    func matches(_ item: Item) -> Bool {
        switch self {
        case .all: return true
        case .unfinished: return item.state.isUnfinished
        case .finished: return item.state == .completed
        case .kind(let kind): return item.category == kind
        }
    }

    var look: (title: String, symbol: String) {
        switch self {
        case .all: return ("All Downloads", "tray.full")
        case .unfinished: return ("Unfinished", "arrow.down.circle")
        case .finished: return ("Finished", "checkmark.circle")
        case .kind(.video): return ("Videos", "film")
        case .kind(.music): return ("Music", "music.note")
        case .kind(.pictures): return ("Pictures", "photo")
        case .kind(.documents): return ("Documents", "doc.text")
        case .kind(.programs): return ("Programs", "app.badge")
        case .kind(.archives): return ("Archives", "archivebox")
        case .kind(.other): return ("Other", "doc")
        }
    }
}

@MainActor
final class SidebarController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: (Filter) -> Void = { _ in }
    private let table = NSTableView()
    /// Nil is the heading above the kinds.
    private let rows: [Filter?] = [.all, .unfinished, .finished, nil] + XDMCore.Category.allCases.map { Optional(Filter.kind($0)) }

    override func loadView() {
        table.addTableColumn(NSTableColumn(identifier: .init("filter")))
        table.headerView = nil
        table.style = .sourceList
        table.rowSizeStyle = .default
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Filter")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 190, height: 480))
        scroll.documentView = table
        (scroll.hasVerticalScroller, scroll.autohidesScrollers) = (true, true)
        scroll.drawsBackground = false
        view = scroll
        table.selectRowIndexes([0], byExtendingSelection: false)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        table.sizeLastColumnToFit()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool { rows[row] == nil }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { rows[row] != nil }
    func tableViewSelectionDidChange(_ notification: Notification) {
        if rows.indices.contains(table.selectedRow), let filter = rows[table.selectedRow] { onSelect(filter) }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView(), label = NSTextField(labelWithString: rows[row]?.look.title ?? "Kind")
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(label)
        cell.textField = label
        var start = cell.leadingAnchor, gap: CGFloat = 2
        if let symbol = rows[row]?.look.symbol {
            let image = NSImageView(image: .symbol(symbol))
            image.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(image)
            cell.imageView = image
            NSLayoutConstraint.activate([image.leadingAnchor.constraint(equalTo: start, constant: gap), image.centerYAnchor.constraint(equalTo: cell.centerYAnchor), image.widthAnchor.constraint(equalToConstant: 20)])
            (start, gap) = (image.trailingAnchor, 6)
        }
        NSLayoutConstraint.activate([label.leadingAnchor.constraint(equalTo: start, constant: gap), label.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
                                     label.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }
}

@MainActor
final class MainWindow: NSWindowController, NSToolbarDelegate {
    private let model = Model.shared
    private let list: ListController

    init(list: ListController) {
        self.list = list
        let split = NSSplitViewController(), sidebar = SidebarController()
        let left = NSSplitViewItem(sidebarWithViewController: sidebar), right = NSSplitViewItem(viewController: list)
        (left.minimumThickness, left.maximumThickness) = (160, 260)
        right.minimumThickness = 360
        split.addSplitViewItem(left)
        split.addSplitViewItem(right)
        let window = NSWindow(contentViewController: split)
        window.styleMask.insert(.fullSizeContentView)
        window.title = "XDM"
        window.toolbarStyle = .unified
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 860, height: 500))
        window.minSize = NSSize(width: 580, height: 320)
        window.center()
        window.setFrameAutosaveName("Main")
        window.initialFirstResponder = list.table
        super.init(window: window)
        sidebar.onSelect = { [weak list] in list?.filter = $0 }

        let toolbar = NSToolbar(identifier: "Main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        model.observe { [weak self] in self?.refresh() }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func refresh() {
        guard let window else { return }
        let snapshot = model.snapshot, active = snapshot.items.filter(\.state.isActive).count
        var parts: [String] = []
        if active > 0 { parts = ["\(active) running", Format.speed(snapshot.speed)] }
        parts += model.installing.sorted { $0.key.rawValue < $1.key.rawValue }.map { "getting \($0.key.name) \(Int($0.value * 100)) %" }
        let text = parts.filter { !$0.isEmpty }.joined(separator: " · ")
        if window.subtitle != text { window.subtitle = text }
        if window.isVisible { window.toolbar?.validateVisibleItems() }
    }

    // MARK: Toolbar

    private static let items: [(id: NSToolbarItem.Identifier, title: String, symbol: String, action: Selector)] = [
        (.init("add"), "Add Download", "plus", #selector(ListController.addDownload(_:))),
        (.init("resume"), "Resume", "play.fill", #selector(ListController.resumeSelected(_:))),
        (.init("pause"), "Pause", "pause.fill", #selector(ListController.pauseSelected(_:))),
        (.init("remove"), "Remove from List", "trash", #selector(ListController.removeSelected(_:))),
        (.init("properties"), "Properties", "info.circle", #selector(ListController.showProperties(_:))),
    ]
    private static let search = NSToolbarItem.Identifier("search")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator] + Self.items.map(\.id) + [.flexibleSpace, Self.search]
    }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { toolbarDefaultItemIdentifiers(toolbar) }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if id == Self.search {
            let item = NSSearchToolbarItem(itemIdentifier: id)
            item.searchField.placeholderString = "Search"
            item.searchField.whenUsed { [weak list, weak field = item.searchField] in list?.search = field?.stringValue ?? "" }
            return item
        }
        guard let known = Self.items.first(where: { $0.id == id }) else { return nil }
        let item = NSToolbarItem(itemIdentifier: id)
        (item.label, item.toolTip) = (known.title, known.title)
        item.image = .symbol(known.symbol, known.title)
        item.isBordered = true
        (item.target, item.action) = (list, known.action)
        return item
    }
}
