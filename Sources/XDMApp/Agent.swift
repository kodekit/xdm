import AppKit
import Network
import XDMCore

/// The program in the background: downloads, answers the browser and the command line, and shows the menu bar item.
/// It has no windows, which would take several times the memory of everything else together.
@MainActor
final class Agent: NSObject, NSApplicationDelegate {
    private let manager = DownloadManager()
    private var settings = Settings.load()
    private var status: StatusMenu?
    private var server: BridgeServer?
    private var window: WindowProcess?
    private let notifier = Notifier()
    private let network = NWPathMonitor()
    private var lostByNetwork: Set<UUID> = []
    private var awake: NSObjectProtocol?
    private let launched = Date()
    /// Started by the browser or at login: only the menu bar item appears.
    private var startsHidden = CommandLine.arguments.contains("--background")
    private var isBrowserConnected = false
    private var isQuitConfirmed = false

    // MARK: Start

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let event = NSAppleEventManager.shared().currentAppleEvent, event.eventID == AEEventID(kAEOpenApplication),
           event.paramDescriptor(forKeyword: AEKeyword(keyAEPropData))?.enumCodeValue == OSType(keyAELaunchedAsLogInItem) {
            startsHidden = true
        }
        openDoor()
        status = StatusMenu(snapshot: { [manager] in manager.snapshot }, show: { [weak self] in self?.show($0) }, order: { [manager] body in Task { await body(manager) } })
        manager.observe { [weak self] _ in DispatchQueue.main.async { self?.listChanged() } }
        manager.whenFinished { [weak self] item in DispatchQueue.main.async { self?.finished(item) } }
        network.pathUpdateHandler = { [weak self] path in DispatchQueue.main.async { self?.networkChanged(isUp: path.status == .satisfied) } }
        network.start(queue: .main)
        if !startsHidden { show(.list) }

