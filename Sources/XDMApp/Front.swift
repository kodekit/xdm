import AppKit
import XDMCore

/// The program with the windows. It ends with the last of them, and with the program in the background.
@MainActor
final class Front: NSObject, NSApplicationDelegate {
    private let model = Model.shared
    private let list = ListController()
    private lazy var window = MainWindow(list: list)
    private lazy var commands = CommandWindow()
    private var hasCommands = false
    private var adding: AddWindow?, grabbing: GrabWindow?
    private var properties: [UUID: PropertiesWindow] = [:]
    private var shownActive = 0
    private var hasExplained = false
    private var isAsking = false
    /// Nothing is left to ask or to say.
    private var isEnding = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        (list.onAdd, list.onSetUpBrowser) = ({ [weak self] in self?.showAdding($0, $1) }, { [weak self] in self?.show(.settings(.browser)) })
        list.onProperties = { [weak self] in self?.showProperties($0, editsLink: $1) }
        NSApp.mainMenu = MainMenu.make(list, show: { [weak self] in self?.show($0) }, turn: { [weak self] page in
            guard let self else { return }
            present(window)
            window.show(page)
        }, toggle: { [weak self] in self?.window.toggle($0) }, search: { [weak self] in self?.window.focusSearch() }, batch: { [weak self] in self?.showAdding("", nil, isBatch: true) },
        grab: { [weak self] in self?.showGrabber() }, runCommand: { [weak self] in self?.showCommands() })
        window.onBatch = { [weak self] in self?.showAdding("", nil, isBatch: true) }
        window.onGrab = { [weak self] in self?.showGrabber() }
        window.onCommand = { [weak self] in self?.showCommands() }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: nil)
        model.observe { [weak self] in self?.modelChanged() }
        model.start(onShow: { [weak self] in self?.show($0) }, onEnd: { [weak self] in self?.end() })
    }

    // MARK: Windows

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        show(.list)
        return false
    }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func show(_ screen: Screen) {
        switch screen {
        case .list: present(window)
        case .add(let text): showAdding(text, nil)
        case .settings(let page):
            present(window)
            window.showSettings(page)
        case .quit: return isAsking ? NSApp.activate(ignoringOtherApps: true) : NSApp.leave() // leaving once more would close the question
        }
        if BrowserSetup.isInTemporaryPlace, !hasExplained { explainTemporaryPlace() }
    }

    private func showAdding(_ text: String, _ tool: Tool?, isBatch: Bool = false) {
        if let adding, adding.window?.isVisible == true, tool == nil, !isBatch { adding.append(text) } else {
            adding?.close()
            adding = AddWindow(text, tool: tool, isBatch: isBatch)
        }
        present(adding!)
    }

    private func showGrabber() {
        if grabbing?.window?.isVisible != true { grabbing = GrabWindow("") }
        present(grabbing!)
    }

    private func showProperties(_ items: [Item], editsLink: Bool) {
        for item in items.prefix(6) {
            let window = properties[item.id] ?? PropertiesWindow(item) { [weak self] in self?.properties[item.id] = nil }
            if properties.updateValue(window, forKey: item.id) == nil, let last = properties.values.filter({ $0 !== window }).compactMap(\.window).max(by: { $0.windowNumber < $1.windowNumber }) {
                window.window?.setFrameOrigin(NSPoint(x: last.frame.minX + 24, y: last.frame.minY - 24))
            }
            present(window)
            if editsLink { window.editLink() }
        }
    }

    private func showCommands() {
        hasCommands = true
        present(commands)
    }

    private func present(_ controller: NSWindowController) {
        if controller.window?.isMiniaturized == true { controller.window?.deminiaturize(nil) }
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }

    /// The window comes first and does not wait for this.
    private func explainTemporaryPlace() {
        hasExplained = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            guard let window = NSApp.keyWindow ?? window.window else { return }
            NSAlert("Please move XDM to the Applications folder",
                    "It is running from a disk image or another temporary place, where the browser would not find it. Quit XDM, drag it into Applications, and open it from there.",
                    buttons: ["Quit", "Continue Anyway"]).beginSheetModal(for: window) { if $0 == .alertFirstButtonReturn { NSApp.leave() } }
        }
    }

    /// Without windows only the menu bar item is left, and this program has nothing more to do.
    @objc private func windowClosed() {
        DispatchQueue.main.async { [self] in
            guard !NSApp.windows.contains(where: { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }) else { return }
            end()
        }
    }

    private func modelChanged() {
        let active = model.snapshot.items.filter(\.state.isActive).count
        guard active != shownActive else { return }
        shownActive = active
        NSApp.dockTile.badgeLabel = active > 0 ? "\(active)" : nil
    }

    // MARK: The end

    private func end() {
        guard !isEnding else { return }
        isEnding = true
        NSApp.leave()
    }

    private func agreesToQuit() -> Bool {
        guard !isAsking else { return false }
        isAsking = true
        defer { isAsking = false }
        let answer = NSAlert("Downloads are still running", "They will be paused. You can resume them the next time you open XDM.", buttons: ["Quit", "Cancel"]).runInFront()
        guard answer != .alertFirstButtonReturn else { return true }
        windowClosed() // the question may have been all there was to see
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Quitting means all of XDM. When the Mac shuts down, the other program hears about it as well.
        let quits = !isEnding && !NSApp.isEndedBySystem
        if quits, model.snapshot.items.contains(where: \.state.isActive), !agreesToQuit() { return .terminateCancel }
        isEnding = true
        NSApp.windows.forEach { $0.makeFirstResponder(nil) } // a setting that was just typed counts
        Task {
            if hasCommands { await commands.stop() }
            if quits { model.send(.quit) }
            model.flush()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
