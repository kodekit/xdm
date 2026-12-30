import AppKit
import XDMCore

/// Runs the tools with whatever the user types, as in a terminal. Only these two programs, and no shell in between.
@MainActor
final class CommandWindow: NSWindowController, NSWindowDelegate, NSTextFieldDelegate {
    private let model = Model.shared
    private let tools = NSSegmentedControl(labels: Tool.allCases.map(\.name), trackingMode: .selectOne, target: nil, action: nil)
    private let line = NSTextField(string: ""), run = NSButton(title: "Run", target: nil, action: nil), help = NSButton(title: "Show Options", target: nil, action: nil)
    private let signIns = NSButton(checkboxWithTitle: "Use my sign-ins", target: nil, action: nil)
    private let folder: FolderChooser, output: NSTextView, state = NSTextField(labelWithString: "")

    private var running: Task<Void, Never>?
    private var printout = Printout()
    /// What the tool has printed since the last time it was shown.
    private let arrived = Locked(Data())
    private static let mostText = 400_000

    /// What was typed before, the latest last.
    private var past: [String] = UserDefaults.standard.stringArray(forKey: "commands") ?? []
    private var place: Int?

    init() {
        folder = FolderChooser(Model.shared.settings.folder)
        let scroll = NSTextView.scrollableTextView()
        output = scroll.documentView as! NSTextView
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 480), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: true)
        super.init(window: window)
        window.title = "Run a Command"
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 560, height: 300)
        window.delegate = self

        output.isEditable = false
        output.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        output.textContainerInset = NSSize(width: 4, height: 6)
        output.usesFindBar = true
        output.setAccessibilityLabel("Output")
        scroll.borderType = .bezelBorder
        line.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        line.delegate = self
        line.setAccessibilityLabel("Command")
        tools.selectedSegment = 0
        tools.setAccessibilityLabel("Tool")
        for (n, tool) in Tool.allCases.enumerated() { tools.setToolTip(tool.summary, forSegment: n) }
        tools.whenUsed { [weak self] in self?.showTool() }
        run.keyEquivalent = "\r"
        run.whenUsed { [weak self] in self?.startOrStop() }
        help.whenUsed { [weak self] in self?.start(["--help"]) }
        signIns.toolTip = "Hands over the sign-ins from the settings"
        state.textColor = .secondaryLabelColor
        state.lineBreakMode = .byTruncatingTail
        for view in [state, line] { view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal) }

        let top = NSStackView(views: [tools, help, NSView(), signIns]), middle = NSStackView(views: [line, run]), bottom = NSStackView(views: [folder, NSView(), state])
        for stack in [top, middle, bottom] { stack.spacing = 8 }
        folder.widthAnchor.constraint(lessThanOrEqualToConstant: 380).isActive = true
        let box = NSView()
        for view in [top, middle, scroll, bottom] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
            NSLayoutConstraint.activate([view.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 16), view.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -16)])
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: box.topAnchor, constant: 16), middle.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 10),
            scroll.topAnchor.constraint(equalTo: middle.bottomAnchor, constant: 10), bottom.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            bottom.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -12), scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 100),
        ])
        window.contentView = box
        window.initialFirstResponder = line
        window.setContentSize(NSSize(width: 760, height: 480))
        window.center()
        window.setFrameAutosaveName("Commands")
        showTool()
        model.observe { [weak self] in self?.showInstallation() }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private var tool: Tool { Tool.allCases[max(0, tools.selectedSegment)] }
    private func showTool() {
        switch tool {
        case .ytdlp: line.placeholderString = "-F https://www.youtube.com/watch?v=…"
        case .gallery: line.placeholderString = "--range 1-10 https://www.instagram.com/…"
        }
    }

    // MARK: Typing

    /// macOS may turn `--` into a dash and quotes into curly ones while someone types. No tool understands those.
    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView else { return }
        (editor.isAutomaticDashSubstitutionEnabled, editor.isAutomaticQuoteSubstitutionEnabled, editor.isAutomaticTextReplacementEnabled) = (false, false, false)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)) where !past.isEmpty: place = max(0, (place ?? past.count) - 1)
        case #selector(NSResponder.moveDown(_:)) where place != nil: place = place! + 1 < past.count ? place! + 1 : nil
        default: return false
        }
        line.stringValue = place.map { past[$0] } ?? ""
        textView.setSelectedRange(NSRange(location: (line.stringValue as NSString).length, length: 0))
        return true
    }

    private func startOrStop() {
        guard running == nil else {
            running?.cancel()
            return
        }
        var typed = line.stringValue.trimmingCharacters(in: .whitespacesAndNewlines), words = Command.split(typed)
        // The name of the tool may come first, the way it would in a terminal.
        if let first = words.first, let named = Tool(rawValue: first.lowercased()) {
            tools.selectedSegment = Tool.allCases.firstIndex(of: named)!
            words.removeFirst()
            showTool()
        } else if !words.isEmpty { typed = tool.rawValue + " " + typed }
        guard !words.isEmpty else { return NSSound.beep() }
        past = Array((past.filter { $0 != typed } + [typed]).suffix(50))
        UserDefaults.standard.set(past, forKey: "commands")
        place = nil
        start(words)
    }

    // MARK: Running

    private func start(_ words: [String]) {
        guard running == nil else { return NSSound.beep() }
        let tool = tool, model = model, folder = folder.folder, withSignIns = signIns.state == .on, arrived = arrived
        (run.title, run.keyEquivalent) = ("Stop", "") // pressing Return once too often stops nothing
        help.isEnabled = false
        (printout, output.string) = (Printout(), "")
        append(Data("$ \(tool.rawValue) \(words.joined(separator: " "))\n".utf8))
        say("Running…")
        let showing = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.showArrived() } }
        running = Task {
            var text: String, file: URL?
            do {
                try await model.ask(.install(tool.package))
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                var signIn: [String] = []
                if withSignIns { (signIn, file) = try SignIns.arguments() }
                let status = try await Toolbox.shared.command(for: tool).run(signIn + words, in: folder) { data in arrived.with { $0.append(data) } }
                text = status == 0 ? "Done" : "Ended with code \(status)"
            } catch is CancellationError { text = "Stopped" } catch { text = error.localizedDescription }
            if let file { try? FileManager.default.removeItem(at: file) }
            showing.invalidate()
            showArrived()
            say(text)
            running = nil
            (run.title, run.keyEquivalent) = ("Run", "\r")
            help.isEnabled = true
        }
    }

    private func say(_ text: String) { (state.stringValue, state.toolTip) = (text, text) }
    private func showInstallation() { if running != nil, let share = model.installing[tool.package] ?? model.installing[.python] { say("Installing \(tool.name)… \(Int(share * 100)) %") } }

    private func showArrived() {
        let data = arrived.with { data in defer { data = Data() }; return data }
        if !data.isEmpty { append(data) }
    }

    private func append(_ data: Data) {
        guard let storage = output.textStorage, let clip = output.enclosingScrollView?.contentView else { return }
        let isAtEnd = clip.documentVisibleRect.maxY >= output.frame.height - 20, (drop, text) = printout.add(data)
        storage.beginEditing()
        storage.replaceCharacters(in: NSRange(location: storage.length - min(drop, storage.length), length: min(drop, storage.length)),
                                  with: NSAttributedString(string: text, attributes: [.font: output.font!, .foregroundColor: NSColor.textColor]))
        if storage.length > Self.mostText { storage.deleteCharacters(in: NSRange(location: 0, length: storage.length - Self.mostText)) }
        storage.endEditing()
        if isAtEnd { output.scrollToEndOfDocument(nil) }
    }

    // MARK: The end

    /// Ends whatever runs and waits until it has.
    func stop() async {
        running?.cancel()
        await running?.value
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard running != nil else { return true }
        NSAlert("Stop \(tool.name)?", "It is still running.", buttons: ["Stop", "Cancel"]).beginSheetModal(for: sender) { [weak self] in
            guard $0 == .alertFirstButtonReturn, let self else { return }
            Task { await self.stop(); self.close() }
        }
        return false
    }
}
