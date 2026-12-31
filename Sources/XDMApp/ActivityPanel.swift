import AppKit
import XDMCore

/// The lower part of the window: speed over time, who uses how many connections, and what has been downloaded.
@MainActor
final class ActivityPanel: Card {
    private let model = Model.shared
    private let tabs = TabBar([("Speed", "chart.line.uptrend.xyaxis"), ("Connections", "point.3.connected.trianglepath.dotted"), ("Statistics", "chart.bar")], height: 30, size: 12, label: "Activity")
    private let page = NSView()
    private let speed = label(size: 22, weight: .bold, isNumber: true), which = NSPopUpButton(), graph = Graph()
    private lazy var speedPage = makeSpeedPage()
    private lazy var connections = ConnectionList()
    private lazy var statistics = StatisticsView()

    /// One value for each second, the latest last. Only what the window has seen.
    private var history: [UUID?: [Float]] = [:]
    private var timer: Timer?
    private var choices: [UUID?] = [nil]
    private var chosen: UUID?

    init() {
        super.init()
        for view in [tabs, page] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: topAnchor, constant: 8), tabs.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            page.topAnchor.constraint(equalTo: tabs.bottomAnchor, constant: 8), page.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12), page.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12), page.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
        tabs.onChoose = { [weak self] in self?.choose($0) }
        choose(0)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func choose(_ n: Int) {
        page.subviews.forEach { $0.removeFromSuperview() }
        page.fill(with: [speedPage, connections, statistics][n])
        refresh()
    }

    private func makeSpeedPage() -> NSView {
        let arrow = NSImageView(image: .symbol("arrow.down.to.line")), caption = label("Current Speed", size: 11.5, color: .secondaryLabelColor)
        (arrow.symbolConfiguration, arrow.contentTintColor) = (.init(pointSize: 20, weight: .semibold), .systemGreen)
        arrow.setAccessibilityElement(false)
        which.controlSize = .small
        which.font = .systemFont(ofSize: 11.5)
        which.setAccessibilityLabel("Speed of")
        which.whenUsed { [weak self] in
            guard let self, choices.indices.contains(which.indexOfSelectedItem) else { return }
            chosen = choices[which.indexOfSelectedItem]
            refresh()
        }
        let texts = NSStackView(views: [speed, caption]), top = NSStackView(views: [arrow, texts]), left = NSStackView(views: [top, which]), box = NSView()
        (texts.orientation, texts.alignment, texts.spacing) = (.vertical, .leading, 0)
        top.spacing = 8
        (left.orientation, left.alignment, left.spacing) = (.vertical, .leading, 12)
        for view in [left, graph] { view.translatesAutoresizingMaskIntoConstraints = false; box.addSubview(view) }
        NSLayoutConstraint.activate([
            left.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4), left.centerYAnchor.constraint(equalTo: box.centerYAnchor), left.widthAnchor.constraint(equalToConstant: 168), which.widthAnchor.constraint(equalToConstant: 160),
            graph.leadingAnchor.constraint(equalTo: left.trailingAnchor, constant: 8), graph.trailingAnchor.constraint(equalTo: box.trailingAnchor), graph.topAnchor.constraint(equalTo: box.topAnchor), graph.bottomAnchor.constraint(equalTo: box.bottomAnchor),
        ])
        return box
    }

    func refresh() {
        let snapshot = model.snapshot
        if timer == nil, !snapshot.activities.isEmpty { run() }
        guard window?.isVisible == true, !isHiddenOrHasHiddenAncestor else { return }
        switch tabs.chosen {
        case 0:
            let active = snapshot.items.filter(\.state.isActive), now = [nil] + active.map { Optional($0.id) }
            if chosen.map({ now.contains($0) }) == false { chosen = nil }
            let titles = ["All Downloads"] + active.map(\.displayName)
            if now != choices || which.itemTitles.count != titles.count || which.itemArray.map(\.title) != titles {
                choices = now
                which.menu?.items = titles.map { NSMenuItem(title: $0, action: nil, keyEquivalent: "") } // the same name may be there twice
                which.selectItem(at: now.firstIndex(of: chosen) ?? 0)
            }
            let current = chosen.map { snapshot.activities[$0]?.speed ?? 0 } ?? snapshot.speed
            speed.show(current < 1 ? "0 KB/s" : Format.speed(current))
            graph.values = history[chosen] ?? []
        case 1: connections.show(snapshot, model.settings)
        default: statistics.show(Statistics(snapshot.items))
        }
    }

    // MARK: History

    /// Runs only while something moves or the graph still has something to show.
    private func run() {
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.sample() } }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sample() {
        let snapshot = model.snapshot
        func add(_ value: Double, to id: UUID?) {
            var values = history[id] ?? []
            values.append(Float(value))
            if values.count > Graph.seconds { values.removeFirst(values.count - Graph.seconds) }
            history[id] = values
        }
        add(snapshot.speed, to: nil)
        for (id, activity) in snapshot.activities { add(activity.speed, to: id) }
        for id in history.keys { if let id, snapshot.activities[id] == nil { history[id] = nil } }
        if snapshot.activities.isEmpty, history[nil]?.allSatisfy({ $0 == 0 }) != false {
            timer?.invalidate()
            (timer, history) = (nil, [:])
        }
        if window?.isVisible == true, tabs.chosen == 0, !isHiddenOrHasHiddenAncestor { graph.values = history[chosen] ?? [] }
    }

    func stop() { timer?.invalidate(); timer = nil }
}

