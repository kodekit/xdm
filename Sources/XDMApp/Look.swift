import AppKit
import XDMCore

// The look of version 4: cards with tight corners, on a lightly tinted window when it is light and on plain grey when it is dark. Everything is drawn by layers and
// system colours, so it follows light and dark, the accent colour and Reduce Transparency without any pictures.

extension NSColor {
    static func adaptive(_ light: NSColor, _ dark: NSColor) -> NSColor {
        NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
    }
    static let card = adaptive(.white.withAlphaComponent(0.62), .white.withAlphaComponent(0.05))
    static let button = adaptive(.white.withAlphaComponent(0.85), .white.withAlphaComponent(0.1))
    static let line = adaptive(.black.withAlphaComponent(0.09), .white.withAlphaComponent(0.1))
    /// What is chosen: tinted when it is light. When it is dark, macOS uses grey with white text.
    static let chosen = adaptive(.controlAccentColor.withAlphaComponent(0.15), .white.withAlphaComponent(0.14))
    static let chosenText = adaptive(.controlAccentColor, .white)
}

/// A box with the corners and the border that everything here has.
@MainActor
class Card: NSView {
    private let fill: NSColor
    init(_ fill: NSColor = .card, radius: CGFloat = 8) {
        self.fill = fill
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.borderColor = NSColor.line.cgColor
    }
}

/// What lies behind the cards: the desktop, blurred, with a breath of colour. In the dark it is the plain grey of any Mac window,
/// because the colours of the desktop would shine through.
@MainActor
final class Backdrop: NSVisualEffectView {
    private let colours = CAGradientLayer()

    init() {
        super.init(frame: .zero)
        (material, blendingMode, state) = (.underWindowBackground, .behindWindow, .followsWindowActiveState)
        let tint = Flipped()
        (tint.layer, tint.wantsLayer) = (colours, true)
        (colours.startPoint, colours.endPoint) = (CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1))
        fill(with: tint)
        paint()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }
    private func paint() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colours.colors = isDark ? nil : [NSColor.systemBlue, .systemIndigo, .systemPurple, .systemPink].map { $0.withAlphaComponent(0.2).cgColor }
            colours.backgroundColor = isDark ? NSColor.windowBackgroundColor.cgColor : nil
        }
    }
}

/// A button that draws itself and shows when the pointer is on it. macOS places symbols by their shape, which makes a row of
/// buttons uneven; here they are all in the same place.
@MainActor
class FlatButton: NSButton {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var titleColor: NSColor? { didSet { needsDisplay = true } }
    var radius: CGFloat = 7
    var hasBorder = false
    private var symbolSize: CGFloat, symbolWeight: NSFont.Weight = .medium
    private var isHovered = false { didSet { if isHovered != oldValue { needsDisplay = true } } }

