import Foundation

// XDM is two programs in one app. The one in the background downloads, answers the browser and shows the menu bar item.
// It is small and always there. The other one shows the windows and ends with the last of them, which is the only way to
// give back all the memory that windows take. They talk over a pair of sockets that nobody else can reach, in the same
// frames as the browser.

/// What the window wants done.
public enum Order: Codable, Sendable {
    case add([Item], start: Bool)
    case convert([UUID], Conversion)
    case pause([UUID]), resume([UUID]), restart([UUID]), remove([UUID])
    case clearFinished
    /// Another name or folder for an unfinished download.
    case edit(UUID, name: String?, folder: URL?)
    case awaitLink(UUID)
    case assign([UUID], queue: UUID), prefer([UUID]), classify([UUID], Category?)
    case settings(Settings)
    case ask(Int, Question), cancel(Int)
    case quit
}

/// Something the background program has to find out, or do, before it can answer.
public enum Question: Codable, Sendable {
    case look(Lookup, options: String)
    case renew(UUID, URL, isConfirmed: Bool)
    /// Where the data of an unfinished download comes from.
    case sources(UUID)
    /// The files a page links to.
    case grab(URL)
    case install(Package), update(Package), uninstall(Package)
}

public enum Answer: Codable, Equatable, Sendable {
    case found(Found)
    case renewed(DownloadManager.Renewal)
    case sources([URL])
    case grabbed([Grabber.Link])
    case done
    case failed(XDMError.Kind, String)
}

/// What the window has to know.
public enum News: Codable, Sendable {
    /// Downloads that are new or have changed.
    case items([Item])
    /// All that are on the list, in their order.
    case order([UUID])
    case activities([UUID: Activity])
    case settings(Settings)
    /// Progress from 0 to 1. Empty when nothing is being installed.
    case installing([Package: Double])
    case answer(Int, Answer)
    /// The browser extension works.
    case browserCalled
    case show(Screen)
}

public enum Screen: Codable, Equatable, Sendable {
    public enum Page: String, Codable, Sendable { case general, downloads, tools, signIns, browser }
    case list
    /// The window for new links, with some text to start from.
    case add(String)
    case settings(Page)
    /// The question whether to quit although downloads are running.
    case quit
}

/// The window's copy of the list.
public struct Mirror: Sendable {
    public private(set) var snapshot = DownloadManager.Snapshot()
    private var places: [UUID: Int] = [:]
    /// Those whose place is not known yet.
    private var new: [UUID: Item] = [:]

    public init() {}

    /// Returns true if there is something new to see.
    public mutating func apply(_ news: News) -> Bool {
        switch news {
        case .items(let items):
            for item in items { if let place = places[item.id] { snapshot.items[place] = item } else { new[item.id] = item } }
            return true
        case .order(let ids):
            snapshot.items = ids.compactMap { id in places[id].map { snapshot.items[$0] } ?? new[id] }
            places = Dictionary(uniqueKeysWithValues: snapshot.items.enumerated().map { ($1.id, $0) })
            new = [:]
            return true
        case .activities(let activities):
            snapshot.activities = activities
            return true
        default: return false
        }
    }
}

/// The background program's end of the line. Sends what has changed since the last time, however long that was ago, so a
/// window that is slow to read never holds anything up.
public final class WindowHost: @unchecked Sendable {
    private let fd: Int32
    private let manager: DownloadManager
    /// Everything that is sent goes through here.
    private let queue = DispatchQueue(label: "com.kodekit.xdm.window")
    private var last = DownloadManager.Snapshot(), isFirst = true
    private var wasInstalling: [Package: Double] = [:]
    private var timer: DispatchSourceTimer?
    private let isOpen = Locked(true)
    private let isPending = Locked(false)
    private let questions = Locked<[Int: Task<Void, Never>]>([:])
    private let onSettings: @Sendable (Settings) -> Void, onQuit: @Sendable () -> Void, onEnd: @Sendable () -> Void

