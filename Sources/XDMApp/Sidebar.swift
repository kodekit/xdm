import AppKit
import XDMCore

/// States, kinds and queues, each with the number of its downloads.
@MainActor
final class Sidebar: NSView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Row: Equatable { case filter(Filter), heading(String) }
    var onSelect: (Filter) -> Void = { _ in }
    private let model = Model.shared
    private let table = NSTableView()
    private var rows: [Row] = [], counts: [Filter: Int] = [:]
    private var chosen = Filter.all
    private var closed = Set(UserDefaults.standard.stringArray(forKey: "ClosedGroups") ?? [])
    private var isFilling = false

    init() {
        super.init(frame: .zero)
        table.addTableColumn(NSTableColumn(identifier: .init("filter")))
        table.headerView = nil
        table.style = .plain
        (table.rowHeight, table.intercellSpacing, table.backgroundColor) = (32, NSSize(width: 0, height: 1), .clear)
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self
        table.setAccessibilityLabel("Filter")
        fill(with: scroller(table), 6)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        table.sizeLastColumnToFit()
    }

    func refresh() {
        let settings = model.settings
        var new = Filter.states.map(Row.filter)
        func group(_ title: String, _ filters: [Filter]) { new += [.heading(title)] + (closed.contains(title) ? [] : filters.map(Row.filter)) }
        group("Categories", XDMCore.Category.shown.map(Filter.kind))
        if settings.queues.count > 1 { group("Queues", settings.queues.map { .queue($0.id) }) }
        var sums: [Filter: Int] = [:]
        for item in model.snapshot.items {
            let state: Filter
            switch item.state {
            case .looking, .downloading, .finishing: state = .downloading
            case .queued: state = .queued
            case .paused: state = .paused
            case .completed: state = .completed
            case .failed: state = .failed
            }
            for filter in [.all, state, .kind(item.category), .queue(settings.queue(of: item).id)] { sums[filter, default: 0] += 1 }
        }
        guard new != rows || sums != counts || names != settings.queues.map(\.name) else { return }
        (rows, counts, names) = (new, sums, settings.queues.map(\.name))
        isFilling = true
        table.reloadData()
        let row = rows.firstIndex(of: .filter(chosen))
        table.selectRowIndexes([row ?? 0], byExtendingSelection: false)
        isFilling = false
        // Its group was closed, or its queue is gone.
        if row == nil { chosen = .all; onSelect(.all) }
    }
    private var names: [String] = []

    private func toggle(_ title: String) {
        if closed.remove(title) == nil { closed.insert(title) }
        UserDefaults.standard.set(Array(closed), forKey: "ClosedGroups")
        refresh()
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { if case .filter = rows[row] { return true }; return false }
    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat { if case .heading = rows[row] { return 40 }; return 32 }
    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { AccentRow() }
    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isFilling, rows.indices.contains(table.selectedRow), case .filter(let filter) = rows[table.selectedRow] else { return }
        chosen = filter
        onSelect(filter)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .heading(let title):
            let button = FlatButton(title, nil, size: 12, weight: .semibold), box = NSView()
            button.image = .symbol(closed.contains(title) ? "chevron.right" : "chevron.down", closed.contains(title) ? "closed" : "open")
            button.symbolConfiguration = .init(pointSize: 9, weight: .bold)
            (button.imagePosition, button.contentTintColor, button.alignment) = (.imageTrailing, .secondaryLabelColor, .left)
            button.whenUsed { [weak self] in self?.toggle(title) }
            button.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(button)
            NSLayoutConstraint.activate([button.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 6), button.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4)])
            return box
        case .filter(let filter):
            let (title, symbol, color) = look(of: filter)
            return SidebarCell(title, symbol, color, counts[filter] ?? 0)
        }
    }

    private func look(of filter: Filter) -> (String, String, NSColor) {
        switch filter {
        case .all: return ("All Downloads", "tray.and.arrow.down", .labelColor)
        case .downloading: return ("Downloading", "arrow.down.to.line", .labelColor)
        case .queued: return ("Queued", "clock", .labelColor)
        case .paused: return ("Paused", "pause", .labelColor)
        case .completed: return ("Completed", "checkmark", .labelColor)
        case .failed: return ("Failed", "xmark", .systemRed)
        case .kind(let kind): return kind.look
        case .queue(let id):
            let queue = model.settings.queue(id)
            return (queue.name, queue.schedule.isOn ? "calendar.badge.clock" : "square.3.layers.3d", .labelColor)
        }
    }
}

/// The chosen row in the accent colour, also while another list has the keyboard.
@MainActor
private final class AccentRow: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

@MainActor
private final class SidebarCell: NSTableCellView {
    private final class Badge: NSView {
        var isOnAccent = false { didSet { needsDisplay = true } }
        override func draw(_ dirtyRect: NSRect) {
            (isOnAccent ? NSColor.white.withAlphaComponent(0.25) : NSColor.labelColor.withAlphaComponent(0.07)).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2).fill()
        }
    }
    private let badge = Badge(), number: NSTextField, picture: NSImageView, color: NSColor, name: NSTextField

    init(_ title: String, _ symbol: String, _ color: NSColor, _ count: Int) {
        (name, number, self.color) = (label(title), label("\(count)", size: 11, weight: .medium, isNumber: true), color)
        picture = NSImageView(image: .symbol(symbol))
        super.init(frame: .zero)
        textField = name
        picture.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        picture.setAccessibilityElement(false)
        number.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [picture, name, badge] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        number.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(number)
        let snug = badge.widthAnchor.constraint(equalToConstant: 24)
        snug.priority = .defaultHigh
        NSLayoutConstraint.activate([
            picture.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 20), picture.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 38), name.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -4),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), badge.centerYAnchor.constraint(equalTo: centerYAnchor), badge.heightAnchor.constraint(equalToConstant: 19),
            badge.widthAnchor.constraint(greaterThanOrEqualToConstant: 24), badge.widthAnchor.constraint(greaterThanOrEqualTo: number.widthAnchor, constant: 12), snug,
            number.centerXAnchor.constraint(equalTo: badge.centerXAnchor), number.centerYAnchor.constraint(equalTo: badge.centerYAnchor),
        ])
        paint()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle { didSet { paint() } }
    private func paint() {
        let isChosen = backgroundStyle == .emphasized
        name.textColor = isChosen ? .white : .labelColor
        number.textColor = isChosen ? .white : .secondaryLabelColor
        picture.contentTintColor = isChosen ? .white : color
        badge.isOnAccent = isChosen
    }
}
