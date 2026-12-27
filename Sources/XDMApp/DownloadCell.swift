import AppKit
import XDMCore

/// One download: icon, name, progress, a line of details and two buttons.
@MainActor
final class DownloadCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("download")
    var onButton: () -> Void = {}, onProperties: () -> Void = {}

    private let icon = KindIcon(), name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
    private let bar = SegmentBar(), button = NSButton(), info = NSButton()

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        textField = name
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.lineBreakMode = .byTruncatingTail
        for label in [name, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        for button in [button, info] {
            button.isBordered = false
            button.symbolConfiguration = .init(pointSize: 17, weight: .regular)
            button.contentTintColor = .secondaryLabelColor
        }
        button.whenUsed { [weak self] in self?.onButton() }
        info.image = .symbol("info.circle", "Properties")
        info.toolTip = "Properties"
        info.whenUsed { [weak self] in self?.onProperties() }

        let lines = NSStackView(views: [name, bar, detail])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 4
        for view in [icon, lines, info, button] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 30), icon.heightAnchor.constraint(equalToConstant: 30),
            lines.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            lines.trailingAnchor.constraint(equalTo: info.leadingAnchor, constant: -10),
            name.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor), detail.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor),
            bar.widthAnchor.constraint(equalTo: lines.widthAnchor),
            info.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -2), info.centerYAnchor.constraint(equalTo: centerYAnchor),
            info.widthAnchor.constraint(equalToConstant: 26), info.heightAnchor.constraint(equalToConstant: 26),
            button.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 26), button.heightAnchor.constraint(equalToConstant: 26),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var isFailed = false { didSet { color() } }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { color() } }
    private func color() {
        let isSelected = backgroundStyle == .emphasized
        bar.isOnAccent = isSelected
        detail.textColor = isFailed && !isSelected ? .systemRed : .secondaryLabelColor
    }

    func show(_ item: Item, _ activity: Activity?) {
        name.stringValue = item.displayName
        name.toolTip = item.displayName
        detail.stringValue = item.summary(activity)
        detail.toolTip = detail.stringValue
        isFailed = item.state == .failed
        bar.show(item, activity)
        bar.isHidden = item.state == .completed || (item.state == .failed && item.received == 0)
        icon.kind = item.category

        let (symbol, action): (String, String)
        switch item.state {
        case .completed: (symbol, action) = ("magnifyingglass.circle", "Show in Finder")
        case .paused: (symbol, action) = ("play.circle", "Resume")
        case .failed where item.needsLink: (symbol, action) = ("link.circle", "New link…")
        case .failed: (symbol, action) = ("arrow.clockwise.circle", "Try again")
        case _ where item.isLive: (symbol, action) = ("stop.circle", "Stop recording")
        default: (symbol, action) = ("pause.circle", "Pause")
        }
        if button.toolTip != action {
            button.image = .symbol(symbol, action)
            button.toolTip = action
        }
    }
}

/// The kind of a download as a coloured tile. Asking the system for the icon of a file type can block the app,
/// and what it returns for most of them is a blank page.
@MainActor
final class KindIcon: NSView {
    private let picture = NSImageView()
    var kind: XDMCore.Category? { didSet { if kind != oldValue { show() } } }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 7
        layer?.cornerCurve = .continuous
        picture.symbolConfiguration = .init(pointSize: 14, weight: .medium)
        picture.contentTintColor = .white
        picture.translatesAutoresizingMaskIntoConstraints = false
        picture.setAccessibilityElement(false)
        addSubview(picture)
        NSLayoutConstraint.activate([picture.centerXAnchor.constraint(equalTo: centerXAnchor), picture.centerYAnchor.constraint(equalTo: centerYAnchor)])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func show() {
        guard let kind else { return }
        picture.image = .symbol(Filter.kind(kind).look.symbol)
        needsDisplay = true
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        let color: NSColor
        switch kind {
        case .video: color = .systemIndigo
        case .music: color = .systemPink
        case .pictures: color = .systemGreen
        case .documents: color = .systemBlue
        case .programs: color = .systemTeal
        case .archives: color = .systemBrown
        case .other, nil: color = .systemGray
        }
        layer?.backgroundColor = color.cgColor
    }
}
