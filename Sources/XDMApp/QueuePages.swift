import AppKit
import XDMCore

/// When each queue may download.
@MainActor
final class SchedulerPane: Pane {
    private let which = NSPopUpButton(), start = NSDatePicker(), stop = NSDatePicker(), state = NSTextField(wrappingLabelWithString: "")
    private let days = NSSegmentedControl(labels: Array(repeating: "", count: 7), trackingMode: .selectAny, target: nil, action: nil)
    private lazy var isOn = checkbox("Download only at these hours", false) { [weak self] _ in self?.change() }
    private var chosen = DownloadQueue.main.id
    /// The week as this Mac's region counts it. 1 is Sunday.
    private let order = (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 }

    override func build() {
        which.setAccessibilityLabel("Queue")
        which.whenUsed { [weak self] in
            guard let self, model.settings.queues.indices.contains(which.indexOfSelectedItem) else { return }
            choose(model.settings.queues[which.indexOfSelectedItem].id)
        }
        for (picker, name) in [(start, "Start"), (stop, "Stop")] {
            (picker.datePickerStyle, picker.datePickerElements) = (.textFieldAndStepper, .hourMinute)
            picker.setAccessibilityLabel(name)
            picker.whenUsed { [weak self] in self?.change() }
        }
        for (n, day) in order.enumerated() {
            days.setLabel(Calendar.current.shortStandaloneWeekdaySymbols[day - 1], forSegment: n)
            days.setWidth(50, forSegment: n)
        }
        days.setAccessibilityLabel("Days")
        days.whenUsed { [weak self] in self?.change() }
        let hours = NSStackView(views: [start, NSTextField(labelWithString: "until"), stop])
        hours.alignment = .firstBaseline
        row("Queue:", which)
        row("Schedule:", isOn)
        row("From:", hours)
        row("Starts on:", days)
        state.preferredMaxLayoutWidth = 390
        state.widthAnchor.constraint(lessThanOrEqualToConstant: 390).isActive = true
        row("Now:", state)
        row("", text("Downloads wait in the queue until its hours begin, pause when they end, and go on the next time. A stop before the start means the next morning. "
                     + "Start on a single download works at any time. XDM has to be running, and the Mac has to be awake.", isNote: true))
    }

    func choose(_ id: UUID) {
        chosen = id
        if isViewLoaded { refresh() }
    }

    override func refresh() {
        let queue = model.settings.queue(chosen), schedule = queue.schedule, names = model.settings.queues.map(\.name)
        chosen = queue.id
        if which.itemTitles != names { which.menu?.items = names.map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") } }
        which.selectItem(at: model.settings.queues.firstIndex { $0.id == queue.id } ?? 0)
        isOn.state = schedule.isOn ? .on : .off
        for (picker, minutes) in [(start, schedule.start), (stop, schedule.stop)] {
            if minutes != Self.minutes(picker.dateValue) { picker.dateValue = Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date() }
            picker.isEnabled = schedule.isOn
        }
        for (n, day) in order.enumerated() { days.setSelected(schedule.days.contains(day), forSegment: n) }
        days.isEnabled = schedule.isOn
        let next = schedule.opening().map { "The next start is " + $0.short + "." } ?? "No day is chosen, so it never starts by itself."
        state.show(!schedule.isOn ? "No schedule. Downloads start as soon as there is room." : schedule.isOpen() ? "Within its hours. " + next : "Waiting. " + next)
    }

    private static func minutes(_ date: Date) -> Int { let c = Calendar.current.dateComponents([.hour, .minute], from: date); return c.hour! * 60 + c.minute! }

    private func change() {
        let schedule = Schedule(isOn: isOn.state == .on, start: Self.minutes(start.dateValue), stop: Self.minutes(stop.dateValue), days: Set(order.enumerated().filter { days.isSelected(forSegment: $0.offset) }.map(\.element)))
        let id = chosen
        model.change { settings in if let n = settings.queues.firstIndex(where: { $0.id == id }) { settings.queues[n].schedule = schedule } }
        refresh()
    }
}

/// The queues and what can be done with each.
@MainActor
final class QueuesPane: Pane, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let table = NSTableView()
    private let remove = NSButton(title: "Remove", target: nil, action: nil), start = NSButton(title: "Start All", target: nil, action: nil)
    private let stop = NSButton(title: "Pause All", target: nil, action: nil), hours = NSButton(title: "Schedule…", target: nil, action: nil)
    private var rows: [Row] = []
    var onSchedule: (UUID) -> Void = { _ in }

    private struct Row: Equatable { var queue: DownloadQueue, running = 0, waiting = 0, paused = 0 }