    /// - Parameters:
    ///   - fd: closed when the window has ended.
    ///   - onSettings: the manager knows them already when this is called.
    public init(_ fd: Int32, _ manager: DownloadManager, onSettings: @escaping @Sendable (Settings) -> Void = { _ in }, onQuit: @escaping @Sendable () -> Void = {},
                onEnd: @escaping @Sendable () -> Void = {}) {
        (self.fd, self.manager, self.onSettings, self.onQuit, self.onEnd) = (fd, manager, onSettings, onQuit, onEnd)
    }

    public func start() {
        signal(SIGPIPE, SIG_IGN)
        Task { [self] in send(.settings(await manager.settings)) }
        changed()
        queue.async { [self] in
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 0.5, leeway: .milliseconds(100))
            timer.setEventHandler { [weak self] in self?.tellAboutInstallations() }
            timer.resume()
            self.timer = timer
        }
        // Orders are carried out one after the other, so that a download is there before it is paused.
        let (orders, inbox) = AsyncStream.makeStream(of: Order.self)
        Task { [self] in for await order in orders { await carryOut(order) } }
        Thread.detachNewThread { [self] in
            while let data = Frame.read(from: fd) {
                pooled { if let order = try? JSONDecoder().decode(Order.self, from: data) { inbox.yield(order) } }
            }
            inbox.finish()
            questions.with { all in all.values.forEach { $0.cancel() }; all = [:] }
            queue.sync {
                timer?.cancel()
                timer = nil
                isOpen.with { $0 = false; close(fd) }
            }
            onEnd()
        }
    }

    /// The window then ends by itself.
    public func hangUp() { isOpen.with { if $0 { shutdown(fd, Int32(SHUT_RDWR)) } } }

    /// To be called whenever the manager says that something is new.
    public func changed() {
        guard isPending.with({ p in defer { p = true }; return !p }) else { return }
        queue.async { [self] in
            isPending.with { $0 = false }
            pooled { tellWhatChanged() }
        }
    }

    public func send(_ news: News) { queue.async { [self] in pooled { write(news) } } }

    private func write(_ news: News) { if isOpen.current, let data = try? JSONEncoder().encode(news) { Frame.write(data, to: fd) } }

    private func tellWhatChanged() {
        let now = manager.snapshot
        if isFirst || now.items != last.items {
            let places = Dictionary(uniqueKeysWithValues: last.items.enumerated().map { ($1.id, $0) })
            var some: [Item] = []
            func tell() { if !some.isEmpty { pooled { write(.items(some)) } }; some.removeAll(keepingCapacity: true) }
            for item in now.items where places[item.id].map({ last.items[$0] != item }) ?? true {
                some.append(item.withoutSecrets)
                if some.count == 50 { tell() }
            }
            tell()
            if isFirst || !now.items.lazy.map(\.id).elementsEqual(last.items.lazy.map(\.id)) { write(.order(now.items.map(\.id))) }
        }
        if now.activities != last.activities { write(.activities(now.activities)) }
        (last, isFirst) = (now, false)
    }

    private func tellAboutInstallations() {
        let now = manager.prober.toolbox.installing
        guard now != wasInstalling else { return }
        wasInstalling = now
        pooled { write(.installing(now)) }
    }

    private func carryOut(_ order: Order) async {
        switch order {
        case .add(let items, let start): for item in items { await manager.add(item, start: start) }
        case .convert(let ids, let format): await manager.convert(ids, to: format)
        case .pause(let ids): await manager.pause(ids)
        case .resume(let ids): await manager.resume(ids)
        // These wait until the engines have let go, which is no reason to keep the others waiting.
        case .restart(let ids): Task { for id in ids { await manager.restart(id) } }
        case .remove(let ids): Task { await manager.remove(ids) }
        case .clearFinished: await manager.clearFinished()
        case .edit(let id, let name, let folder): await manager.edit(id, name: name, folder: folder)
        case .awaitLink(let id): await manager.awaitLink(for: id)
        case .assign(let ids, let queue): await manager.assign(ids, to: queue)
        case .prefer(let ids): await manager.prefer(ids)
        case .classify(let ids, let kind): await manager.classify(ids, as: kind)
        case .settings(let new):
            await manager.update { $0 = new }
            onSettings(new)
        case .ask(let id, let question):
            let task = Task { [self] in
                let answer: Answer
                do { answer = try await find(question) } catch {
                    let error = HTTPDownload.describe(error)
                    answer = .failed(error.kind, error.message)
                }
                questions.with { $0[id] = nil }
                send(.answer(id, answer))
            }
            questions.with { $0[id] = task }
        case .cancel(let id): questions.with { $0.removeValue(forKey: id) }?.cancel()
        case .quit: onQuit()
        }
    }

    private func find(_ question: Question) async throws -> Answer {
        let toolbox = manager.prober.toolbox, channel = await manager.settings.ytdlpChannel
        switch question {
        case .look(let lookup, let options): return .found(try await manager.look(lookup, options: options))
        case .renew(let id, let url, let isConfirmed): return .renewed(try await manager.renew(id, with: url, isConfirmed: isConfirmed))
        case .sources(let id): return .sources(await manager.sources(of: id))
        case .grab(let url): return .grabbed(try await Grabber.links(on: url))
        case .install(let package): try await toolbox.install(package, channel)
        case .update(let package): try await toolbox.update(package, channel, force: true)
        case .uninstall(let package): try await toolbox.remove(package)
        }
        return .done
    }
}

