import AppKit
import XDMCore

/// The selected download on the right: facts, connections and what has happened to it.
@MainActor
final class Inspector: Card {
    private let model = Model.shared
    private let list: ListController
    var onClose: () -> Void = {}

    private let icon = KindIcon(size: 17), name = label(size: 14, weight: .semibold), kind = label(size: 11.5, color: .secondaryLabelColor)
    private let tabs = TabBar([("Details", "info.circle"), ("Segments", "rectangle.split.3x1"), ("Log", "doc.plaintext")], height: 30, size: 11.5, label: "Details of the download")
    private let page = NSView(), hint = note("Select a download to see its details.")
    private let grid = NSGridView(), queue = NSPopUpButton(), category = NSPopUpButton()
    private var values: [String: NSTextField] = [:]
    private lazy var segments = SegmentList()
    private lazy var log: NSTextView = {
        let text = NSTextView()
        (text.isEditable, text.drawsBackground, text.textContainerInset, text.font) = (false, false, NSSize(width: 2, height: 4), .systemFont(ofSize: 11.5))
        text.autoresizingMask = .width
        text.setAccessibilityLabel("Log")
        return text
    }()
    private lazy var details = makeDetails()
    private var shown: Item?, logged: (UUID, Item.State)?

    init(_ list: ListController) {
        self.list = list
        super.init()
        name.lineBreakMode = .byTruncatingMiddle
        hint.alignment = .center
        let close = FlatButton("", "xmark", size: 11).whenUsed { [weak self] in self?.onClose() }
        close.toolTip = "Hide the details"
        close.setAccessibilityLabel("Hide the details")
        let titles = NSStackView(views: [name, kind])
        (titles.orientation, titles.alignment, titles.spacing) = (.vertical, .leading, 2)
        for view in [icon, titles, close, tabs, page, hint] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14), icon.topAnchor.constraint(equalTo: topAnchor, constant: 14), icon.widthAnchor.constraint(equalToConstant: 36), icon.heightAnchor.constraint(equalToConstant: 36),
            titles.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), titles.centerYAnchor.constraint(equalTo: icon.centerYAnchor), titles.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -4),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), close.topAnchor.constraint(equalTo: topAnchor, constant: 10), close.widthAnchor.constraint(equalToConstant: 24), close.heightAnchor.constraint(equalToConstant: 24),
            tabs.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 12), tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8), tabs.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            page.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8), page.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10), page.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10), page.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            hint.centerXAnchor.constraint(equalTo: centerXAnchor), hint.centerYAnchor.constraint(equalTo: centerYAnchor), hint.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, constant: -40),
        ])
        tabs.onChoose = { [weak self] in self?.choose($0) }
        choose(0)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func choose(_ n: Int) {
        page.subviews.forEach { $0.removeFromSuperview() }
        switch n {
        case 0: page.fill(with: scroller(details))
            details.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        case 1:
            let scroll = scroller(segments)
            page.fill(with: scroll)
            segments.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true
        default:
            page.fill(with: scroller(log))
            logged = nil
        }
        refresh()
    }

    // MARK: Details

    private static let facts = ["Status", "Downloaded", "Speed", "Time Left", "Connections", "Quality", "Link", "Save To", "Added", "Finished"]

    private func makeDetails() -> NSView {
        for fact in Self.facts {
            let value = label(size: 12, isNumber: true)
            value.isSelectable = true
            if ["Link", "Save To"].contains(fact) { value.lineBreakMode = .byTruncatingMiddle }
            if fact == "Status" { value.cell?.wraps = true; (value.lineBreakMode, value.maximumNumberOfLines, value.preferredMaxLayoutWidth) = (.byWordWrapping, 5, 165) }
            values[fact] = value
            var content: NSView = value
            if fact == "Link" { content = line(value, "doc.on.doc", "Copy the link") { [weak self] in self?.list.copy(nil) } }
            if fact == "Save To" { content = line(value, "folder", "Show in Finder") { [weak self] in self?.showFolder() } }
            add(fact, content)
        }
        for popup in [queue, category] { popup.controlSize = .small; popup.font = .systemFont(ofSize: 11.5) }
        queue.setAccessibilityLabel("Queue")
        category.setAccessibilityLabel("Category")
        queue.whenUsed { [weak self] in
            guard let self, let item = shown, let id = queue.selectedItem?.representedObject as? UUID else { return }
            model.send(.assign([item.id], queue: id))
        }
        category.whenUsed { [weak self] in
            guard let self, let item = shown else { return }
            model.send(.classify([item.id], category.selectedItem?.representedObject as? XDMCore.Category))
        }
        add("Queue", queue)
        add("Category", category)
        (grid.rowSpacing, grid.columnSpacing, grid.rowAlignment) = (9, 8, .firstBaseline)
        grid.column(at: 1).xPlacement = .fill
        let more = NSButton(title: "Name, Link and Folder…", target: nil, action: nil).whenUsed { [weak self] in self?.list.showProperties(nil) }
        more.controlSize = .small
        more.toolTip = "Change the name, the link or the folder"
        let box = Flipped()
        for view in [grid, more] { view.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(view) }
        box.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 6), grid.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4), grid.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            more.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 14), more.leadingAnchor.constraint(equalTo: grid.leadingAnchor), more.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -8),
        ])
        return box
    }

    private func add(_ title: String, _ content: NSView) {
        let heading = label(title + ":", size: 12, color: .secondaryLabelColor)
        heading.setContentCompressionResistancePriority(.required, for: .horizontal)
        grid.addRow(with: [heading, content])
    }

    private func line(_ value: NSTextField, _ symbol: String, _ title: String, _ body: @escaping () -> Void) -> NSView {
        let button = FlatButton("", symbol, size: 11.5).whenUsed(body)
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.contentTintColor = .secondaryLabelColor
        value.setContentHuggingPriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 22), button.heightAnchor.constraint(equalToConstant: 18)])
        let row = NSStackView(views: [value, button])
        (row.spacing, row.alignment) = (2, .centerY)
        return row
    }

    private func showFolder() {
        guard let item = shown else { return }
        if item.file != nil { list.revealSelected(nil) } else { NSWorkspace.shared.open(item.folder) }
    }

    // MARK: Showing

    func refresh() {
        let selection = list.selection, item = selection.count == 1 ? selection[0] : nil
        shown = item
        for view in [icon, name, kind, tabs, page] { view.isHidden = item == nil }
        hint.isHidden = item != nil
        guard let item else {
            let bytes = selection.reduce(0) { $0 + ($1.total ?? $1.received) }
            return hint.show(selection.isEmpty ? "Select a download to see its details." : "\(selection.count) downloads selected\(bytes > 0 ? ", " + Format.bytes(bytes) : "")")
        }
        let activity = model.snapshot.activities[item.id], total = activity?.total ?? item.total
        icon.kind = item.category
        name.show(item.displayName)
        name.toolTip = item.displayName
        let ending = (item.displayName as NSString).pathExtension.uppercased()
        kind.show([(1...5).contains(ending.count) ? ending + " file" : item.category.look.title, total.map(Format.bytes)].compactMap { $0 }.joined(separator: " · "))
        switch tabs.chosen {
        case 0: showDetails(item, activity)
        case 1: segments.show(item, activity)
        default:
            guard logged?.0 != item.id || logged?.1 != item.state else { return }
            logged = (item.id, item.state)
            let text = Journal.read(item.id)
            log.string = text.isEmpty ? "Nothing has been written down for this download. The log began with version 4." : text
            log.textColor = .labelColor
        }
    }

    private func showDetails(_ item: Item, _ activity: Activity?) {
        let brief = item.brief(activity, model.settings), received = activity?.received ?? item.received, total = activity?.total ?? item.total
        let moment = { (d: Date) in d.formatted(date: .abbreviated, time: .shortened) }
        let texts: [String: String] = [
            "Status": brief.text + (item.note.map { ". " + $0 } ?? ""),
            "Downloaded": item.state == .completed ? "" : received > 0 || total != nil ? Format.bytes(received) + (total.map { " of " + (activity?.isEstimate == true ? "about " : "") + Format.bytes($0) } ?? "") : "",
            "Speed": activity.map { Format.speed($0.speed) } ?? "",
            "Time Left": activity?.secondsLeft.map(Format.countdown) ?? "",
            "Connections": activity.map { "\($0.connections)" + ($0.connections <= model.settings.connections ? " (max. \(model.settings.connections))" : "") } ?? "",
            "Quality": [item.quality?.label, item.quality?.codecs].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "),
            "Link": item.url.isFileURL ? item.url.lastPathComponent : item.url.absoluteString,
            "Save To": item.folderName, "Added": moment(item.added), "Finished": item.finished.map(moment) ?? "",
        ]
        for (n, fact) in Self.facts.enumerated() {
            let text = texts[fact] ?? ""
            values[fact]?.show(text)
            if grid.row(at: n).isHidden != text.isEmpty { grid.row(at: n).isHidden = text.isEmpty }
        }
        values["Status"]?.textColor = brief.color ?? .controlAccentColor
        for fact in ["Link", "Save To"] { values[fact]?.toolTip = texts[fact] }

        // Left alone while one of them is open, and as long as nothing has changed.
        let settings = model.settings, names = settings.queues.map(\.name)
        if queue.itemTitles != names {
            queue.menu?.items = settings.queues.map { choice($0.name, $0.id) }
        }
        let place = settings.queues.firstIndex { $0.id == settings.queue(of: item).id } ?? 0
        if queue.indexOfSelectedItem != place { queue.selectItem(at: place) }
        if category.numberOfItems == 0 {
            category.menu?.items = [choice("By file name", nil)] + XDMCore.Category.shown.map { kind in
                let entry = choice(kind.look.title, kind)
                entry.image = .symbol(kind.look.symbol)
                return entry
            }
        }
        let current = item.kind.flatMap { XDMCore.Category.shown.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        if category.indexOfSelectedItem != current { category.selectItem(at: current) }
        let automatic = "By file name (\(Item.kind(byName: item).look.title))"
        if category.item(at: 0)?.title != automatic { category.item(at: 0)?.title = automatic }
    }

    private func choice(_ title: String, _ value: Any?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = value
        return item
    }
}

