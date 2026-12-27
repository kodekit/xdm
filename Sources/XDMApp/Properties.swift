import AppKit
import XDMCore

/// Everything about one download. What can still be changed is changed here, above all the link.
@MainActor
final class PropertiesWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private let model = Model.shared
    private let id: UUID
    private var item: Item
    private let onClose: () -> Void

    private let icon = KindIcon(), name = NSTextField(string: ""), state = NSTextField(wrappingLabelWithString: "")
    private let link = NSTextField(string: ""), renew = NSButton(title: "Use This Link", target: nil, action: nil), hint = note("")
    private let page = NSTextField(labelWithString: ""), sources = NSTextField(wrappingLabelWithString: "")
    private let size = NSTextField(labelWithString: ""), resumable = NSTextField(labelWithString: ""), format = NSTextField(wrappingLabelWithString: "")
    private let reader = NSTextField(wrappingLabelWithString: ""), dates = NSTextField(labelWithString: ""), saved = NSTextField(labelWithString: "")
    private lazy var folder = FolderChooser(item.folder) { [weak self] in self.map { $0.model.send(.edit($0.id, name: nil, folder: $0.folder.folder)) } }
    private let fetch = NSButton(title: "Get New Link from Web Page", target: nil, action: nil), openPage = NSButton(title: "Open", target: nil, action: nil)
    private let grid = NSGridView()
    private var rows: [String: NSGridRow] = [:]
    private var asking: Task<Void, Never>?, inspecting: Task<Void, Never>?
    private var askedAbout: Item.State?
    /// A word about the link that stays until the next one.
    private var remark: (text: String, isError: Bool)?
    private var isFirst = true

    init(_ item: Item, onClose: @escaping () -> Void) {
        (id, self.item, self.onClose) = (item.id, item, onClose)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.delegate = self
        build()
        model.observe { [weak self] in self?.refresh() }
        refresh()
        window.center()
        window.makeFirstResponder(nil)
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        for label in [state, page, sources, size, resumable, format, reader, dates, saved] { label.isSelectable = true }
        for label in [state, sources, format, reader] { label.preferredMaxLayoutWidth = 420 }
        for label in [page, saved] { label.lineBreakMode = .byTruncatingMiddle }
        sources.maximumNumberOfLines = 4
        sources.lineBreakMode = .byCharWrapping
        sources.cell?.truncatesLastVisibleLine = true
        hint.preferredMaxLayoutWidth = 420
        for field in [name, link] {
            field.delegate = self
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
        }
        name.setAccessibilityLabel("Name")
        link.setAccessibilityLabel("Link")
        for button in [renew, fetch, openPage] { button.controlSize = .small }
        renew.whenUsed { [weak self] in self?.useLink(isConfirmed: false) }
        fetch.whenUsed { [weak self] in self?.fetchLink() }
        openPage.whenUsed { [weak self] in if let page = self?.item.site { NSWorkspace.shared.open(page) } }
        func small(_ title: String, _ body: @escaping () -> Void) -> NSButton {
            let button = NSButton(title: title, target: nil, action: nil).whenUsed(body)
            button.controlSize = .small
            return button
        }
        func line(_ views: NSView...) -> NSStackView {
            let stack = NSStackView(views: views)
            stack.spacing = 6
            views[0].setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            views[0].setContentHuggingPriority(.defaultLow, for: .horizontal)
            stack.widthAnchor.constraint(equalToConstant: 420).isActive = true
            return stack
        }
        let title = line(name, icon)
        folder.widthAnchor.constraint(equalToConstant: 420).isActive = true
        NSLayoutConstraint.activate([icon.widthAnchor.constraint(equalToConstant: 26), icon.heightAnchor.constraint(equalToConstant: 26)])
        for (key, label, content) in [
            ("name", "Name:", title), ("state", "Status:", state),
            ("link", "Link:", line(link, small("Copy") { [weak self] in self.map { Self.copy($0.link.stringValue) } })),
            ("renew", "", NSStackView(views: [renew, fetch])), ("hint", "", hint),
            ("page", "Web page:", line(page, small("Copy") { [weak self] in Self.copy(self?.item.site?.absoluteString) }, openPage)),
            ("sources", "Data from:", line(sources, small("Copy") { [weak self] in Self.copy(self?.sources.toolTip) })),
            ("folder", "Save to:", folder),
            ("saved", "Saved as:", line(saved, small("Copy Path") { [weak self] in Self.copy(self?.item.file?.path) }, small("Show in Finder") { [weak self] in self?.reveal() })),
            ("size", "Size:", size), ("resumable", "Can continue:", resumable), ("format", "Format:", format), ("reader", "Read by:", reader), ("dates", "Added:", dates),
        ] as [(String, String, NSView)] {
            let row = grid.addRow(with: [NSTextField(labelWithString: label), content])
            row.rowAlignment = .firstBaseline
            if ["name", "folder"].contains(key) { row.center() }
            rows[key] = row
        }
        grid.rowSpacing = 9
        grid.columnSpacing = 8
        grid.column(at: 0).xPlacement = .trailing
        grid.translatesAutoresizingMaskIntoConstraints = false
        let box = NSView()
        box.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 20), grid.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -20),
            grid.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 20), grid.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20),
        ])
        window!.contentView = box
    }

    private static func copy(_ text: String?) {
        guard let text, !text.isEmpty else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func reveal() { if let file = item.file { NSWorkspace.shared.activateFileViewerSelecting([file]) } }

    // MARK: Showing

    private func refresh() {
        guard let window else { return }
        guard let now = model.item(id) else { return close() } // removed from the list
        let before = item, activity = model.snapshot.activities[id]
        item = now
        let isOpen = now.state.isUnfinished, isWeb = ["http", "https"].contains(now.url.scheme?.lowercased() ?? "")
        var isConversion = false
        if case .conversion = now.source { isConversion = true }

        set(window, \.title, now.displayName)
        icon.kind = now.category
        if !isEditing(name) { set(name, \.stringValue, now.displayName) }
        name.isEditable = isOpen
        name.isBezeled = isOpen
        name.drawsBackground = isOpen
        set(state, \.stringValue, now.state == .completed ? "Finished" + (now.note.map { ". " + $0 } ?? "") : now.summary(activity))
        state.textColor = now.state == .failed ? .systemRed : .labelColor
        if isFirst || before.url != now.url { link.stringValue = now.url.isFileURL ? now.url.path : now.url.absoluteString }
        link.isEditable = isOpen && !isConversion
        showLinkState()
        set(page, \.stringValue, now.site?.absoluteString ?? "")
        set(saved, \.stringValue, now.file.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "")
        saved.toolTip = now.file?.path

        let total = activity?.total ?? now.total, received = activity?.received ?? now.received
        let exact = { (n: Int64) in "\(Format.bytes(n)) (\(n.formatted()) bytes)" }
        set(size, \.stringValue, now.state == .completed ? total.map(exact) ?? "" : total.map { "\(Format.bytes(received)) of \(activity?.isEstimate == true ? "about \(Format.bytes($0))" : exact($0))" }
            ?? (received > 0 ? Format.bytes(received) + " so far" : "Not known yet"))
        let connections = activity.map { $0.connections > 0 ? "  ·  \($0.connections) \($0.connections == 1 ? "connection" : "connections") now" : "" } ?? ""
        set(resumable, \.stringValue, (now.resumable == false ? "No, the server only sends the whole file" : now.resumable == true ? "Yes, after a pause it goes on where it stopped" : "Not known yet") + connections)
        var parts = [now.quality?.label, now.quality?.codecs].compactMap { $0 }.filter { !$0.isEmpty }
        if case .conversion(let target) = now.source { parts = [target.name] }
        if isFirst || before.file != now.file || before.quality != now.quality { set(format, \.stringValue, parts.joined(separator: " · ")) }
        set(reader, \.stringValue, [now.tool?.name ?? (now.source == .file || isConversion ? nil : "XDM or yt-dlp, whichever fits"), now.options.map { "with " + $0 }].compactMap { $0 }.joined(separator: ", "))
        let moment = { (d: Date) in d.formatted(date: .abbreviated, time: .shortened) }
        set(dates, \.stringValue, moment(now.added) + (now.finished.map { ", finished " + moment($0) } ?? ""))

        let isShown = ["renew": isOpen && !isConversion, "hint": isOpen && !isConversion, "page": now.page != nil && now.page != now.url && now.site != nil, "folder": isOpen, "saved": now.file != nil,
                       "sources": isOpen && !sources.stringValue.isEmpty, "resumable": isOpen && !isConversion && now.source == .file, "format": !format.stringValue.isEmpty, "reader": !reader.stringValue.isEmpty]
        var isResized = isFirst
        isFirst = false
        for (key, shown) in isShown { if let row = rows[key], row.isHidden == shown { row.isHidden = !shown; isResized = true } }
        fetch.isEnabled = now.site != nil && (isWeb || now.page != nil)
        if isResized { resize() }
        if askedAbout != now.state { askedAbout = now.state; inspect() }
    }

    /// Writes only what is different, because everything that is written is drawn again.
    private func set<Object: AnyObject>(_ object: Object, _ key: ReferenceWritableKeyPath<Object, String>, _ text: String) { if object[keyPath: key] != text { object[keyPath: key] = text } }
    private func isEditing(_ field: NSTextField) -> Bool { field.currentEditor() != nil }

    /// Keeps the top edge where it is.
    private func resize() {
        guard let window, let content = window.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = window.frameRect(forContentRect: NSRect(origin: .zero, size: content.fittingSize)).size
        window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    /// Asks where the data comes from, or what is in the finished file.
    private func inspect() {
        inspecting?.cancel()
        let item = item
        inspecting = Task {
            if item.state == .completed {
                guard let file = item.file, [.video, .music].contains(XDMCore.Category(filename: file.lastPathComponent)), let contents = try? await Toolbox.shared.contents(of: file), !Task.isCancelled else { return }
                let text = ([contents.seconds.map(Format.clock)].compactMap { $0 } + contents.tracks.map(\.summary)).joined(separator: "\n")
                if !text.isEmpty { set(format, \.stringValue, text) }
            } else if item.source != .file, case .sources(let urls)? = try? await model.ask(.sources(id)), !Task.isCancelled {
                set(sources, \.stringValue, urls.map(\.absoluteString).joined(separator: "\n"))
                sources.toolTip = sources.stringValue
            }
            refresh()
            resize()
        }
    }

    // MARK: Changing

    func editLink() { window?.makeFirstResponder(link) }

    private var typed: URL? { Links.find(in: link.stringValue).first }

    private func showLinkState() {
        renew.isEnabled = asking == nil && typed != nil && typed != item.url
        let text = remark?.text ?? (item.errorKind == .expired && item.state == .failed ? "The link has expired. " : "")
            + "If the link stops working, paste a new one here, or open the web page and click Download there again. XDM then goes on where it stopped."
        set(hint, \.stringValue, text)
        hint.textColor = remark?.isError == true ? .systemRed : .secondaryLabelColor
    }
    private func say(_ text: String?, isError: Bool = false) {
        remark = text.map { ($0, isError) }
        showLinkState()
        resize()
    }

    func controlTextDidChange(_ notification: Notification) { if notification.object as? NSTextField === link { say(nil) } }
    func controlTextDidEndEditing(_ notification: Notification) {
        guard notification.object as? NSTextField === name, item.state.isUnfinished, name.stringValue != item.displayName else { return }
        model.send(.edit(id, name: name.stringValue, folder: nil))
    }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === link, selector == #selector(NSResponder.insertNewline(_:)), renew.isEnabled else { return false }
        useLink(isConfirmed: false)
        return true
    }

    private func fetchLink() {
        guard let page = item.site else { return }
        model.send(.awaitLink(id))
        NSWorkspace.shared.open(page)
        say("Start the download on that page. XDM recognises it and goes on with this one.")
    }

    private func useLink(isConfirmed: Bool) {
        guard asking == nil, let url = typed, let window else { return NSSound.beep() }
        asking = Task {
            defer { asking = nil; showLinkState() }
            do {
                guard case .renewed(let renewal) = try await model.ask(.renew(id, url, isConfirmed: isConfirmed)) else { return }
                var question: NSAlert?
                switch renewal {
                case .same: break
                case _ where isConfirmed: break
                case .version:
                    question = NSAlert("Go on with this link?", "The server says that this is another version of the file, although it is just as long. If it really changed, the finished file will be damaged.", buttons: ["Go On", "Cancel"])
                case .other(let name, let bytes):
                    question = NSAlert("Start again with this link?", "It leads to another file: “\(name)”\(bytes.map { ", " + Format.bytes($0) } ?? ""). What has arrived so far does not fit and will be deleted.", buttons: ["Start Again", "Cancel"])
                }
                guard let question else { return say("The download goes on with the new link.") }
                if await question.beginSheetModal(for: window) == .alertFirstButtonReturn { DispatchQueue.main.async { self.useLink(isConfirmed: true) } }
            } catch is CancellationError {} catch { say(error.localizedDescription, isError: true) }
        }
        say("Checking the link…")
    }

    func windowWillClose(_ notification: Notification) {
        asking?.cancel()
        inspecting?.cancel()
        window?.makeFirstResponder(nil)
        onClose()
    }
}