    init(_ title: String, _ symbol: String? = nil, size: CGFloat = 13, weight: NSFont.Weight = .regular, symbolSize: CGFloat? = nil) {
        self.symbolSize = symbolSize ?? size
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryPushIn)
        font = .systemFont(ofSize: size, weight: weight)
        if let symbol {
            image = .symbol(symbol, title)
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    private func text(_ color: NSColor) -> NSAttributedString { NSAttributedString(string: title, attributes: [.font: font ?? .systemFont(ofSize: 13), .foregroundColor: color]) }
    private var gap: CGFloat { title.isEmpty || image == nil ? 0 : 6 }
    /// Symbols are drawn in the middle of a square, however wide they are.
    private var slot: CGFloat { image == nil ? 0 : symbolSize * 1.35 }

    override var intrinsicContentSize: NSSize {
        let size = title.isEmpty ? .zero : text(.labelColor).size()
        return imagePosition == .imageAbove ? NSSize(width: size.width + 12, height: 46) : NSSize(width: ceil(slot + gap + size.width) + 8, height: max(slot, ceil(size.height)) + 6)
    }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: radius, yRadius: radius)
        if let fill { fill.setFill(); shape.fill() }
        if isEnabled, isHovered || isHighlighted {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.12 : 0.05).setFill()
            shape.fill()
        }
        if hasBorder { NSColor.line.setStroke(); shape.stroke() }

        let strength: CGFloat = isEnabled ? 1 : 0.35, tint = contentTintColor ?? .labelColor
        let words = title.isEmpty ? nil : text((titleColor ?? tint).withAlphaComponent(strength)), size = words?.size() ?? .zero
        func drawSymbol(at centre: NSPoint) {
            guard let picture = image?.withSymbolConfiguration(.init(pointSize: symbolSize, weight: symbolWeight).applying(.init(paletteColors: [tint.withAlphaComponent(strength)]))) else { return }
            let box = picture.alignmentRect, whole = picture.size
            picture.draw(in: NSRect(x: (centre.x - box.width / 2 - box.minX).rounded(), y: (centre.y - whole.height / 2).rounded(), width: whole.width, height: whole.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        func y(_ fromTop: CGFloat, _ height: CGFloat) -> CGFloat { isFlipped ? fromTop : bounds.height - fromTop - height }
        if imagePosition == .imageAbove {
            drawSymbol(at: NSPoint(x: bounds.midX, y: y(17, 0)))
            words?.draw(at: NSPoint(x: bounds.midX - size.width / 2, y: y(bounds.height - size.height - 5, size.height)))
        } else {
            let whole = slot + gap + size.width, start = alignment == .left ? 4 : max(2, (bounds.width - whole) / 2), isTrailing = imagePosition == .imageTrailing
            if image != nil { drawSymbol(at: NSPoint(x: isTrailing ? start + size.width + gap + slot / 2 : start + slot / 2, y: bounds.midY)) }
            words?.draw(at: NSPoint(x: isTrailing ? start : start + slot + gap, y: bounds.midY - size.height / 2))
        }
    }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill() }
}

/// A row of tabs. The chosen one has a line below it.
@MainActor
final class TabBar: Card {
    private final class Tab: FlatButton {
        var isChosen = false {
            didSet {
                fill = isChosen ? .chosen : nil
                contentTintColor = isChosen ? .chosenText : .labelColor
                setAccessibilityValue(isChosen)
            }
        }
        override var intrinsicContentSize: NSSize { let size = super.intrinsicContentSize; return NSSize(width: size.width + 20, height: size.height) }
        override func draw(_ dirtyRect: NSRect) {
            super.draw(dirtyRect)
            guard isChosen else { return }
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: 4, y: isFlipped ? bounds.height - 2.5 : 0.5, width: bounds.width - 8, height: 2), xRadius: 1, yRadius: 1).fill()
        }
    }
    private var tabs: [Tab] = []
    private(set) var chosen = 0
    var onChoose: (Int) -> Void = { _ in }

    init(_ items: [(title: String, symbol: String)], height: CGFloat = 34, size: CGFloat = 13, label: String) {
        super.init()
        for (n, item) in items.enumerated() {
            let tab = Tab(item.title, item.symbol, size: size, weight: .medium)
            tab.whenUsed { [weak self] in self?.choose(n) }
            tab.setAccessibilityRole(.radioButton)
            tab.setAccessibilityLabel(item.title)
            tab.isChosen = n == 0
            tabs.append(tab)
        }
        let row = NSStackView(views: tabs)
        (row.spacing, row.distribution) = (2, .fillProportionally)
        fill(with: row, 2)
        for tab in tabs { tab.heightAnchor.constraint(equalToConstant: height - 4).isActive = true }
        setAccessibilityElement(true)
        setAccessibilityRole(.radioGroup)
        setAccessibilityLabel(label)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func choose(_ n: Int) {
        guard tabs.indices.contains(n) else { return }
        chosen = n
        for (i, tab) in tabs.enumerated() where tab.isChosen != (i == n) { tab.isChosen = i == n }
        onChoose(n)
    }
}

