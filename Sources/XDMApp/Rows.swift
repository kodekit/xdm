import AppKit
import XDMCore

/// The columns of the list.
enum Column: String, CaseIterable {
    case check, name, size, progress, speed, left, folder, act

    var look: (title: String, width: CGFloat, least: CGFloat) {
        switch self {
        case .check: return ("", 26, 26)
        case .name: return ("File Name", 260, 150)
        case .size: return ("Size", 76, 66)
        case .progress: return ("Progress", 170, 130)
        case .speed: return ("Speed", 80, 72)
        case .left: return ("Time Left", 76, 66)
        case .folder: return ("Save To", 120, 80)
        case .act: return ("", 30, 30)
        }
    }
    var isNumber: Bool { [.size, .speed, .left].contains(self) }
    var id: NSUserInterfaceItemIdentifier { .init(rawValue) }
}

/// A light tint instead of the full accent colour, so that progress and states stay readable.
@MainActor
final class SoftRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.withAlphaComponent(0.17).setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 6, yRadius: 6).fill()
    }
}

@MainActor
final class TextCell: NSTableCellView {
    private let text: NSTextField
    init(_ column: Column) {
        text = label(size: 12.5, isNumber: true)
        super.init(frame: .zero)
        identifier = column.id
        textField = text
        text.alignment = column.isNumber ? .right : .left
        if column == .folder { text.lineBreakMode = .byTruncatingMiddle }
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), text.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    func show(_ string: String) {
        text.show(string.isEmpty ? "—" : string)
        text.textColor = string.isEmpty ? .tertiaryLabelColor : .labelColor
        toolTip = string
    }
}

@MainActor
final class NameCell: NSTableCellView {
    private let icon = KindIcon(), name = label(weight: .medium)
    init() {
        super.init(frame: .zero)
        identifier = Column.name.id
        textField = name
        name.lineBreakMode = .byTruncatingMiddle
        for view in [icon, name] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2), icon.centerYAnchor.constraint(equalTo: centerYAnchor), icon.widthAnchor.constraint(equalToConstant: 24), icon.heightAnchor.constraint(equalToConstant: 24),
            name.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 9), name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), name.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    func show(_ item: Item) {
        icon.kind = item.category
        name.show(item.displayName)
        toolTip = item.displayName
    }
}

/// How far a download is: a word, and a bar while there is something to fill.
@MainActor
final class ProgressCell: NSTableCellView {
    private let mark = NSImageView(), state = label(size: 12.5, isNumber: true), bar = SegmentBar()
    private var shown = ""

    init() {
        super.init(frame: .zero)
        identifier = Column.progress.id
        textField = state
        mark.symbolConfiguration = .init(pointSize: 11, weight: .bold)
        mark.setAccessibilityElement(false)
        let line = NSStackView(views: [mark, state]), lines = NSStackView(views: [line, bar])
        line.spacing = 5
        (lines.orientation, lines.alignment, lines.spacing) = (.vertical, .leading, 3)
        lines.translatesAutoresizingMaskIntoConstraints = false
        addSubview(lines)
        NSLayoutConstraint.activate([
            lines.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), lines.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8), lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            bar.widthAnchor.constraint(equalTo: lines.widthAnchor), line.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ item: Item, _ activity: Activity?, _ settings: Settings) {
        let (text, symbol, color) = item.brief(activity, settings)
        state.show(text)
        state.textColor = color ?? .labelColor
        if shown != symbol {
            shown = symbol
            mark.image = symbol.isEmpty ? nil : .symbol(symbol)
            mark.isHidden = symbol.isEmpty
        }
        mark.contentTintColor = color
        bar.show(item, activity)
        bar.isHidden = !item.state.isActive && !(item.state == .paused && item.received > 0)
        toolTip = item.summary(activity)
    }
}