        if !BrowserSetup.isInTemporaryPlace { BrowserSetup.prepare() }
        updateTools()
        let daily = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in DispatchQueue.main.async { self?.updateTools() } }
        daily.tolerance = 1800
    }

    /// Lets the browser extension and the command line in.
    private func openDoor() {
        let manager = manager
        let server = BridgeServer { [weak self] request, send in
            let work = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Answering the browser")
            defer { ProcessInfo.processInfo.endActivity(work) }
            DispatchQueue.main.async { [weak self] in self?.asked(request) }
            return await manager.answer(request, send)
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
            DispatchQueue.main.async { NSAlert("The browser cannot reach XDM", error.localizedDescription).runInFront() }
        }
    }

    private func asked(_ request: BridgeRequest) {
        if request.type == .show { show(.list) }
        guard !isBrowserConnected, request.type == .hello || request.headers != nil else { return }
        isBrowserConnected = true
        window?.host.send(.browserCalled)
    }

    /// yt-dlp is always there. gallery-dl comes when it is needed, and everything that is there stays current.
    private func updateTools() {
        let settings = settings, toolbox = Toolbox.shared
        Task {
            await toolbox.removeRetired()
            try? await toolbox.install(.ytdlp, settings.ytdlpChannel)
            if settings.updatesTools { await toolbox.updateAll(settings.ytdlpChannel) }
            releaseFreeMemory()
        }
    }

    // MARK: The window

    private func show(_ screen: Screen) {
        if let window { return window.show(screen) }
        do {
            window = try WindowProcess(manager, onSettings: { [weak self] settings in DispatchQueue.main.async { self?.settings = settings } },
                                       onQuit: { [weak self] in DispatchQueue.main.async { self?.quit() } }, onEnd: { [weak self] in DispatchQueue.main.async { self?.windowEnded() } })
            if isBrowserConnected { window?.host.send(.browserCalled) }
            window?.show(screen)
        } catch { NSAlert("XDM could not open its window", error.localizedDescription).runInFront() }
    }

    private func windowEnded() {
        window?.bury()
        window = nil
        releaseFreeMemory()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // A browser that starts while XDM is still starting asks for it once more. That is no reason for a window.
        if startsHidden, Date().timeIntervalSince(launched) < 3 { return false }
        // macOS also asks for XDM after a click on a notification. If the Finder shows the file, a window would only cover it.
        if Date().timeIntervalSince(notifier.clicked) < 2 { return false }
        show(.list)
        return false
    }

    // MARK: While downloads run

    private func listChanged() {
        window?.host.changed()
        let isBusy = manager.snapshot.items.contains(where: \.state.isActive)
        status?.mark(isBusy: isBusy)
        if isBusy, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading") // the Mac stays awake
        } else if !isBusy, let activity = awake {
            ProcessInfo.processInfo.endActivity(activity)
            awake = nil
            releaseFreeMemory()
        }
    }

    private func finished(_ item: Item) {
        if item.state == .failed, item.errorKind == .network { lostByNetwork.insert(item.id) }
        if settings.showsNotifications, window?.isInFront != true { notifier.tell(about: item) }
    }

    private func networkChanged(isUp: Bool) {
        guard isUp, !lostByNetwork.isEmpty else { return }
        let ids = Array(lostByNetwork)
        lostByNetwork = []
        Task { [manager] in await manager.resume(ids, isUrgent: false) }
    }

    // MARK: Quitting

    /// The window has asked already, if there was something to ask.
    private func quit() {
        isQuitConfirmed = true
        NSApp.leave()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !isQuitConfirmed, !NSApp.isEndedBySystem, manager.snapshot.items.contains(where: \.state.isActive) {
            show(.quit) // macOS would not give the keyboard to a question of this program, which is never in front
            return .terminateCancel
        }
        server?.stop()
        window?.host.hangUp()
        Task { [manager] in
            await manager.shutDown()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

extension NSApplication {
    /// The Mac shuts down or the user logs out, which is no time for questions.
    var isEndedBySystem: Bool { NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue ?? 0 != 0 }
}

/// The program with the windows, as the one in the background sees it.
@MainActor
final class WindowProcess {
    nonisolated static let flag = "--window"
    /// Where the window finds its end of the line.
    nonisolated static let line: Int32 = 3
    let host: WindowHost
    private var pid: pid_t = 0

    init(_ manager: DownloadManager, onSettings: @escaping @Sendable (Settings) -> Void, onQuit: @escaping @Sendable () -> Void, onEnd: @escaping @Sendable () -> Void) throws {
        var ends: [Int32] = [-1, -1]
        guard let program = Bundle.main.executablePath, socketpair(AF_UNIX, SOCK_STREAM, 0, &ends) == 0 else { throw XDMError(.invalid, "Too many files are open.") }
        ends.forEach { _ = fcntl($0, F_SETFD, FD_CLOEXEC) }
        host = WindowHost(ends[0], manager, onSettings: onSettings, onQuit: onQuit, onEnd: onEnd)
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes); close(ends[1]) }
        for standard in Int32(0)...2 { posix_spawn_file_actions_addinherit_np(&actions, standard) }
        posix_spawn_file_actions_adddup2(&actions, ends[1], Self.line)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
        let arguments: [UnsafeMutablePointer<CChar>?] = [strdup(program), strdup(Self.flag), nil]
        defer { arguments.forEach { free($0) } }
        let failure = posix_spawn(&pid, program, &actions, &attributes, arguments, environ)
        guard failure == 0 else { close(ends[0]); throw XDMError(.invalid, String(cString: strerror(failure))) }
        host.start()
    }

    func show(_ screen: Screen) {
        host.send(.show(screen))
        NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
    }

    var isInFront: Bool { NSWorkspace.shared.frontmostApplication?.processIdentifier == pid }

    /// Takes note of its end, so that nothing of it remains.
    func bury() {
        let pid = pid
        DispatchQueue.global().async { waitpid(pid, nil, 0) }
    }
}
