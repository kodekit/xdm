import Foundation

/// Owns the download list: runs the queue, remembers it across restarts and tells the interface what changed.
public actor DownloadManager {
    public struct Snapshot: Sendable {
        public var items: [Item] = []
        public var activities: [UUID: Activity] = [:]
        public var speed: Double { activities.values.reduce(0) { $0 + $1.speed } }
        public init(items: [Item] = [], activities: [UUID: Activity] = [:]) { (self.items, self.activities) = (items, activities) }
    }

    private struct Running {
        let transfer: Transfer
        var task: Task<Void, Never>?
        var samples: [(time: Date, bytes: Int64)] = []
        /// When a conversion began.
        var started: Date?
    }

    public nonisolated let prober: Prober
    private let limiter: RateLimiter
    private let store: URL
    private var items: [Item] = []
    private var running: [UUID: Running] = [:]
    private var activities: [UUID: Activity] = [:]
    private var ticker: Task<Void, Never>?
    private var pendingSave: Task<Void, Never>?
    private var isShuttingDown = false
    /// Clears away what crashes left behind. Runs once, at the start.
    nonisolated let tidying: Task<Void, Never>?
    public private(set) var settings: Settings

    private let latest = Locked(Snapshot())
    /// Called on every change, at most a few times a second while downloads run and not at all otherwise.
    private let onChange = Locked<(@Sendable (Snapshot) -> Void)?>(nil)
    private let onFinish = Locked<(@Sendable (Item) -> Void)?>(nil)

    public init(settings: Settings = .load(), store: URL = Paths.store, prober: Prober = Prober()) {
        self.settings = settings
        self.store = store
        self.prober = prober
        limiter = RateLimiter(bytesPerSecond: settings.speedLimit)
        var list: [Item] = []
        if let data = try? Data(contentsOf: store) {
            if let saved = try? JSONDecoder().decode([Item].self, from: data) {
                list = saved
                // Whatever was running when the app went away waits for the user, like a pause.
                for i in list.indices where list[i].state.isActive || list[i].state == .queued { list[i].state = .paused }
            } else {
                // Never overwrite a list that could not be read.
                try? FileManager.default.moveItem(at: store, to: store.appendingPathExtension("damaged-\(Int(Date().timeIntervalSince1970))"))
            }
        }
        tidying = store == Paths.store ? Task.detached(priority: .utility) { [list] in Self.removeStrays(besides: list) } : nil
        items = list
        latest.with { $0 = Snapshot(items: list) }
    }

    /// Partial files of downloads that are not on the list, left behind by a crash. The command line keeps its own here
    /// as well, so only what has not been touched for a week goes.
    private static func removeStrays(besides list: [Item]) {
        let files = FileManager.default, known = Set(list.map(\.id.uuidString))
        for name in (try? files.contentsOfDirectory(atPath: Paths.parts.path)) ?? [] where !known.contains(name) {
            let folder = Paths.parts.appendingPathComponent(name)
            guard let touched = (try? files.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date, touched < Date().addingTimeInterval(-7 * 86_400) else { continue }
            try? files.removeItem(at: folder)
        }
    }

    public nonisolated var snapshot: Snapshot { latest.current }
    public nonisolated func observe(_ body: @escaping @Sendable (Snapshot) -> Void) {
        onChange.with { $0 = body }
        body(latest.current)
    }
    /// Called when a download completes or fails.
    public nonisolated func whenFinished(_ body: @escaping @Sendable (Item) -> Void) { onFinish.with { $0 = body } }

    /// What a link offers, for choosing before anything is added to the list.
    public func look(_ lookup: Lookup, options line: String = "") async throws -> Found {
        try await prober.look(lookup, options: settings.probing(lookup.tool, line))
    }

    // MARK: Commands

    /// Makes other kinds of files out of finished downloads.
    public func convert(_ ids: [UUID], to format: Conversion) {
        for item in items.reversed() where ids.contains(item.id) && item.isConvertible { add(Item(converting: item.file!, to: format, page: item.site)) }
    }

    @discardableResult
    public func add(_ item: Item, start: Bool = true) -> UUID {
        var item = item
        item.state = start ? .queued : .paused
        items.insert(item, at: 0)
        changed()
        startNext()
        return item.id
    }

    public func pause(_ ids: [UUID]) {
        for id in ids {
            guard let i = index(id), items[i].state != .completed, items[i].state != .failed else { continue }
            if let run = running[id], items[i].isLive, items[i].state == .downloading {
                // A broadcast does not wait. Pausing ends the recording and keeps what there is.
                run.transfer.stopRecording()
                continue
            }
            items[i].state = .paused
            running[id]?.task?.cancel()
        }
        changed()
        startNext()
    }

    public func resume(_ ids: [UUID]) {
        for id in ids {
            guard let i = index(id), [.paused, .failed].contains(items[i].state) else { continue }
            items[i].state = .queued
            items[i].error = nil
            items[i].errorKind = nil
        }
        changed()
        startNext()
    }

    /// - Parameter deletingFiles: also deletes finished files.
    public func remove(_ ids: [UUID], deletingFiles: Bool = false) async {
        let removed = items.filter { ids.contains($0.id) }, tasks = ids.compactMap { running[$0]?.task }
        items.removeAll { ids.contains($0.id) }
        changed()
        tasks.forEach { $0.cancel() }
        for task in tasks { await task.value } // the engines must let go of the parts first
        for item in removed {
            try? FileManager.default.removeItem(at: Transfer.workFolder(for: item))
            if deletingFiles, let file = item.file { try? FileManager.default.removeItem(at: file) }
        }
        startNext()
    }

    public func clearFinished() {
        items.removeAll { $0.state == .completed }
        changed()
    }

    // MARK: New links

    /// Where a new link for an unfinished download leads.
    public enum Renewal: Codable, Equatable, Sendable {
        /// To the same file, or to a page or stream, whose parts are compared on the way.
        case same
        /// To a file as long as the old one, which the server says is another version of it.
        case version
        /// To something else. Nothing of what is here fits it.
        case other(name: String, bytes: Int64?)
    }

    /// Gives an unfinished download a new link and goes on with it.
    /// - Parameter isConfirmed: do it even if the link leads to another file. What has arrived is then only kept if it can be of use.
    ///   Without it nothing changes in that case, so that the user can be asked.
    public func renew(_ id: UUID, with url: URL, isConfirmed: Bool = false) async throws -> Renewal {
        let gone = XDMError(.invalid, "This download is not waiting for a link any more.")
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw XDMError(.unsupported, "This is not a web address.") }
        guard let item = items.first(where: { $0.id == id }), item.state.isUnfinished else { throw gone }
        if case .conversion = item.source { throw gone }
        var renewal = Renewal.same, info: HTTPDownload.Info?
        let part = Transfer.part(in: Transfer.workFolder(for: item))
        if item.source == .file {
            info = try await Prober.file(at: Lookup(url: url, context: item.context, page: item.page))
            guard let info else { throw XDMError(.unsupported, "This link leads to a web page, not to a file.") }
            if let begun = HTTPDownload.begun(part) { renewal = Self.compare(info, with: begun) }
        }
        if renewal != .same, !isConfirmed { return renewal }
        running[id]?.task?.cancel()
        await running[id]?.task?.value
        guard let i = index(id), items[i].state.isUnfinished else { throw gone }
        switch renewal {
        case .same: break
        case .version: try info.map { try HTTPDownload.accept($0, for: part) }
        case .other:
            try? FileManager.default.removeItem(at: part.deletingLastPathComponent())
            (items[i].received, items[i].total) = (0, info?.total)
        }
        go(on: i, with: url, items[i].context)
        return renewal
    }

    private static func compare(_ new: HTTPDownload.Info, with begun: HTTPDownload.Info) -> Renewal {
        guard new.resumable, new.total == begun.total else { return .other(name: new.filename, bytes: new.total) }
        return begun.isSameVersion(etag: new.etag, lastModified: new.lastModified) ? .same : .version
    }

    private func go(on i: Int, with url: URL, _ context: HTTPContext) {
        (items[i].url, items[i].context, items[i].token, items[i].awaitsLink) = (url, context, nil, nil)
        if !items[i].state.isActive, items[i].state != .queued { items[i].state = .paused }
        resume([items[i].id])
    }

    /// The user is about to get a new link from the page it came from. What starts there next continues this download.
    public func awaitLink(for id: UUID) {
        guard let i = index(id), items[i].state.isUnfinished else { return }
        items[i].awaitsLink = Date()
        changed()
    }

    /// Adds what the browser hands over. If the same thing is here already and unfinished, that goes on with the new link instead.
    /// - Parameter info: what the server says, for plain files.
    func take(_ new: Item, _ info: HTTPDownload.Info?) -> (id: UUID, isResumed: Bool?) {
        let before = items.firstIndex { old in
            guard [.paused, .failed].contains(old.state) else { return false }
            let isAwaited = old.awaitsLink.map { $0 > Date().addingTimeInterval(-3600) } == true && old.page != nil && old.page?.host == new.page?.host
            if old.source == .file, new.source == .file, let info, let begun = HTTPDownload.begun(Transfer.part(in: Transfer.workFolder(for: old))) {
                return begun.total != nil && Self.compare(info, with: begun) == .same && (isAwaited || begun.filename == info.filename)
            }
            guard case .media(let had) = old.source, case .media(let want) = new.source, had.kind == want.kind, old.tool == new.tool, old.playlistIndex == new.playlistIndex else { return false }
            // The address of a stream holds a key that changes every time. Its path stays.
            return had == want && (old.url == new.url || old.isStream == true && old.page == new.page && old.url.path == new.url.path) || isAwaited && old.page == new.page
        }
        guard let before else { return (add(new), nil) }
        go(on: before, with: new.url, new.context)
        items[before].token = new.token
        return (items[before].id, true)
    }

    /// Gives an unfinished download another name or folder. What has arrived stays where it is until the end.
    public func edit(_ id: UUID, name: String?, folder: URL?) {
        guard let i = index(id), items[i].state.isUnfinished else { return }
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { items[i].name = Filename.sanitize(name) }
        if let folder, folder != items[i].folder {
            let parts = Transfer.workFolder(for: items[i])
            if FileManager.default.fileExists(atPath: parts.path) { items[i].parts = parts }
            items[i].folder = folder
        }
        running[id]?.transfer.change(name: items[i].name, folder: items[i].folder)
        changed()
    }

    /// The addresses an unfinished download gets its data from.
    public func sources(of id: UUID) async -> [URL] {
        guard let item = items.first(where: { $0.id == id }), item.state.isUnfinished else { return [] }
        guard item.source != .file else { return [item.url] }
        guard let token = item.token, let quality = item.quality, let details = await prober.details(token) else { return [] }
        return details.picker.formats(for: quality).map(\.url)
    }

    /// Downloads a finished or failed item again from the beginning.
    public func restart(_ id: UUID) async {
        guard let i = index(id), !items[i].state.isActive else { return }
        try? FileManager.default.removeItem(at: Transfer.workFolder(for: items[i]))
        (items[i].received, items[i].total, items[i].file, items[i].token, items[i].note, items[i].finished, items[i].parts) = (0, nil, nil, nil, nil, nil, nil)
        items[i].state = .paused
        resume([id])
    }

    public func update(_ change: @Sendable (inout Settings) -> Void) {
        change(&settings)
        limiter.bytesPerSecond = settings.speedLimit
        try? settings.save()
        startNext()
    }

    /// Stops everything and saves. Unfinished downloads can be resumed the next time.
    public func shutDown() async {
        isShuttingDown = true
        let tasks = running.compactMap(\.value.task)
        tasks.forEach { $0.cancel() }
        for task in tasks { await task.value }
        await prober.stop()
        pendingSave?.cancel()
        save()
    }

    // MARK: Queue

    private func index(_ id: UUID) -> Int? { items.firstIndex { $0.id == id } }

    private func startNext() {
        guard !isShuttingDown else { return }
        // Oldest first. The list itself shows the newest at the top.
        for item in items.reversed() where item.state == .queued && running[item.id] == nil {
            guard running.count < settings.maximumActive else { break }
            start(item)
        }
        if !running.isEmpty, ticker == nil { ticker = Task { await tick() } }
    }

    private func start(_ item: Item) {
        guard let i = index(item.id) else { return }
        if case .conversion = item.source { items[i].state = .finishing } else { items[i].state = item.source == .file ? .downloading : .looking }
        let transfer = Transfer(items[i], settings: settings, prober: prober, limiter: limiter) { [weak self] event in await self?.handle(event, item.id) }
        running[item.id] = Running(transfer: transfer, started: items[i].state == .finishing ? Date() : nil)
        running[item.id]?.task = Task { [weak self] in
            let result: Result<Transfer.Outcome, Error>
            do { result = .success(try await transfer.run()) } catch { result = .failure(error) }
            await self?.ended(item.id, result)
        }
        changed()
    }

    private func handle(_ event: Transfer.Event, _ id: UUID) {
        guard let i = index(id), items[i].state.isActive else { return }
        switch event {
        case .looking: items[i].state = .looking
        case .downloading: items[i].state = .downloading
        case .finishing: items[i].state = .finishing
        case .recognised(let source): items[i].source = source
        case .resolved(let info, let quality):
            items[i].title = info.title
            items[i].quality = quality
            items[i].thumbnail = items[i].thumbnail ?? info.thumbnail
            items[i].isLive = info.isLive
            items[i].token = info.token
            if items[i].total == nil { items[i].total = quality.bytes }
        case .described(let info):
            items[i].title = info.filename
            items[i].total = info.total
            items[i].resumable = info.resumable
        }
        changed()
    }

    private func ended(_ id: UUID, _ result: Result<Transfer.Outcome, Error>) {
        let last = running[id]?.transfer.activity
        running[id] = nil
        activities[id] = nil
        defer { changed(); startNext() }
        guard let i = index(id) else { return } // removed meanwhile
        if let last, last.received > 0 { items[i].received = last.received; items[i].total = last.total ?? items[i].total }
        var result = result
        if case .success(.several) = result, items[i].depth ?? 0 >= 3 {
            result = .failure(XDMError(.unsupported, "This page only leads to more lists. Please open one of the videos."))
        }
        switch result {
        case .success(.finished(let file, let note)):
            items[i].state = .completed
            items[i].file = file
            let hint = items[i].quality?.codecOfOtherPlayers.map { "\($0) plays in VLC, IINA and Chrome, but not in QuickTime Player." }
            items[i].note = note != nil || hint != nil ? [note, hint].compactMap { $0 }.joined(separator: " ") : nil
            items[i].finished = Date()
            (items[i].context, items[i].awaitsLink, items[i].parts) = (HTTPContext(), nil, nil) // no reason to keep cookies any longer
            if Prober.isInlinePlaylist(items[i].url), let page = items[i].page { items[i].url = page }
            items[i].token = nil
            let size = Errand.isFolder(file) ? Errand.size(of: file) : ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.int64Value
            items[i].total = size ?? items[i].total
            items[i].received = items[i].total ?? 0
            onFinish.current?(items[i])
        case .success(.several(let info)):
            let parent = items.remove(at: i)
            let folder = parent.folder.appendingPathComponent(Filename.sanitize(info.title), isDirectory: true)
            let sameTitle = Dictionary(grouping: info.entries, by: \.title).filter { $0.value.count > 1 }
            for (n, entry) in info.entries.enumerated().reversed() {
                var child = Item(url: entry.url, source: parent.source, title: entry.title, folder: folder, context: parent.context)
                // All videos of a post have its title. Numbers keep them in order.
                if sameTitle[entry.title] != nil { child.name = Filename.sanitize(entry.title, limit: 180) + " \(n + 1)" }
                (child.page, child.playlistIndex, child.thumbnail) = (parent.page ?? info.url, entry.index, entry.thumbnail)
                (child.tool, child.options) = (parent.tool, parent.options)
                child.depth = (parent.depth ?? 0) + 1
                child.state = .queued
                items.insert(child, at: min(i, items.count))
            }
        case .failure(is CancellationError):
            if items[i].state.isActive { items[i].state = .paused }
        case .failure(let error):
            items[i].state = .failed
            items[i].error = error.localizedDescription
            items[i].errorKind = (error as? XDMError)?.kind
            onFinish.current?(items[i])
        }
    }

    // MARK: Progress

    private func tick() async {
        while !running.isEmpty {
            let now = Date()
            for id in running.keys {
                guard var run = running[id] else { continue }
                var activity = run.transfer.activity
                run.samples.append((now, activity.received))
                run.samples.removeAll { now.timeIntervalSince($0.time) > 4 }
                // Speed over the last seconds, which is steady enough to read.
                if let first = run.samples.first, now.timeIntervalSince(first.time) > 0.3 {
                    activity.speed = max(0, Double(activity.received - first.bytes) / now.timeIntervalSince(first.time))
                }
                if let total = activity.total, activity.speed > 0 { activity.secondsLeft = Double(max(0, total - activity.received)) / activity.speed }
                if let done = activity.finishing, done > 0.01, activity.received == 0, let start = run.started { activity.secondsLeft = now.timeIntervalSince(start) * (1 - done) / done }
                running[id] = run
                activities[id] = activity
            }
            publish()
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        ticker = nil
        publish()
    }

    private func changed() {
        publish()
        guard pendingSave == nil, !isShuttingDown else { return }
        pendingSave = Task {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            guard !Task.isCancelled else { return }
            pendingSave = nil
            save()
        }
    }

    private func publish() {
        let snapshot = Snapshot(items: items, activities: activities)
        latest.with { $0 = snapshot }
        onChange.current?(snapshot)
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? Paths.writePrivate(data, to: store)
    }
}
