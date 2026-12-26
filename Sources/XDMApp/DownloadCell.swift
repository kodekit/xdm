import AppKit
import UniformTypeIdentifiers
import XDMCore

/// One download: icon, name, progress, a line of details and a button.
@MainActor
final class DownloadCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("download")
    var onButton: () -> Void = {}

    private let icon = NSImageView(), name = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
    private let bar = SegmentBar(), button = NSButton()
    private static var icons: [String: NSImage] = [:]

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        (textField, imageView) = (name, icon)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        detail.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        detail.lineBreakMode = .byTruncatingTail
        for label in [name, detail] { label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }
        button.isBordered = false
        button.symbolConfiguration = .init(pointSize: 17, weight: .regular)
        button.contentTintColor = .secondaryLabelColor
        button.whenUsed { [weak self] in self?.onButton() }

        let lines = NSStackView(views: [name, bar, detail])
        lines.orientation = .vertical
        lines.alignment = .leading
        lines.spacing = 4
        for view in [icon, lines, button] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32), icon.heightAnchor.constraint(equalToConstant: 32),
            lines.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10), lines.centerYAnchor.constraint(equalTo: centerYAnchor),
            lines.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -10),
            name.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor), detail.widthAnchor.constraint(lessThanOrEqualTo: lines.widthAnchor),
            bar.widthAnchor.constraint(equalTo: lines.widthAnchor),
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
        icon.image = Self.icon(for: item)

        let (symbol, action): (String, String)
        switch item.state {
        case .completed: (symbol, action) = ("magnifyingglass.circle", "Show in Finder")
        case .paused: (symbol, action) = ("play.circle", "Resume")
        case .failed: (symbol, action) = ("arrow.clockwise.circle", "Try again")
        case _ where item.isLive: (symbol, action) = ("stop.circle", "Stop recording")
        default: (symbol, action) = ("pause.circle", "Pause")
        }
        if button.toolTip != action {
            button.image = .symbol(symbol, action)
            button.toolTip = action
        }
    }

    private static func icon(for item: Item) -> NSImage {
        let name = item.file?.lastPathComponent ?? item.name ?? item.title
        var type = (name as NSString).pathExtension.lowercased()
        if case .media(let want) = item.source, item.file == nil { type = want.kind == .video ? "mp4" : want.kind.rawValue }
        if let known = icons[type] { return known }
        let icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: type) ?? .data)
        icons[type] = icon
        return icon
    }
}
