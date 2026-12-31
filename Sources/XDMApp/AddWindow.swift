import AppKit
import XDMCore

/// Takes one link, shows what it offers and lets the user choose; or takes many and one choice for all.
@MainActor
final class AddWindow: NSWindowController, NSTextViewDelegate {
    private let model = Model.shared
    private let text: NSTextView
    private let status = note(""), spinner = NSProgressIndicator()
    private let tools = NSSegmentedControl(labels: ["Automatic"] + Tool.allCases.map(\.name), trackingMode: .selectOne, target: nil, action: nil)
    private let quality = NSPopUpButton(), options = NSTextField(string: ""), more = NSButton(), optionsLabel = NSTextField(labelWithString: ""), hint = note("")
    private let folder: FolderChooser
    private let start = NSButton(title: "Download", target: nil, action: nil), later = NSButton(title: "Add Paused", target: nil, action: nil)
    private var grid: NSGridView!

    private var links: [URL] = []
    private var found: (link: URL, tool: Tool?, options: String, what: Found)?
    private var looking: Task<Void, Never>?

    private let queue = NSPopUpButton()
    private let isBatch: Bool

    /// - Parameter isBatch: starts with room for many links.
    init(_ links: String, tool: Tool? = nil, isBatch: Bool = false) {
        self.isBatch = isBatch
        let scroll = NSTextView.scrollableTextView()
        text = scroll.documentView as! NSTextView
        folder = FolderChooser(Model.shared.settings.folder)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 240), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = isBatch ? "Batch Download" : "New Download"
        window.isReleasedWhenClosed = false

        text.isRichText = false
        text.font = .systemFont(ofSize: 13)
        text.textContainerInset = NSSize(width: 2, height: 5)
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.isAutomaticTextReplacementEnabled = false
        text.isAutomaticSpellingCorrectionEnabled = false
        text.isContinuousSpellCheckingEnabled = false
        text.allowsUndo = true
        text.delegate = self
        text.setAccessibilityLabel("Links")
        (scroll.borderType, scroll.autohidesScrollers) = (.bezelBorder, true)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isHidden = true
        options.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        status.preferredMaxLayoutWidth = 390
        hint.preferredMaxLayoutWidth = 420
        more.setButtonType(.pushOnPushOff)
        more.bezelStyle = .disclosure
        more.title = ""
        more.setAccessibilityLabel("Options")
        more.whenUsed { [weak self] in self?.showOptions() }
        start.keyEquivalent = "\r"
        start.whenUsed { [weak self] in self?.add(starting: true) }
        later.whenUsed { [weak self] in self?.add(starting: false) }
        let cancel = NSButton(title: "Cancel", target: nil, action: nil).whenUsed { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1B}"