/// The speed of the last three minutes.
@MainActor
private final class Graph: NSView {
    static let seconds = 180
    var values: [Float] = [] { didSet { if values != oldValue { needsDisplay = true } } }

    init() {
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Speed over the last three minutes")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The next round number that is easy to divide by four.
    private static func ceiling(_ value: Double) -> Double {
        var unit = 1000.0
        while unit * 10 < value { unit *= 10 }
        return [1, 2, 4, 6, 8, 10].map { $0 * unit }.first { $0 >= value } ?? unit * 10
    }

    override func draw(_ dirtyRect: NSRect) {
        let top = Self.ceiling(max(1e6, Double(values.max() ?? 0) * 1.05)), area = NSRect(x: 66, y: 7, width: bounds.width - 68, height: bounds.height - 15)
        guard area.width > 20, area.height > 20 else { return }
        let style: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        let grid = NSBezierPath()
        for n in 0...4 {
            let y = area.minY + area.height * CGFloat(n) / 4, text = (n == 0 ? "0" : Format.speed(top * Double(n) / 4).replacingOccurrences(of: ".00 ", with: " ").replacingOccurrences(of: ".0 ", with: " ")) as NSString, size = text.size(withAttributes: style)
            grid.move(to: NSPoint(x: area.minX, y: y)); grid.line(to: NSPoint(x: area.maxX, y: y))
            text.draw(at: NSPoint(x: area.minX - 8 - size.width, y: y - size.height / 2), withAttributes: style)
        }
        for n in 0...9 {
            let x = area.minX + area.width * CGFloat(n) / 9
            grid.move(to: NSPoint(x: x, y: area.minY)); grid.line(to: NSPoint(x: x, y: area.maxY))
        }
        NSColor.line.setStroke()
        grid.lineWidth = 1
        grid.stroke()
        guard values.count > 1 else { return }
        let step = area.width / CGFloat(Self.seconds - 1), first = area.maxX - step * CGFloat(values.count - 1), curve = NSBezierPath()
        for (n, value) in values.enumerated() {
            let point = NSPoint(x: first + step * CGFloat(n), y: area.minY + area.height * CGFloat(Double(value) / top))
            if n == 0 { curve.move(to: point) } else { curve.line(to: point) }
        }
        let below = curve.copy() as! NSBezierPath
        below.line(to: NSPoint(x: area.maxX, y: area.minY))
        below.line(to: NSPoint(x: first, y: area.minY))
        below.close()
        NSGradient(starting: .controlAccentColor.withAlphaComponent(0.4), ending: .controlAccentColor.withAlphaComponent(0.05))?.draw(in: below, angle: -90)
        NSColor.controlAccentColor.setStroke()
        (curve.lineWidth, curve.lineJoinStyle) = (2, .round)
        curve.stroke()
    }
}

/// The running downloads with their stretches and connections.
@MainActor
private final class ConnectionList: NSView {
    private struct Line: Equatable { var name: String, connections: Int, speed: String, segments: [Activity.Segment] }
    private var lines: [Line] = [], most = 0
    override var isFlipped: Bool { true }

