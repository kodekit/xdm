import AppKit
import XDMCore

/// What the windows show, on the main thread. Tells them when something changed, and passes on what they want done.
@MainActor
final class Model {
    static let shared = Model()

    private let line = WindowClient(WindowProcess.line)
    private var mirror = Mirror()
    var snapshot: DownloadManager.Snapshot { mirror.snapshot }
    private(set) var settings = Settings.load()
    /// Progress from 0 to 1.
    private(set) var installing: [Package: Double] = [:]
    /// What is being installed, updated or removed because someone asked for it here.
    private(set) var busy: Set<Package> = []
    private(set) var problems: [Package: String] = [:]
    private(set) var isBrowserConnected = false

    private var observers: [() -> Void] = []
    private var isTelling = false

    func start(onShow: @escaping @MainActor @Sendable (Screen) -> Void, onEnd: @escaping @MainActor @Sendable () -> Void) {
        line.start { news in DispatchQueue.main.async { if case .show(let screen) = news { onShow(screen) } else { self.take(news) } } } onEnd: { DispatchQueue.main.async { onEnd() } }
    }

    private func take(_ news: News) {
        switch news {
        case .settings(let new): settings = new
        case .installing(let new): installing = new
        case .browserCalled: isBrowserConnected = true
        default: if !mirror.apply(news) { return }
        }
        tell()
    }

    func observe(_ body: @escaping () -> Void) { observers.append(body) }
    /// News often comes in groups. The windows look once for all of it.
    private func tell() {
        guard !isTelling else { return }
        isTelling = true
        DispatchQueue.main.async { [self] in
            isTelling = false
            observers.forEach { $0() }
        }
    }

    func item(_ id: UUID) -> Item? { snapshot.items.first { $0.id == id } }

    func send(_ order: Order) { line.send(order) }
    @discardableResult
    func ask(_ question: Question) async throws -> Answer { try await line.ask(question) }
    /// Waits until everything has been handed over.
    func flush() { line.flush() }

    func change(_ body: (inout Settings) -> Void) {
        body(&settings)
        send(.settings(settings))
        tell()
    }

    /// Installs, updates or removes `package`.
    func tend(to package: Package, _ question: Question) {
        guard busy.insert(package).inserted else { return }
        problems[package] = nil
        tell()
        Task {
            do { try await ask(question) } catch { problems[package] = error.localizedDescription }
            busy.remove(package)
            tell()
        }
    }
}