        tools.selectedSegment = tool.flatMap { Tool.allCases.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        queue.addItems(withTitles: model.settings.queues.map(\.name))
        tools.segmentDistribution = .fillProportionally
        tools.setAccessibilityLabel("Read by")
        tools.setToolTip("XDM reads files and streams by itself and leaves web pages to yt-dlp", forSegment: 0)
        for (n, tool) in Tool.allCases.enumerated() { tools.setToolTip(tool.summary, forSegment: n + 1) }
        tools.whenUsed { [weak self] in self?.toolChanged() }

        let state = NSStackView(views: [spinner, status])
        state.alignment = .firstBaseline
        let advanced = NSStackView(views: [more, optionsLabel])
        advanced.spacing = 4
        grid = NSGridView(views: [
            [NSTextField(labelWithString: "Links:"), scroll],
            [NSGridCell.emptyContentView, state],
            [NSTextField(labelWithString: "Read by:"), tools],
            [NSTextField(labelWithString: "Quality:"), quality],
            [NSTextField(labelWithString: "Save to:"), folder],
            [NSTextField(labelWithString: "Queue:"), queue],
            [NSGridCell.emptyContentView, advanced],
            [NSGridCell.emptyContentView, options],
            [NSGridCell.emptyContentView, hint],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 8
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 0).rowAlignment = .none
        grid.cell(atColumnIndex: 0, rowIndex: 0).yPlacement = .top
        grid.row(at: 5).isHidden = model.settings.queues.count < 2
        for row in [2, 4, 6] { grid.row(at: row).center() }

        let buttons = NSStackView(views: [later] + (isBatch ? [NSButton(title: "Open Text File…", target: nil, action: nil).whenUsed { [weak self] in self?.openFile() }] : []) + [NSView(), cancel, start]), box = NSView()
        for view in [grid!, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 420), scroll.heightAnchor.constraint(equalToConstant: isBatch ? 150 : 62),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 390), status.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),
            tools.widthAnchor.constraint(equalTo: scroll.widthAnchor), quality.widthAnchor.constraint(equalTo: scroll.widthAnchor), folder.widthAnchor.constraint(equalTo: scroll.widthAnchor), options.widthAnchor.constraint(equalTo: scroll.widthAnchor),
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 20), grid.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20),
            buttons.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 18), buttons.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -20),
            buttons.leadingAnchor.constraint(equalTo: grid.leadingAnchor), buttons.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
        ])
        window.contentView = box
        window.initialFirstResponder = text
        text.string = links
        showOptions()
        changed()
        model.observe { [weak self] in self?.showInstallation() }
        window.center()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// More links for a window that is already open.
    func append(_ links: String) {
        guard !links.isEmpty else { return }
        text.string = [text.string, links].filter { !$0.isEmpty }.joined(separator: "\n")
        changed()
    }

    private func showOptions() {
        for row in 7...8 { grid.row(at: row).isHidden = more.state == .off }
        let tool = tool ?? .ytdlp
        optionsLabel.stringValue = "Options for \(tool.name)"
        options.placeholderString = tool.sample
        hint.stringValue = "\(tool.name) then does the whole download itself, following these options."
        resize()
    }

    /// Keeps the top edge where it is while the content grows and shrinks.
    private func resize() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).size
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    private func openFile() {
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let file = panel.url, let content = try? String(contentsOf: file, encoding: .utf8) else { return }
        text.string = content
        changed()
    }

    // MARK: Looking

    func textDidChange(_ notification: Notification) { changed() }

    /// Return starts the download, Tab moves on. Option-Return makes a new line.
    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): add(starting: true)
        case #selector(NSResponder.insertTab(_:)): window?.selectNextKeyView(nil)
        case #selector(NSResponder.insertBacktab(_:)): window?.selectPreviousKeyView(nil)
        default: return false
        }
        return true
    }

    private var extra: String { more.state == .on ? options.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : "" }

    /// Nil if XDM decides.
    private var tool: Tool? { tools.selectedSegment > 0 ? Tool.allCases[tools.selectedSegment - 1] : nil }
    private func toolChanged() {
        showOptions()
        links = [] // look again
        changed()
    }

    private func changed() {
        let new = Links.find(in: Links.expand(text.string))
        (start.isEnabled, later.isEnabled) = (!new.isEmpty, !new.isEmpty)
        guard new != links || new.isEmpty else { return }
        links = new
        found = nil
        looking?.cancel()
        spin(false)
        fillQualities()
        switch new.count {
        case 0: say(text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (isBatch ? "One link in each line. photo[01-20].jpg stands for twenty of them, part[a-f].zip for six." : "Paste one or more links.") : "There is no web address in this text.")
        case 1: look(at: new[0])
        default: say("\(new.count) links. The quality applies to all of them, or the closest one there is.")
        }
    }

    private func say(_ message: String, isError: Bool = false) {
        status.stringValue = message
        status.textColor = isError ? .systemRed : .secondaryLabelColor
        resize()
    }

    /// The text moves to the left edge while there is nothing to wait for.
    private func spin(_ isBusy: Bool) {
        spinner.isHidden = !isBusy
        if isBusy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private func look(at link: URL) {
        spin(true)
        say("Looking at the link…")
        let extra = extra, tool = tool
        looking = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // the user may still be typing
            guard !Task.isCancelled else { return }
            do {
                guard case .found(let what) = try await model.ask(.look(Lookup(url: link, tool: tool), options: extra)), !Task.isCancelled else { return }
                spin(false)
                found = (link, tool, extra, what)
                switch what {
                case .file(let info): say([info.filename, info.total.map(Format.bytes), info.resumable ? nil : "cannot be resumed"].compactMap { $0 }.joined(separator: " · "))
                case .media(let info) where !info.entries.isEmpty: say("\(info.title) · \(info.entries.count) videos, which get a folder of their own")
                case .media(let info) where info.qualities.contains { $0.kind == .file }: say([info.title, info.site].joined(separator: " · "))
                case .media(let info): say([info.title, info.site, info.isLive ? "live" : info.duration.map(Format.clock)].compactMap { $0 }.joined(separator: " · "))
                }
                fillQualities()
            } catch {
                guard !Task.isCancelled else { return }
                spin(false)
                say(error.localizedDescription, isError: true)
            }
        }
    }

    /// The first time, a tool has to be fetched before it can look.
    private func showInstallation() {
        guard !spinner.isHidden, let (package, done) = model.installing.first else { return }
        say("Installing \(package.name)… \(Int(done * 100)) %")
    }

    // MARK: Choosing

    private func fillQualities() {
        let menu = NSMenu()
        func add(_ title: String, _ want: Want) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.representedObject = want
            menu.addItem(item)
        }
        quality.isEnabled = true
        if case .file(let info)? = found?.what {
            add((info.filename as NSString).pathExtension.uppercased() + " file", Want())
            quality.isEnabled = false
        } else if case .media(let info)? = found?.what, info.entries.isEmpty {
            var last = ""
            for q in info.qualities {
                let section = q.isTrack ? "Everything the site has, as it is" : q.isAlternate ? "Other encodings" : q.kind == .audio ? "Sound only" : ""
                if section != last {
                    if menu.numberOfItems > 0 { menu.addItem(.separator()) }
                    menu.addItem(NSMenuItem(title: section, action: nil, keyEquivalent: ""))
                    last = section
                }
                var parts = [q.label]
                if q.container.uppercased() != q.label.uppercased() { parts.append(q.container.uppercased()) }
                if q.codecs.uppercased() != q.label.uppercased() { parts.append(q.codecs) }
                if q.isSilent { parts.append("no sound") }
                if let bytes = q.bytes { parts.append((q.isEstimate ? "about " : "") + Format.bytes(bytes)) }
                if let name = q.name { parts.append(name) }
                add(parts.filter { !$0.isEmpty }.joined(separator: " · "), q.want)
            }
        } else if tool == .gallery {
            add("All files", Want(.all))
        } else {
            add("Best quality", Want())
            for height in [2160, 1440, 1080, 720, 480, 360] { add("Up to \(height)p", Want(height: height)) }
            menu.addItem(.separator())
            add("Sound only, as the site has it", Want(.audio))
            add("Sound only (M4A)", Want(.m4a))
            add("Sound only (MP3)", Want(.mp3))
        }
        menu.autoenablesItems = false
        for item in menu.items where item.representedObject == nil { item.isEnabled = false }
        quality.menu = menu
        quality.selectItem(at: menu.items.firstIndex { $0.representedObject != nil } ?? 0)
    }

    private func add(starting: Bool) {
        guard !links.isEmpty else { return NSSound.beep() }
        let want = quality.selectedItem?.representedObject as? Want ?? Want(), extra = extra, tool = tool, folder = folder.folder
        let queues = model.settings.queues, place = queue.indexOfSelectedItem
        let items = links.map { link -> Item in
            var item = Item(url: link, source: .link(want), folder: folder)
            if let found, found.link == link, found.tool == tool, found.options == extra {
                switch found.what {
                case .file(let info): item = Item(url: link, title: info.filename, folder: folder)
                case .media(let info): item = Item(info, at: link, want, folder: folder)
                }
            }
            if item.source != .file { item.tool = tool }
            item.options = extra.isEmpty ? nil : extra
            item.queue = place > 0 && queues.indices.contains(place) ? queues[place].id : nil
            return item
        }
        model.send(.add(items, start: starting))
        close()
    }

    override func close() {
        looking?.cancel()
        super.close()
    }
}