extension Item {
    /// What it would be without the user's choice.
    static func kind(byName item: Item) -> XDMCore.Category {
        var plain = item
        plain.kind = nil
        return plain.category
    }
}

/// One line with a bar for each stretch of the file.
@MainActor
final class SegmentList: Flipped {
    private var parts: [Activity.Segment] = [], total: Int64?, message = ""
    private static let height: CGFloat = 34
    private lazy var tall = heightAnchor.constraint(equalToConstant: 60)

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        tall.isActive = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ item: Item, _ activity: Activity?) {
        let new = activity?.segments ?? [], text = new.isEmpty ? (item.state == .completed ? "The file is complete." : "Shown while the download runs.") : ""
        guard new != parts || text != message else { return }
        (parts, total, message) = (new, activity?.total, text)
        tall.constant = max(60, CGFloat(parts.count) * Self.height + 4)
        needsDisplay = true
        setAccessibilityLabel(message.isEmpty ? "\(parts.filter(\.isActive).count) connections work on \(parts.count) parts" : message)
    }

    override func draw(_ dirtyRect: NSRect) {
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        guard message.isEmpty else { return (message as NSString).draw(at: NSPoint(x: 6, y: 10), withAttributes: small) }
        for (n, part) in parts.enumerated() {
            let row = NSRect(x: 4, y: CGFloat(n) * Self.height, width: bounds.width - 8, height: Self.height)
            guard row.intersects(dirtyRect) else { continue }
            let share = part.end > part.start ? (part.filled - part.start) / (part.end - part.start) : 1
            let size = total.map { Format.bytes(Int64(limiting: Double($0) * (part.end - part.start))) } ?? ""
            let right = share >= 0.9999 ? "done" : part.isActive ? "\(Int(share * 100))%" : "waiting", width = (right as NSString).size(withAttributes: small).width
            ("\(n + 1)   \(size)" as NSString).draw(at: NSPoint(x: row.minX, y: row.minY + 6), withAttributes: small)
            (right as NSString).draw(at: NSPoint(x: row.maxX - width, y: row.minY + 6), withAttributes: small)
            let bar = NSRect(x: row.minX, y: row.minY + 23, width: row.width, height: 5)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2.5, yRadius: 2.5).fill()
            guard share > 0 else { continue }
            (share >= 0.9999 ? NSColor.systemGreen : .controlAccentColor).setFill()
            NSBezierPath(roundedRect: NSRect(x: bar.minX, y: bar.minY, width: max(5, bar.width * min(1, share)), height: 5), xRadius: 2.5, yRadius: 2.5).fill()
        }
    }
}
