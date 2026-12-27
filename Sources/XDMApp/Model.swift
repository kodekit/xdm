import AppKit
import XDMCore

/// What the windows show, on the main thread. Tells them when something changed.
@MainActor
final class Model {
    static let shared = Model()

    nonisolated let manager = DownloadManager()
    private(set) var snapshot = DownloadManager.Snapshot()
    private(set) var settings = Settings.load()

    /// 0...1 while yt-dlp is being installed.
    private(set) var installing: Double?
    private(set) var isUpdatingTool = false
    private(set) var toolError: String?
    /// When the browser extension last asked for something.
    private(set) var lastCall: Date?

    private var observers: [() -> Void] = []
    private var saving: Task<Void, Never>?

    func start() {
        manager.observe { [weak self] snapshot in
            DispatchQueue.main.async {
                self?.snapshot = snapshot
                self?.tell()
            }
        }
    }

    func observe(_ body: @escaping () -> Void) { observers.append(body) }
    private func tell() { observers.forEach { $0() } }

    func change(_ body: (inout Settings) -> Void) {
        body(&settings)
        let new = settings, previous = saving
        saving = Task {
            await previous?.value
            await manager.update { $0 = new }
        }
        tell()
    }

    func finishSaving() async { await saving?.value }

    func browserCalled() {
        let isFirst = lastCall == nil
        lastCall = Date()
        if isFirst { tell() }
    }

    /// Installs yt-dlp if it is missing, and a newer version if that is wanted.
    func updateTool(force: Bool = false) {
        guard !isUpdatingTool else { return }
        isUpdatingTool = true
        toolError = nil
        let settings = settings, toolbox = Toolbox.shared
        Task {
            let watch = Task {
                while !Task.isCancelled {
                    if installing != toolbox.installing.values.first { installing = toolbox.installing.values.first; tell() }
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            do {
                if force || settings.updatesTools {
                    try await toolbox.update(.ytdlp, settings.ytdlpChannel, force: force)
                } else {
                    try await toolbox.install(.ytdlp, settings.ytdlpChannel)
                }
            } catch { toolError = error.localizedDescription }
            watch.cancel()
            await watch.value
            (installing, isUpdatingTool) = (nil, false)
            tell()
        }
    }
}