    override func build() {
        for (id, title, width) in [("name", "Queue", 150), ("running", "Running", 60), ("waiting", "Queued", 60), ("paused", "Paused", 60), ("limit", "At Once", 90), ("hours", "Hours", 130)] as [(String, String, CGFloat)] {
            let column = NSTableColumn(identifier: .init(id))
            (column.title, column.width) = (title, width)
            table.addTableColumn(column)
        }
        (table.dataSource, table.delegate, table.style, table.rowHeight) = (self, self, .plain, 30)
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.setAccessibilityLabel("Queues")
        let scroll = NSScrollView()
        (scroll.documentView, scroll.borderType, scroll.hasVerticalScroller, scroll.autohidesScrollers) = (table, .bezelBorder, true, true)
        NSLayoutConstraint.activate([scroll.widthAnchor.constraint(equalToConstant: 640), scroll.heightAnchor.constraint(equalToConstant: 210)])
        row("", scroll)
        let add = NSButton(title: "Add Queue", target: nil, action: nil).whenUsed { [weak self] in self?.add() }
        remove.whenUsed { [weak self] in self?.removeChosen() }
        start.whenUsed { [weak self] in self?.tell { .resume($0) } }
        stop.whenUsed { [weak self] in self?.tell { .pause($0) } }
        hours.whenUsed { [weak self] in if let self, let queue = chosen { onSchedule(queue.id) } }
        row("", NSStackView(views: [add, remove, NSView(), start, stop, hours]))
        row("", text("Put downloads into a queue with a right-click on them, or in their details. Double-click a name to change it. “At Once” limits a queue on top of the "
                     + "limit for all downloads in the settings.", isNote: true))
    }
    override var width: CGFloat { 720 }

    private var chosen: DownloadQueue? { rows.indices.contains(table.selectedRow) ? rows[table.selectedRow].queue : nil }

    override func refresh() {
        let settings = model.settings
        var new = settings.queues.map { Row(queue: $0) }
        let places = Dictionary(uniqueKeysWithValues: new.enumerated().map { ($1.queue.id, $0) })
        for item in model.snapshot.items {
            guard let n = places[settings.queue(of: item).id] else { continue }
            if item.state.isActive { new[n].running += 1 } else if item.state == .queued { new[n].waiting += 1 } else if item.state != .completed { new[n].paused += 1 }
        }
        // Not in the middle of typing a name.
        if new != rows, table.currentEditor() == nil, !(view.window?.firstResponder is NSTextView) {
            let before = table.selectedRow
            rows = new
            table.reloadData()
            table.selectRowIndexes([max(0, min(before, rows.count - 1))], byExtendingSelection: false)
        }
        showButtons()
    }
    private func showButtons() {
        let row = rows.indices.contains(table.selectedRow) ? rows[table.selectedRow] : nil
        remove.isEnabled = row != nil && row?.queue.id != DownloadQueue.main.id
        start.isEnabled = (row?.waiting ?? 0) + (row?.paused ?? 0) > 0
        stop.isEnabled = (row?.waiting ?? 0) + (row?.running ?? 0) > 0
        hours.isEnabled = row != nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ notification: Notification) { showButtons() }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let entry = rows[row], id = entry.queue.id, model = model
        switch tableColumn?.identifier.rawValue {
        case "name":
            let cell = NSTableCellView(), name = NSTextField(string: entry.queue.name)
            (name.isBordered, name.drawsBackground, name.isEditable, name.delegate, name.identifier) = (false, false, id != DownloadQueue.main.id, self, .init(id.uuidString))
            name.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(name)
            cell.textField = name
            NSLayoutConstraint.activate([name.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), name.trailingAnchor.constraint(equalTo: cell.trailingAnchor), name.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
            return cell
        case "limit":
            let menu = choice([("No limit", 0)] + [1, 2, 3, 4, 5, 6, 8, 10].map { ("\($0)", $0) }, entry.queue.maximumActive) { n in
                model.change { settings in if let i = settings.queues.firstIndex(where: { $0.id == id }) { settings.queues[i].maximumActive = n } }
            }
            (menu.controlSize, menu.isBordered) = (.small, false)
            menu.setAccessibilityLabel("Downloads at once")
            return menu
        case "hours":
            let hours = entry.queue.schedule
            func clock(_ minutes: Int) -> String { (Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()).formatted(date: .omitted, time: .shortened) }
            return plain(hours.isOn ? clock(hours.start) + " – " + clock(hours.stop) : "Always")
        case "running": return plain("\(entry.running)")
        case "waiting": return plain("\(entry.waiting)")
        default: return plain("\(entry.paused)")
        }
    }
    private func plain(_ text: String) -> NSView {
        let cell = NSTableCellView(), field = label(text, size: 12.5, isNumber: true)
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), field.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let id = field.identifier.flatMap({ UUID(uuidString: $0.rawValue) }) else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let old = model.settings.queues.first(where: { $0.id == id })?.name, name != old else { return }
        guard !name.isEmpty else { field.stringValue = old; return }
        model.change { settings in if let n = settings.queues.firstIndex(where: { $0.id == id }) { settings.queues[n].name = name } }
    }

    private func add() {
        let names = Set(model.settings.queues.map(\.name)), name = (2...).lazy.map { "Queue \($0)" }.first { !names.contains($0) }!
        model.change { $0.queues.append(DownloadQueue(name: name)) }
        refresh()
        guard let row = rows.firstIndex(where: { $0.queue.name == name }) else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.editColumn(0, row: row, with: nil, select: true)
    }

    /// Its downloads go to the main queue.
    private func removeChosen() {
        guard let queue = chosen, queue.id != DownloadQueue.main.id else { return }
        let ids = model.snapshot.items.filter { $0.queue == queue.id }.map(\.id)
        if !ids.isEmpty { model.send(.assign(ids, queue: DownloadQueue.main.id)) }
        model.change { $0.queues.removeAll { $0.id == queue.id } }
        refresh()
    }

    private func tell(_ order: ([UUID]) -> Order) {
        guard let queue = chosen else { return }
        let settings = model.settings
        model.send(order(model.snapshot.items.reversed().filter { settings.queue(of: $0).id == queue.id && $0.state != .completed }.map(\.id)))
    }
}
