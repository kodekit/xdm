import AppKit
import Network
import XDMCore

@main @MainActor
enum Main {
    private static let delegate = AppDelegate()
    static func main() {
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }
}

/// Ties the parts together: the list, the windows, the menu bar item and the door for the browser.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = Model.shared
    private let list = ListController()
    private lazy var window = MainWindow(list: list)
    private lazy var settings = SettingsWindow()
    private var adding: AddWindow?
    private var status: StatusMenu?
    private var server: BridgeServer?
    private let notifier = Notifier()
    private let network = NWPathMonitor()
    private var lostByNetwork: Set<UUID> = []
    private var awake: NSObjectProtocol?
    private var shownActive = 0
    private let launched = Date()
    /// Started by the browser or at login: only the menu bar item appears.
    private var startsHidden = CommandLine.arguments.contains("--background")

    // MARK: Start

    func applicationWillFinishLaunching(_ notification: Notification) {
        if startsHidden { NSApp.setActivationPolicy(.accessory) }
        list.onAdd = { [weak self] in self?.showAdd($0) }
        list.onSetUpBrowser = { [weak self] in self?.showBrowserSetup() }
        NSApp.mainMenu = MainMenu.make(list, showSettings: { [weak self] in self?.showSettings() }, setUpBrowser: { [weak self] in self?.showBrowserSetup() },
                                       showWindow: { [weak self] in self?.showWindow() })
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            startsHidden = true
            NSApp.setActivationPolicy(.accessory)
        }
        openDoor()
        status = StatusMenu(list, showWindow: { [weak self] in self?.showWindow() }, add: { [weak self] in self?.showAdd("") }, showSettings: { [weak self] in self?.showSettings() })
        model.observe { [weak self] in self?.modelChanged() }
        model.manager.whenFinished { [weak self] item in DispatchQueue.main.async { self?.finished(item) } }
        model.start()
        network.pathUpdateHandler = { [weak self] path in DispatchQueue.main.async { self?.networkChanged(isUp: path.status == .satisfied) } }
        network.start(queue: .main)
        NotificationCenter.default.addObserver(self, selector: #selector(windowClosed), name: NSWindow.willCloseNotification, object: nil)
        if !startsHidden { showWindow() }

        if BrowserSetup.isInTemporaryPlace { explainTemporaryPlace() } else { BrowserSetup.prepare() }
        model.updateTool()
        let daily = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { _ in DispatchQueue.main.async { Model.shared.updateTool() } }
        daily.tolerance = 1800
    }

    /// Lets the browser extension and the command line in.
    private func openDoor() {
        let manager = model.manager
        let server = BridgeServer { [weak self] request in
            let work = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Answering the browser")
            defer { ProcessInfo.processInfo.endActivity(work) }
            // Without waiting for it: a busy interface must not hold up the browser.
            DispatchQueue.main.async { [weak self] in self?.asked(request) }
            return await manager.answer(request)
        }
        do {
            try server.start()
            self.server = server
        } catch {
            // Another copy of XDM is running. It is the one to use.
            if let other = try? BridgeClient() {
                if !startsHidden { _ = try? other.send(BridgeRequest(.show)) }
                exit(0)
            }
            tell("The browser cannot reach XDM", error.localizedDescription)
        }
    }

    private func asked(_ request: BridgeRequest) {
        if request.type == .show { showWindow() }
        if request.type == .hello || request.headers != nil { model.browserCalled() }
    }

    private func explainTemporaryPlace() {
        tell("Please move XDM to the Applications folder",
             "It is running from a disk image or another temporary place, where the browser would not find it. Quit XDM, drag it into Applications, and open it from there.",
             buttons: ["Quit", "Continue Anyway"]) { NSApp.terminate(nil) }
    }

    /// A message for the start. The window comes first and does not wait for it.
    private func tell(_ title: String, _ text: String, buttons: [String] = [], onFirst: @escaping () -> Void = {}) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [self] in
            showWindow()
            NSAlert(title, text, buttons: buttons).beginSheetModal(for: window.window!) { if $0 == .alertFirstButtonReturn { onFirst() } }
        }
    }

    // MARK: Windows

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // A browser that starts while XDM is still starting asks for it once more. That is no reason for a window.
        if startsHidden, Date().timeIntervalSince(launched) < 3, !NSApp.isActive { return false }
        // macOS also asks for XDM after a click on a notification. If the Finder shows the file, a window would only cover it.
        if Date().timeIntervalSince(notifier.clicked) < 2 { return false }
        showWindow()
        return false
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func present(_ controller: NSWindowController) {
        NSApp.setActivationPolicy(.regular)
        controller.showWindow(nil)
        controller.window?.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
    }
    private func showWindow() {
        if window.window?.isMiniaturized == true { window.window?.deminiaturize(nil) }
        present(window)
    }
    private func showSettings() { present(settings) }
    private func showBrowserSetup() {
        settings.select(.browser)
        present(settings)
    }
    private func showAdd(_ text: String) {
        if let adding, adding.window?.isVisible == true { adding.append(text) } else { adding = AddWindow(text) }
        present(adding!)
    }

    /// Without windows XDM lives in the menu bar and leaves the Dock.
    @objc private func windowClosed() {
        DispatchQueue.main.async {
            guard !NSApp.windows.contains(where: { $0.styleMask.contains(.titled) && ($0.isVisible || $0.isMiniaturized) }) else { return }
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: While downloads run

    private func modelChanged() {
        let active = model.snapshot.items.filter(\.state.isActive).count
        guard active != shownActive else { return }
        shownActive = active
        NSApp.dockTile.badgeLabel = active > 0 ? "\(active)" : nil
        if active > 0, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading") // the Mac stays awake
        } else if active == 0, let activity = awake {
            ProcessInfo.processInfo.endActivity(activity)
            awake = nil
        }
    }

    private func finished(_ item: Item) {
        if item.state == .failed, item.errorKind == .network { lostByNetwork.insert(item.id) }
        if model.settings.showsNotifications { notifier.tell(about: item) }
    }

    private func networkChanged(isUp: Bool) {
        guard isUp, !lostByNetwork.isEmpty else { return }
        let ids = Array(lostByNetwork)
        lostByNetwork = []
        Task { await model.manager.resume(ids) }
    }

    // MARK: Quitting

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let reason = NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue ?? 0
        if reason == 0, model.snapshot.items.contains(where: \.state.isActive) { // not when the Mac shuts down
            NSApp.activate(ignoringOtherApps: true)
            let question = NSAlert("Downloads are still running", "They will be paused. You can resume them the next time you open XDM.", buttons: ["Quit", "Cancel"])
            if question.runModal() != .alertFirstButtonReturn { return .terminateCancel }
        }
        server?.stop()
        NSApp.windows.forEach { $0.makeFirstResponder(nil) } // a setting that was just typed counts
        Task {
            await model.finishSaving()
            await model.manager.shutDown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