/// The window's end of the line.
public final class WindowClient: @unchecked Sendable {
    private struct Waiting { var next = 1; var isOver = false; var answers: [Int: CheckedContinuation<Answer, Error>] = [:] }
    private let fd: Int32
    private let queue = DispatchQueue(label: "com.kodekit.xdm.background")
    private let waiting = Locked(Waiting())

    public init(_ fd: Int32) { self.fd = fd }

    /// - Parameter onEnd: the background program has ended.
    public func start(onNews: @escaping @Sendable (News) -> Void, onEnd: @escaping @Sendable () -> Void) {
        signal(SIGPIPE, SIG_IGN)
        Thread.detachNewThread { [self] in
            while let data = Frame.read(from: fd) {
                pooled {
                    guard let news = try? JSONDecoder().decode(News.self, from: data) else { return }
                    if case .answer(let id, let answer) = news { settle(id, .success(answer)) } else { onNews(news) }
                }
            }
            let left = waiting.with { w -> [Int] in w.isOver = true; return Array(w.answers.keys) }
            left.forEach { settle($0, .failure(CancellationError())) }
            onEnd()
        }
    }

    public func send(_ order: Order) { queue.async { [self] in pooled { if let data = try? JSONEncoder().encode(order) { Frame.write(data, to: fd) } } } }

    /// Waits until everything has been handed over.
    public func flush() { queue.sync {} }

    private func settle(_ id: Int, _ result: Result<Answer, Error>) { waiting.with { $0.answers.removeValue(forKey: id) }?.resume(with: result) }

    /// Throws what went wrong at the other end as well.
    @discardableResult
    public func ask(_ question: Question) async throws -> Answer {
        let id = waiting.with { w -> Int in w.next += 1; return w.next }
        let answer = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (caller: CheckedContinuation<Answer, Error>) in
                let isOver = waiting.with { w -> Bool in if !w.isOver { w.answers[id] = caller }; return w.isOver }
                if isOver || Task.isCancelled { return isOver ? caller.resume(throwing: CancellationError()) : settle(id, .failure(CancellationError())) }
                send(.ask(id, question))
            }
        } onCancel: {
            send(.cancel(id))
            settle(id, .failure(CancellationError()))
        }
        if case .failed(let kind, let message) = answer { throw XDMError(kind, message) }
        return answer
    }
}

extension Item {
    /// The window shows none of these.
    fileprivate var withoutSecrets: Item {
        var item = self
        (item.context, item.token) = (HTTPContext(), nil)
        return item
    }
}
