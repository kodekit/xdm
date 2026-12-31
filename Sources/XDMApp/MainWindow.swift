import AppKit
import XDMCore

/// The pages of the main window.
enum Page: Int, CaseIterable {
    case downloads, videos, galleries, scheduler, queues, settings
    var look: (title: String, symbol: String) {
        switch self {
        case .downloads: return ("Downloads", "tray.and.arrow.down")
        case .videos: return ("Videos", "film")
        case .galleries: return ("Galleries", "photo.on.rectangle")
        case .scheduler: return ("Scheduler", "calendar.badge.clock")
        case .queues: return ("Queues", "square.3.layers.3d")
        case .settings: return ("Settings", "gearshape")
        }
    }
    var isList: Bool { rawValue <= Page.galleries.rawValue }
}

@MainActor
final class MainWindow: NSWindowController {
    private let model = Model.shared
    private let list: ListController
    private let sidebar = Sidebar(), tabs = TabBar(Page.allCases.map(\.look), label: "Pages")
    private let sidebarCard = Card(), centre = NSView(), middle = NSStackView(), columns = NSStackView()
    private lazy var inspector = Inspector(list)
    private lazy var activity = ActivityPanel()
    private lazy var scheduler = SchedulerPane()
    private lazy var queues = QueuesPane()
    private lazy var settings = SettingsPage()
    private var other: NSViewController?, holder: NSView?
    private(set) var page = Page.downloads

    private var tools: [(button: FlatButton, action: Selector)] = []
    private let search = NSSearchField(), counts = label(size: 12, isNumber: true), speed = label(size: 12, isNumber: true), limit = NSPopUpButton(frame: .zero, pullsDown: true)
    var onBatch: () -> Void = {}, onGrab: () -> Void = {}, onCommand: () -> Void = {}