    func show(_ snapshot: DownloadManager.Snapshot, _ settings: Settings) {
        let new = snapshot.items.compactMap { item in snapshot.activities[item.id].map { Line(name: item.displayName, connections: $0.connections, speed: Format.speed($0.speed), segments: $0.segments) } }
        guard new != lines || most != settings.connections else { return }
        (lines, most) = (new, settings.connections)
        needsDisplay = true
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Connections")
        setAccessibilityValue(lines.map { "\($0.name): \($0.connections)" }.joined(separator: ", "))
    }

    override func draw(_ dirtyRect: NSRect) {
        let clip = NSMutableParagraphStyle()
        clip.lineBreakMode = .byTruncatingMiddle
        let plain: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.labelColor, .paragraphStyle: clip]
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        guard !lines.isEmpty else { return ("Nothing is running. Each file may use up to \(most) connections, which can be changed in the settings." as NSString).draw(at: NSPoint(x: 4, y: 8), withAttributes: small) }
        let height: CGFloat = 26, fits = max(1, Int(bounds.height / height)), shown = lines.count > fits ? fits - 1 : lines.count, middle = min(260, bounds.width * 0.3)
        for (n, line) in lines.prefix(shown).enumerated() {
            let y = CGFloat(n) * height + 4
            (line.name as NSString).draw(in: NSRect(x: 4, y: y, width: middle - 14, height: 17), withAttributes: plain)
            let bar = NSRect(x: middle, y: y + 4, width: max(20, bounds.width - middle - 190), height: 8), shape = NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3)
            NSColor.quaternaryLabelColor.setFill()
            shape.fill()
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            for part in line.segments {
                (part.isActive ? NSColor.controlAccentColor : .controlAccentColor.withAlphaComponent(0.55)).setFill()
                NSRect(x: bar.minX + part.start * bar.width, y: bar.minY, width: max(1, (part.filled - part.start) * bar.width), height: bar.height).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            ("\(line.connections) \(line.connections == 1 ? "connection" : "connections")" as NSString).draw(at: NSPoint(x: bar.maxX + 14, y: y + 1), withAttributes: small)
            (line.speed as NSString).draw(at: NSPoint(x: bounds.width - 74, y: y + 1), withAttributes: small)
        }
        if shown < lines.count { ("and \(lines.count - shown) more" as NSString).draw(at: NSPoint(x: 4, y: CGFloat(shown) * height + 5), withAttributes: small) }
    }
}

/// Sums over the finished downloads that are still on the list. Nothing is kept for this.
@MainActor
private final class StatisticsView: NSView {
    private var shown: Statistics?
    private let tiles = NSStackView(), kinds = label(size: 11.5, color: .secondaryLabelColor, isNumber: true)
    private var numbers: [(NSTextField, NSTextField)] = []

    init() {
        super.init(frame: .zero)
        for title in ["Today", "Last 7 Days", "On the List", "Failed"] {
            let tile = Card(.button), number = label(size: 18, weight: .bold, isNumber: true), detail = label(size: 11, color: .secondaryLabelColor, isNumber: true)
            let texts = NSStackView(views: [label(title, size: 11.5, weight: .medium, color: .secondaryLabelColor), number, detail])
            (texts.orientation, texts.alignment, texts.spacing) = (.vertical, .leading, 1)
            tile.fill(with: texts, 9)
            tiles.addArrangedSubview(tile)
            numbers.append((number, detail))
        }
        (tiles.distribution, tiles.spacing) = (.fillEqually, 8)
        for view in [tiles, kinds] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            tiles.topAnchor.constraint(equalTo: topAnchor, constant: 2), tiles.leadingAnchor.constraint(equalTo: leadingAnchor), tiles.trailingAnchor.constraint(equalTo: trailingAnchor),
            kinds.topAnchor.constraint(equalTo: tiles.bottomAnchor, constant: 12), kinds.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4), kinds.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ sums: Statistics) {
        guard sums != shown else { return }
        shown = sums
        for ((number, detail), sum) in zip(numbers, [sums.today, sums.week, sums.all]) {
            number.show(Format.bytes(sum.bytes))
            detail.show("\(sum.count) \(sum.count == 1 ? "download" : "downloads")")
        }
        numbers[3].0.show("\(sums.failed)")
        numbers[3].1.show(sums.failed == 1 ? "download" : "downloads")
        let parts = XDMCore.Category.shown.compactMap { kind in sums.kinds[kind].map { "\(kind.look.title) \($0.count) (\(Format.bytes($0.bytes)))" } }
        kinds.show(parts.isEmpty ? "Counts the finished downloads that are on the list." : parts.joined(separator: "   "))
    }
}