extension NSView {
    /// Adds `view` so that it takes all the room, except for a margin.
    @MainActor
    func fill(with view: NSView, _ margin: CGFloat = 0) {
        view.translatesAutoresizingMaskIntoConstraints = false
        addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: topAnchor, constant: margin), view.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -margin),
            view.leadingAnchor.constraint(equalTo: leadingAnchor, constant: margin), view.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -margin),
        ])
    }
}

@MainActor
func label(_ text: String = "", size: CGFloat = 13, weight: NSFont.Weight = .regular, color: NSColor = .labelColor, isNumber: Bool = false) -> NSTextField {
    let label = NSTextField(labelWithString: text)
    label.font = isNumber ? .monospacedDigitSystemFont(ofSize: size, weight: weight) : .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return label
}

extension NSTextField {
    /// Writes only what is different, because everything that is written is drawn again.
    func show(_ text: String) { if stringValue != text { stringValue = text } }
}

/// A cell with one line of text in the middle.
@MainActor
func cell(_ field: NSTextField) -> NSTableCellView {
    let cell = NSTableCellView()
    field.translatesAutoresizingMaskIntoConstraints = false
    cell.addSubview(field)
    cell.textField = field
    NSLayoutConstraint.activate([field.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 4), field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2), field.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
    return cell
}

/// Counts from the top, like the lists inside.
@MainActor
class Flipped: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
func scroller(_ content: NSView) -> NSScrollView {
    let scroll = NSScrollView()
    scroll.documentView = content
    (scroll.hasVerticalScroller, scroll.autohidesScrollers, scroll.drawsBackground, scroll.borderType, scroll.scrollerStyle) = (true, true, false, .noBorder, .overlay)
    return scroll
}

/// What the user has chosen to see. The window remembers it.
@MainActor
enum View {
    static func isShown(_ part: Part) -> Bool { UserDefaults.standard.object(forKey: part.rawValue) as? Bool ?? true }
    static func set(_ part: Part, _ isShown: Bool) { UserDefaults.standard.set(isShown, forKey: part.rawValue) }
    enum Part: String, CaseIterable {
        case sidebar = "ShowsSidebar", details = "ShowsDetails", activity = "ShowsActivity"
        var name: String { switch self { case .sidebar: return "Sidebar"; case .details: return "Details"; case .activity: return "Speed and Statistics" } }
    }
}

extension XDMCore.Category {
    var look: (title: String, symbol: String, color: NSColor) {
        switch self {
        case .video: return ("Video", "film", .systemPurple)
        case .music: return ("Audio", "music.note", .systemBlue)
        case .archives: return ("Compressed", "archivebox", .systemOrange)
        case .documents: return ("Documents", "doc.text", .systemBlue)
        case .programs: return ("Programs", "square.grid.2x2", .systemIndigo)
        case .pictures: return ("Images", "photo", .systemGreen)
        case .other: return ("Others", "folder", .systemGray)
        }
    }
    static let shown: [XDMCore.Category] = [.video, .music, .archives, .documents, .programs, .pictures, .other]
}

/// Which downloads the list shows.
enum Filter: Hashable {
    case all, downloading, queued, paused, completed, failed, kind(XDMCore.Category), queue(UUID)

    func matches(_ item: Item, _ settings: Settings) -> Bool {
        switch self {
        case .all: return true
        case .downloading: return item.state.isActive
        case .queued: return item.state == .queued
        case .paused: return item.state == .paused
        case .completed: return item.state == .completed
        case .failed: return item.state == .failed
        case .kind(let kind): return item.category == kind
        case .queue(let id): return settings.queue(of: item).id == id
        }
    }

    static let states: [Filter] = [.all, .downloading, .queued, .paused, .completed, .failed]
}

extension Item {
    /// Nil for plain files and conversions.
    var reader: Tool? {
        switch source {
        case .media, .link: return tool ?? .ytdlp
        case .file, .conversion: return nil
        }
    }
    var folderName: String { (folder.path as NSString).abbreviatingWithTildeInPath }
}