    init(list: ListController) {
        self.list = list
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1360, height: 800), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "XDM"
        (window.titlebarAppearsTransparent, window.titleVisibility) = (true, .hidden)
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 860, height: 520)
        window.contentViewController = Host(list) { [weak self] in self?.arrange() }
        build(in: window.contentView!)
        window.setContentSize(NSSize(width: 1360, height: 800))
        window.center()
        window.setFrameAutosaveName("Main4")
        window.initialFirstResponder = list.table

        sidebar.onSelect = { [weak self] filter in
            guard let self else { return }
            list.filter = filter
            if !page.isList { show(.downloads) }
        }
        tabs.onChoose = { [weak self] in self?.turned(to: Page(rawValue: $0) ?? .downloads) }
        inspector.onClose = { [weak self] in self?.toggle(.details) }
        list.onSelection = { [weak self] in self?.selectionChanged() }
        queues.onSchedule = { [weak self] in self?.scheduler.choose($0); self?.show(.scheduler) }
        model.observe { [weak self] in self?.refresh() }
        arrange()
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Tells when the size has changed.
    private final class Host: NSViewController {
        private let onLayout: () -> Void
        private var size = NSSize.zero
        init(_ list: ListController, onLayout: @escaping () -> Void) {
            self.onLayout = onLayout
            super.init(nibName: nil, bundle: nil)
            addChild(list)
        }
        required init?(coder: NSCoder) { fatalError("not used") }
        override func loadView() { view = Backdrop() }
        override func viewWillLayout() {
            super.viewWillLayout()
            guard view.bounds.size != size else { return }
            size = view.bounds.size
            onLayout()
        }
    }

    // MARK: Building

    private static let sidebarWidth: CGFloat = 200, detailsWidth: CGFloat = 284

    private func build(in root: NSView) {
        (columns.spacing, columns.alignment, columns.distribution) = (10, .top, .fill)
        let top = makeTop(), bottom = makeBottom(), title = makeTitle()
        sidebarCard.fill(with: sidebar)
        centre.fill(with: list.view)
        (middle.orientation, middle.spacing, middle.distribution) = (.vertical, 8, .fill)
        middle.setViews([tabs, centre], in: .top)
        tabs.setContentHuggingPriority(.required, for: .vertical)
        columns.setViews([sidebarCard, middle], in: .leading)
        for view in [title, top, columns, bottom] { view.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(view) }
        NSLayoutConstraint.activate([
            title.topAnchor.constraint(equalTo: root.topAnchor, constant: 5), title.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 82), title.heightAnchor.constraint(equalToConstant: 22),
            top.topAnchor.constraint(equalTo: root.topAnchor, constant: 34), top.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12), top.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12), top.heightAnchor.constraint(equalToConstant: 50),
            columns.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 12), columns.leadingAnchor.constraint(equalTo: top.leadingAnchor), columns.trailingAnchor.constraint(equalTo: top.trailingAnchor),
            columns.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -4),
            bottom.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 6), bottom.trailingAnchor.constraint(equalTo: top.trailingAnchor), bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -4), bottom.heightAnchor.constraint(equalToConstant: 28),
            sidebarCard.widthAnchor.constraint(equalToConstant: Self.sidebarWidth), sidebarCard.heightAnchor.constraint(equalTo: columns.heightAnchor),
            middle.heightAnchor.constraint(equalTo: columns.heightAnchor), centre.widthAnchor.constraint(equalTo: middle.widthAnchor), tabs.widthAnchor.constraint(equalTo: middle.widthAnchor),
        ])
    }

    private func makeTitle() -> NSView {
        // Drawn here, because asking macOS for the icon of the app waits for a service that may be slow.
        let icon = Card(.controlAccentColor, radius: 5), arrow = NSImageView(image: .symbol("arrow.down.to.line")), name = label("XDM", size: 14, weight: .bold)
        (arrow.symbolConfiguration, arrow.contentTintColor) = (.init(pointSize: 11, weight: .bold), .white)
        arrow.setAccessibilityElement(false)
        icon.fill(with: arrow, 2)
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 20), icon.heightAnchor.constraint(equalToConstant: 20)])
        let title = NSStackView(views: [icon, name])
        title.spacing = 6
        return title
    }

    /// The three parts of the top are as wide as what is below them: sidebar, list and details.
    private func makeTop() -> NSView {
        let new = FlatButton("New Download", "plus", weight: .semibold), more = FlatButton("", "chevron.down", size: 11, weight: .semibold)
        for button in [new, more] { (button.fill, button.contentTintColor) = (.controlAccentColor, .white) }
        new.toolTip = "Add one or more links (⌘N)"
        new.whenUsed { [weak self] in self?.list.addDownload(nil) }
        more.setAccessibilityLabel("More ways to add downloads")
        more.whenUsed { [weak self, weak more] in if let self, let more { addMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: more.isFlipped ? more.bounds.height + 4 : -4), in: more) } }
        NSLayoutConstraint.activate([new.heightAnchor.constraint(equalToConstant: 36), more.widthAnchor.constraint(equalToConstant: 32), more.heightAnchor.constraint(equalToConstant: 36)])
        let add = NSStackView(views: [new, more])
        (add.spacing, add.distribution) = (1, .fill)
        new.setContentHuggingPriority(.init(1), for: .horizontal)
        add.widthAnchor.constraint(equalToConstant: Self.sidebarWidth).isActive = true

        func tool(_ title: String, _ symbol: String, _ tip: String, _ color: NSColor? = nil, action: Selector? = nil, _ body: (() -> Void)? = nil) -> NSView {
            let button = FlatButton(title, symbol, size: 11, weight: .medium, symbolSize: 15)
            (button.imagePosition, button.fill, button.hasBorder, button.toolTip, button.contentTintColor) = (.imageAbove, .button, true, tip, color)
            button.titleColor = .labelColor
            NSLayoutConstraint.activate([button.widthAnchor.constraint(equalToConstant: 68), button.heightAnchor.constraint(equalToConstant: 48)])
            if let action {
                (button.target, button.action) = (list, action)
                tools.append((button, action))
            } else if let body { button.whenUsed(body) }
            return button
        }
        func gap() -> NSView {
            let line = Card(.line, radius: 0)
            NSLayoutConstraint.activate([line.widthAnchor.constraint(equalToConstant: 1), line.heightAnchor.constraint(equalToConstant: 30)])
            return line
        }
        search.placeholderString = "Search downloads"
        search.sendsSearchStringImmediately = true
        search.whenUsed { [weak self] in
            guard let self else { return }
            list.search = search.stringValue
            if !page.isList, !search.stringValue.isEmpty { show(.downloads) }
        }
        let width = search.widthAnchor.constraint(equalToConstant: Self.detailsWidth - 36 - 7)
        width.priority = .defaultLow
        NSLayoutConstraint.activate([width, search.widthAnchor.constraint(greaterThanOrEqualToConstant: 110)])
        let options = FlatButton("", "slider.horizontal.3", size: 14)
        (options.fill, options.hasBorder, options.toolTip) = (.button, true, "What the window shows")
        options.setAccessibilityLabel("View options")
        options.whenUsed { [weak self, weak options] in if let self, let options { viewMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: options.isFlipped ? options.bounds.height + 4 : -4), in: options) } }
        NSLayoutConstraint.activate([options.widthAnchor.constraint(equalToConstant: 36), options.heightAnchor.constraint(equalToConstant: 32)])
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [
            add, tool("Batch", "square.on.square", "Add many links, numbered ones too") { [weak self] in self?.onBatch() },
            tool("Grabber", "viewfinder", "List the files a web page links to") { [weak self] in self?.onGrab() }, gap(),
            tool("Start", "play.fill", "Start the selected downloads", .systemGreen, action: #selector(ListController.resumeSelected(_:))),
            tool("Pause", "pause.fill", "Pause the selected downloads", .systemOrange, action: #selector(ListController.pauseSelected(_:))),
            tool("Stop All", "stop.fill", "Pause everything", .systemRed, action: #selector(ListController.pauseAll(_:))),
            tool("Delete", "trash", "Remove the selected downloads from the list", .systemRed, action: #selector(ListController.removeSelected(_:))),
            space, search, options,
        ])
        row.spacing = 7
        row.setCustomSpacing(columns.spacing, after: add)
        return row
    }

    private func makeBottom() -> NSView {
        limit.isBordered = false
        limit.font = .systemFont(ofSize: 12)
        limit.setAccessibilityLabel("Speed limit")
        limit.toolTip = "Speed limit for all downloads together"
        let space = NSView()
        space.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [counts, space, speed, limit])
        row.spacing = 12
        return row
    }

    // MARK: Menus

    private func addMenu() -> NSMenu {
        let menu = NSMenu(), list = list
        menu.items = [
            NSMenuItem("Paste from Clipboard") { list.paste(nil) }, NSMenuItem("Batch Download…") { [weak self] in self?.onBatch() }, .separator(),
            NSMenuItem("Video from a Page…") { list.onAdd("", .ytdlp) }, NSMenuItem("Gallery or Photos…") { list.onAdd("", .gallery) }, NSMenuItem("Files on a Page…") { [weak self] in self?.onGrab() }, .separator(),
            NSMenuItem("Run a Command…") { [weak self] in self?.onCommand() },
        ]
        return menu
    }

    private func viewMenu() -> NSMenu {
        let menu = NSMenu()
        menu.items = View.Part.allCases.map { part in
            let item = NSMenuItem("Show " + part.name) { [weak self] in self?.toggle(part) }
            item.state = View.isShown(part) ? .on : .off
            return item
        } + [.separator(), {
            let item = NSMenuItem("Newest First") { [weak self] in self?.list.table.sortDescriptors = [] }
            item.state = list.table.sortDescriptors.isEmpty ? .on : .off
            return item
        }()]
        return menu
    }

    /// Kept short: everything else is in the settings.
    private func showLimit() {
        let now = model.settings.speedLimit, title = now == 0 ? "Unlimited" : Format.speed(Double(now))
        guard limit.itemArray.first?.title != title else { return }
        let menu = NSMenu(), model = model
        let heading = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        heading.image = .symbol(now == 0 ? "globe" : "gauge.with.dots.needle.33percent")
        menu.addItem(heading)
        for bytes in [0, 500_000, 1_000_000, 2_000_000, 5_000_000, 10_000_000, 20_000_000, 50_000_000] as [Int64] {
            let item = NSMenuItem(bytes == 0 ? "Unlimited" : Format.speed(Double(bytes))) { model.change { $0.speedLimit = bytes } }
            item.state = bytes == now ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem("Other…") { [weak self] in self?.showSettings(.downloads) })
        limit.menu = menu
    }

    // MARK: Pages

    func show(_ page: Page) { tabs.choose(page.rawValue) }
    func showSettings(_ part: Screen.Page) {
        settings.choose(part)
        show(.settings)
    }

    private func turned(to new: Page) {
        window?.makeFirstResponder(nil) // what was just typed counts
        page = new
        let controller: NSViewController?
        switch new {
        case .downloads, .videos, .galleries:
            list.scope = new == .videos ? .videos : new == .galleries ? .galleries : .all
            controller = nil
        case .scheduler: controller = scheduler
        case .queues: controller = queues
        case .settings: controller = settings
        }
        if controller !== other {
            holder?.removeFromSuperview()
            holder = nil
            other?.removeFromParent()
            other = controller
            if let controller {
                window?.contentViewController?.addChild(controller)
                let card = PageCard(controller.view)
                centre.fill(with: card)
                holder = card
            }
        }
        list.view.isHidden = controller != nil
        if controller == nil { list.refresh(); window?.makeFirstResponder(list.table) }
        arrange()
        refresh()
    }

    /// Holds a page of any height, at the top and in the middle.
    private final class PageCard: Card {
        init(_ content: NSView) {
            super.init()
            let box = Flipped(), scroll = scroller(box)
            fill(with: scroll, 4)
            for view in [box, content] { view.translatesAutoresizingMaskIntoConstraints = false }
            box.addSubview(content)
            NSLayoutConstraint.activate([
                box.widthAnchor.constraint(equalTo: scroll.widthAnchor), content.topAnchor.constraint(equalTo: box.topAnchor, constant: 8), content.centerXAnchor.constraint(equalTo: box.centerXAnchor),
                box.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: 8),
            ])
        }
        required init?(coder: NSCoder) { fatalError("not used") }
    }

    // MARK: Parts that come and go

    func toggle(_ part: View.Part) {
        View.set(part, !View.isShown(part))
        arrange()
        refresh()
    }

    /// Shows what the user wants and what there is room for.
    private func arrange() {
        guard let size = window?.contentView?.bounds.size else { return }
        let hasSidebar = View.isShown(.sidebar), hasDetails = View.isShown(.details) && page.isList && size.width >= 1120, hasActivity = View.isShown(.activity) && page.isList && size.height >= 600
        if sidebarCard.isHidden == hasSidebar { sidebarCard.isHidden = !hasSidebar }
        if hasDetails, inspector.superview == nil {
            columns.addArrangedSubview(inspector)
            NSLayoutConstraint.activate([inspector.widthAnchor.constraint(equalToConstant: Self.detailsWidth), inspector.heightAnchor.constraint(equalTo: columns.heightAnchor)])
        }
        if hasDetails || inspector.superview != nil, inspector.isHidden == hasDetails { inspector.isHidden = !hasDetails }
        if hasActivity, activity.superview == nil {
            middle.addArrangedSubview(activity)
            NSLayoutConstraint.activate([activity.heightAnchor.constraint(equalToConstant: 196), activity.widthAnchor.constraint(equalTo: middle.widthAnchor)])
        }
        if hasActivity || activity.superview != nil, activity.isHidden == hasActivity { activity.isHidden = !hasActivity }
    }

    // MARK: Showing

    private func refresh() {
        guard let window, window.isVisible else { return }
        let snapshot = model.snapshot
        var numbers = (downloading: 0, queued: 0, paused: 0, completed: 0)
        for item in snapshot.items {
            switch item.state {
            case .looking, .downloading, .finishing: numbers.downloading += 1
            case .queued: numbers.queued += 1
            case .paused: numbers.paused += 1
            case .completed: numbers.completed += 1
            case .failed: break
            }
        }
        let installing = model.installing.sorted { $0.key.rawValue < $1.key.rawValue }.map { "getting \($0.key.name) \(Int($0.value * 100)) %" }
        counts.show((["\(numbers.downloading) downloading", "\(numbers.queued) queued", "\(numbers.paused) paused", "\(numbers.completed) completed"] + installing).joined(separator: "   |   "))
        speed.show("Speed: " + (snapshot.speed < 1 ? "0 KB/s" : Format.speed(snapshot.speed)))
        showLimit()
        sidebar.refresh()
        if activity.superview != nil, !activity.isHidden { activity.refresh() }
        selectionChanged()
    }

    private func selectionChanged() {
        for (button, action) in tools {
            let isPossible = (page.isList || action == #selector(ListController.pauseAll(_:))) && list.isPossible(action)
            if button.isEnabled != isPossible { button.isEnabled = isPossible }
        }
        if inspector.superview != nil, !inspector.isHidden { inspector.refresh() }
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        list.refresh()
        refresh()
    }

    func focusSearch() { window?.makeFirstResponder(search) }
}