extension Item {
    /// The state in a few words, with a symbol and a colour if it is worth a look.
    func brief(_ activity: Activity?, _ settings: Settings) -> (text: String, symbol: String, color: NSColor?) {
        func percent(_ share: Double?) -> String { share.map { " (\(Int($0 * 100))%)" } ?? "" }
        switch state {
        case .looking: return ("Getting details…", "", nil)
        case .downloading: return isLive ? ("Recording " + Format.clock(activity?.recorded ?? 0), "", nil) : ("Downloading" + percent(activity?.fraction), "", nil)
        case .finishing: if case .conversion = source { return ("Converting" + percent(activity?.finishing), "", nil) }; return ("Joining" + percent(activity?.finishing), "", nil)
        case .queued:
            let schedule = settings.queue(of: self).schedule
            guard !schedule.isOpen() else { return ("Queued", "clock", .secondaryLabelColor) }
            return (schedule.opening().map { "Starts " + $0.short } ?? "Waits for its schedule", "clock", .secondaryLabelColor)
        case .paused: return ("Paused" + percent(total.flatMap { $0 > 0 && received > 0 ? min(1, Double(received) / Double($0)) : nil }), "pause.fill", .systemOrange)
        case .completed: return ("Completed", "checkmark", .systemGreen)
        case .failed: return ("Failed: " + (error ?? "unknown reason"), "xmark", .systemRed)
        }
    }
}

extension Date {
    /// The time, with the day if that is not today.
    var short: String {
        let time = formatted(date: .omitted, time: .shortened)
        return Calendar.current.isDateInToday(self) ? time : formatted(.dateTime.weekday(.abbreviated)) + " " + time
    }
}

@MainActor
final class CheckCell: NSTableCellView {
    private let box = NSButton(checkboxWithTitle: "", target: nil, action: nil)
    var onChange: () -> Void = {}
    init() {
        super.init(frame: .zero)
        identifier = Column.check.id
        box.whenUsed { [weak self] in self?.onChange() }
        box.refusesFirstResponder = true
        box.translatesAutoresizingMaskIntoConstraints = false
        addSubview(box)
        NSLayoutConstraint.activate([box.centerXAnchor.constraint(equalTo: centerXAnchor), box.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    func show(_ isOn: Bool, _ name: String) {
        box.state = isOn ? .on : .off
        box.setAccessibilityLabel("Select \(name)")
    }
}

/// The one thing that a download most likely needs next.
@MainActor
final class ActCell: NSTableCellView {
    private let button = FlatButton("", nil)
    var onButton: () -> Void = {}
    init() {
        super.init(frame: .zero)
        identifier = Column.act.id
        button.imagePosition = .imageOnly
        button.symbolConfiguration = .init(pointSize: 13, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.refusesFirstResponder = true
        button.whenUsed { [weak self] in self?.onButton() }
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([button.centerXAnchor.constraint(equalTo: centerXAnchor), button.centerYAnchor.constraint(equalTo: centerYAnchor), button.widthAnchor.constraint(equalToConstant: 26), button.heightAnchor.constraint(equalToConstant: 26)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ item: Item) {
        let (symbol, action): (String, String)
        switch item.state {
        case .completed: (symbol, action) = ("magnifyingglass", "Show in Finder")
        case .paused: (symbol, action) = ("play.fill", "Start")
        case .failed where item.needsLink: (symbol, action) = ("link", "New link…")
        case .failed: (symbol, action) = ("arrow.clockwise", "Try again")
        case _ where item.isLive: (symbol, action) = ("stop.fill", "Stop recording")
        default: (symbol, action) = ("pause.fill", "Pause")
        }
        guard button.toolTip != action else { return }
        button.image = .symbol(symbol, action)
        button.toolTip = action
    }
}

/// The kind of a download as a coloured tile. Asking the system for the icon of a file type can block the app,
/// and what it returns for most of them is a blank page.
@MainActor
final class KindIcon: NSView {
    private let picture = NSImageView()
    var kind: XDMCore.Category? { didSet { if kind != oldValue { show() } } }

    init(size: CGFloat = 12) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = size / 2.4
        layer?.cornerCurve = .continuous
        picture.symbolConfiguration = .init(pointSize: size, weight: .medium)
        picture.contentTintColor = .white
        picture.setAccessibilityElement(false)
        picture.translatesAutoresizingMaskIntoConstraints = false
        addSubview(picture)
        NSLayoutConstraint.activate([picture.centerXAnchor.constraint(equalTo: centerXAnchor), picture.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func show() {
        guard let kind else { return }
        picture.image = .symbol(kind == .other ? "doc" : kind.look.symbol)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = (kind ?? .other).look.color.cgColor }
}
