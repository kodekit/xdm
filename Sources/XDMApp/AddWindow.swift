import AppKit
import XDMCore

/// Takes one link, shows what it offers and lets the user choose; or takes many and one choice for all.
@MainActor
final class AddWindow: NSWindowController, NSTextViewDelegate {
    private let model = Model.shared
    private let text: NSTextView
    private let status = note(""), spinner = NSProgressIndicator()
    private let quality = NSPopUpButton(), options = NSTextField(string: ""), more = NSButton()
    private let folder: FolderChooser
    private let start = NSButton(title: "Download", target: nil, action: nil), later = NSButton(title: "Add Paused", target: nil, action: nil)
    private var grid: NSGridView!

    private var links: [URL] = []
    private var found: (link: URL, options: String, what: Found)?
    private var looking: Task<Void, Never>?

    init(_ links: String) {
        let scroll = NSTextView.scrollableTextView()
        text = scroll.documentView as! NSTextView
        folder = FolderChooser(Model.shared.settings.folder)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 240), styleMask: [.titled, .closable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Add Download"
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
        options.placeholderString = "--write-subs --embed-thumbnail"
        options.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        status.preferredMaxLayoutWidth = 390
        let hint = note("yt-dlp then does the whole download itself, following these options.")
        hint.preferredMaxLayoutWidth = 420
        more.setButtonType(.pushOnPushOff)
        more.bezelStyle = .disclosure
        more.title = ""
        more.setAccessibilityLabel("yt-dlp options")
        more.whenUsed { [weak self] in self?.showOptions() }
        start.keyEquivalent = "\r"
        start.whenUsed { [weak self] in self?.add(starting: true) }
        later.whenUsed { [weak self] in self?.add(starting: false) }
        let cancel = NSButton(title: "Cancel", target: nil, action: nil).whenUsed { [weak self] in self?.close() }
        cancel.keyEquivalent = "\u{1B}"

        let state = NSStackView(views: [spinner, status])
        state.alignment = .firstBaseline
        let advanced = NSStackView(views: [more, NSTextField(labelWithString: "Options for yt-dlp")])
        advanced.spacing = 4
        grid = NSGridView(views: [
            [NSTextField(labelWithString: "Links:"), scroll],
            [NSGridCell.emptyContentView, state],
            [NSTextField(labelWithString: "Quality:"), quality],
            [NSTextField(labelWithString: "Save to:"), folder],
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
        grid.row(at: 3).center()
        grid.row(at: 4).center()

        let buttons = NSStackView(views: [later, NSView(), cancel, start]), box = NSView()
        for view in [grid!, buttons] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.widthAnchor.constraint(equalToConstant: 420), scroll.heightAnchor.constraint(equalToConstant: 62),
            status.widthAnchor.constraint(lessThanOrEqualToConstant: 390), status.heightAnchor.constraint(greaterThanOrEqualToConstant: 16),
            quality.widthAnchor.constraint(equalTo: scroll.widthAnchor), folder.widthAnchor.constraint(equalTo: scroll.widthAnchor), options.widthAnchor.constraint(equalTo: scroll.widthAnchor),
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
        for row in 5...6 { grid.row(at: row).isHidden = more.state == .off }
        resize()
    }

    /// Keeps the top edge where it is while the content grows and shrinks.
    private func resize() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).size
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height), display: true)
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

    private func changed() {
        let new = Links.find(in: text.string)
        (start.isEnabled, later.isEnabled) = (!new.isEmpty, !new.isEmpty)
        guard new != links || new.isEmpty else { return }
        links = new
        found = nil
        looking?.cancel()
        spin(false)
        fillQualities()
        switch new.count {
        case 0: say(text.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Paste one or more links." : "There is no web address in this text.")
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
        let extra = extra
        looking = Task {
            try? await Task.sleep(nanoseconds: 300_000_000) // the user may still be typing
            guard !Task.isCancelled else { return }
            do {
                let what = try await model.manager.look(Lookup(url: link), options: extra)
                guard !Task.isCancelled else { return }
                spin(false)
                found = (link, extra, what)
                switch what {
                case .file(let info): say([info.filename, info.total.map(Format.bytes), info.resumable ? nil : "cannot be resumed"].compactMap { $0 }.joined(separator: " · "))
                case .media(let info) where !info.entries.isEmpty: say("\(info.title) · \(info.entries.count) videos, which get a folder of their own")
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
            var last: (Quality.Kind, Bool)?
            for q in info.qualities {
                if let last, last != (q.kind, q.isAlternate) { menu.addItem(.separator()) }
                last = (q.kind, q.isAlternate)
                var parts = [q.label]
                if q.kind == .video { parts += [q.container.uppercased(), q.codecs] }
                if q.isSilent { parts.append("no sound") }
                if let bytes = q.bytes { parts.append((q.isEstimate ? "about " : "") + Format.bytes(bytes)) }
                let kind: Want.Kind = q.kind == .video ? .video : q.id.hasPrefix("mp3:") ? .mp3 : .m4a
                add(parts.filter { !$0.isEmpty }.joined(separator: " · "), Want(kind, height: q.height, id: q.id))
            }
        } else {
            add("Best quality", Want())
            for height in [2160, 1440, 1080, 720, 480, 360] { add("Up to \(height)p", Want(height: height)) }
            menu.addItem(.separator())
            add("Sound only (M4A)", Want(.m4a))
            add("Sound only (MP3)", Want(.mp3))
        }
        quality.menu = menu
        quality.selectItem(at: 0)
    }

    private func add(starting: Bool) {
        guard !links.isEmpty else { return NSSound.beep() }
        let want = quality.selectedItem?.representedObject as? Want ?? Want(), extra = extra, folder = folder.folder
        let items = links.map { link -> Item in
            var item = Item(url: link, source: .link(want), folder: folder)
            if let found, found.link == link, found.options == extra {
                switch found.what {
                case .file(let info): item = Item(url: link, title: info.filename, folder: folder)
                case .media(let info): item = Item(info, at: link, want, folder: folder)
                }
            }
            item.options = extra.isEmpty ? nil : extra
            return item
        }
        let manager = model.manager
        Task { for item in items { await manager.add(item, start: starting) } }
        close()
    }

    override func close() {
        looking?.cancel()
        super.close()
    }
}
