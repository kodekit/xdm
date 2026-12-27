import Foundation

/// Downloads a stream that comes in pieces: an HLS playlist, live or not, or a list of DASH fragments.
///
/// Every piece becomes a file of its own, so pieces can arrive in any order over parallel connections
/// without being held in memory, and after a pause the files already there are simply kept. A local
/// playlist ties them together for FFmpeg.
public final class StreamDownload: @unchecked Sendable {
    public enum Source: Equatable, Codable, Sendable {
        case playlist(URL)
        /// Joined in order these form one ordinary file.
        case fragments([Fragment])
    }

    public struct Fragment: Codable, Equatable, Sendable {
        public var url: URL
        public var duration: Double
        public init(url: URL, duration: Double = 0) { self.url = url; self.duration = duration }
    }

    public struct Progress: Sendable {
        public var received: Int64 = 0
        /// Estimated from the pieces finished so far.
        public var total: Int64?
        /// Share of the playing time that is done; nil for a live stream.
        public var fraction: Double?
        public var finishedPieces = 0
        public var pieces = 0
        /// Playing time already saved.
        public var seconds: Double = 0
        public var isLive = false
        public var connections = 0
    }

    public struct Track: Equatable, Sendable {
        /// One playable input, or several that have to be played one after the other.
        public var inputs: [URL]
        public var container: Container
        public var duration: Double
        /// Pieces the server no longer had.
        public var missing: Int
        public var isPlaylist: Bool { inputs.count == 1 && inputs[0].pathExtension == "m3u8" }
    }

    private struct Piece {
        var url: URL
        var range: Range<Int64>?
        var key: M3U8.Key?
        var sequence: Int64
        var duration: Double
        var map: Int?
        var startsDiscontinuity: Bool
        var name: String
    }

    private struct State {
        var pieces: [Piece] = []
        var maps: [M3U8.Map] = []
        var done: Set<Int> = []
        var missing: Set<Int> = []
        var doneBytes: Int64 = 0
        var doneSeconds: Double = 0
        var elapsed: [Double] = []
        var progress = Progress()
    }

    private let source: Source
    private let context: HTTPContext
    private let folder: URL
    private let connections: Int
    private let limiter: RateLimiter?
    private let state = Locked(State())
    private let work = WorkQueue()
    private let loop = CurlLoop()
    private let isStopping = Locked(false)

    public var progress: Progress { state.with { $0.progress } }

    public init(source: Source, context: HTTPContext, folder: URL, connections: Int = 8, limiter: RateLimiter? = nil) {
        self.source = source
        self.context = context
        self.folder = folder
        self.connections = max(1, min(32, connections))
        self.limiter = limiter
    }

    /// Ends the recording of a live stream; `run` then returns what has been saved.
    public func stop() {
        isStopping.with { $0 = true }
        work.close()
    }

    /// Cancelling the task pauses. Running again in the same folder carries on.
    public func run() async throws -> Track {
        do {
            try Paths.ensurePrivateDirectory(folder)
        } catch { throw XDMError(.disk, "Cannot create the download folder: \(error.localizedDescription)") }

        if let track = try salvageRecording() ?? earlierResult() { return track }

        var isLive = false, live: (url: URL, media: M3U8.Media)?
        switch source {
        case .fragments(let list):
            state.with { s in
                s.pieces = list.enumerated().map {
                    Piece(url: $1.url, sequence: Int64($0), duration: $1.duration, startsDiscontinuity: false, name: Self.name($0))
                }
            }
        case .playlist(let url):
            let list = try await Self.load(url, with: HTTPFetcher(context: context, loop: loop))
            try Self.check(list.media)
            isLive = !list.media.isComplete
            add(list.media.segments)
            live = list
        }
        guard state.with({ !$0.pieces.isEmpty }) || isLive else { throw XDMError(.invalid, "The stream is empty.") }

        if isLive { try? FileManager.default.removeItem(at: index) } else { await keepEarlierPieces() }
        state.with { $0.progress.isLive = isLive }
        try writeIndex(isComplete: false)
        let pending = state.with { s in s.pieces.indices.filter { !s.done.contains($0) } }
        work.add(pending)
        refresh()

        let workers = min(connections, isLive ? max(3, pending.count) : pending.count)
        try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Void.self) { group in
                for number in 0..<workers {
                    group.addTask { [self] in
                        var fetcher = HTTPFetcher(context: context, limiter: limiter, loop: loop)
                        while let piece = try await nextPiece(for: number) {
                            try Task.checkCancellation()
                            try await download(piece, with: &fetcher)
                        }
                    }
                }
                if isLive, let live {
                    group.addTask { [self] in try await follow(live.url, from: live.media) }
                } else {
                    work.close()
                }
                do { try await group.waitForAll() } catch {
                    work.close(discarding: true)
                    group.cancelAll()
                    throw error
                }
            }
        } onCancel: { [work] in work.close(discarding: true) }
        try Task.checkCancellation()
        return try finish()
    }

    // MARK: Playlists

    /// Fetches a media playlist, stepping through a master playlist if the address leads to one.
    /// - Returns: the playlist and its own address.
    static func load(_ url: URL, with fetcher: HTTPFetcher) async throws -> (url: URL, media: M3U8.Media) {
        switch try await fetchPlaylist(url, with: fetcher) {
        case .media(let media): return (url, media)
        case .master(let master):
            guard !master.usesDRM else { throw drmError }
            guard let best = master.variants.max(by: { $0.bandwidth < $1.bandwidth }),
                  case .media(let media) = try await fetchPlaylist(best.url, with: fetcher) else {
                throw XDMError(.invalid, "The stream has no playable version.")
            }
            return (best.url, media)
        }
    }

    static func fetchPlaylist(_ url: URL, with fetcher: HTTPFetcher) async throws -> M3U8 {
        if let inline = dataURL(url) { return try M3U8.parse(String(decoding: inline, as: UTF8.self), url: url) }
        var attempt = 0
        while true {
            do {
                let (data, response) = try await fetcher.fetch(url, limit: 32 << 20)
                return try M3U8.parse(String(decoding: data, as: UTF8.self), url: response.url ?? url)
            } catch {
                attempt += 1
                try await backOff(after: error, attempt: attempt, limit: 4)
            }
        }
    }

    static let drmError = XDMError(.drm, "This video is protected by DRM and cannot be downloaded.")

    private static func check(_ media: M3U8.Media) throws {
        switch media.protection {
        case .drm: throw drmError
        case .unsupported(let method): throw XDMError(.unsupported, "This stream uses an encryption method that is not supported (\(method)).")
        case nil: break
        }
    }

    @discardableResult
    private func add(_ segments: [M3U8.Segment]) -> [Int] {
        state.with { s in
            var added: [Int] = []
            for segment in segments {
                var map: Int?
                if let wanted = segment.map {
                    map = s.maps.lastIndex(of: wanted) ?? { s.maps.append(wanted); return s.maps.count - 1 }()
                }
                added.append(s.pieces.count)
                s.pieces.append(Piece(url: segment.url, range: segment.range, key: segment.key, sequence: segment.sequence, duration: segment.duration,
                                      map: map, startsDiscontinuity: segment.startsDiscontinuity, name: Self.name(s.pieces.count)))
            }
            return added
        }
    }

    /// Keeps reading a live playlist until it ends, stops growing, or the user stops the recording.
    private func follow(_ url: URL, from first: M3U8.Media) async throws {
        defer { work.close() }
        let fetcher = HTTPFetcher(context: context, loop: loop)
        var last = first.segments.last?.sequence ?? -1, target = max(1, first.targetDuration)
        var lastGrowth = Date(), failures = 0, delay = target / 2
        while !isStopping.current {
            // Sleep in short steps so that stopping feels immediate.
            let wake = Date().addingTimeInterval(delay)
            while Date() < wake, !isStopping.current { try await Task.sleep(nanoseconds: 200_000_000) }
            if isStopping.current { return }
            let media: M3U8.Media
            do {
                let (data, response) = try await fetcher.fetch(url, limit: 32 << 20)
                guard case .media(let fresh) = try M3U8.parse(String(decoding: data, as: UTF8.self), url: response.url ?? url) else { return }
                media = fresh
                failures = 0
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                delay = min(target, Double(failures))
                // Broadcasts often just disappear when they are over. Keep what was recorded.
                if failures > 8 { return }
                continue
            }
            try Self.check(media)
            target = max(1, media.targetDuration)
            var fresh = media.segments.filter { $0.sequence > last }
            if fresh.isEmpty, let newest = media.segments.last?.sequence, newest < last - 100 { fresh = media.segments } // the encoder restarted
            if let newest = fresh.last?.sequence {
                last = newest
                lastGrowth = Date()
                let added = add(fresh)
                try appendToIndex(added)
                work.add(added)
                refresh()
            }
            if media.isComplete || Date().timeIntervalSince(lastGrowth) > max(60, target * 6) { return }
            delay = fresh.isEmpty ? target / 2 : target
        }
    }

    // MARK: Pieces

    private var allowedConnections: Int { limiter?.connections(atMost: connections) ?? connections }

    /// What to fetch next; nil once there is nothing left. Under a low speed limit only the first few workers get anything.
    private func nextPiece(for worker: Int) async throws -> Int? {
        while worker >= allowedConnections, !work.isOver { try await Task.sleep(nanoseconds: 300_000_000) }
        return await work.next()
    }

    private func download(_ index: Int, with fetcher: inout HTTPFetcher) async throws {
        let (piece, map) = state.with { s in (s.pieces[index], s.pieces[index].map) }
        if let map { try await fetchMap(map, sequence: piece.sequence, with: fetcher) }
        var attempt = 0
        while true {
            let started = Date()
            do {
                try await fetch(piece.url, range: piece.range, key: piece.key, sequence: piece.sequence, to: piece.name,
                                timeout: patience(attempt: attempt), with: fetcher)
                let size = Self.size(of: folder.appendingPathComponent(piece.name))
                state.with { s in
                    s.done.insert(index)
                    s.doneBytes += size
                    s.doneSeconds += piece.duration
                    s.elapsed.append(Date().timeIntervalSince(started))
                    if s.elapsed.count > 20 { s.elapsed.removeFirst() }
                }
                return refresh()
            } catch {
                attempt += 1
                Log.debug("piece \(index), attempt \(attempt): \(error) \(Log.name(piece.url))")
                if let status = (error as? HTTPStatusError)?.status, [404, 410].contains(status), attempt >= 3, allowMissing(index) { return refresh() }
                try await Self.backOff(after: error, attempt: attempt, limit: 10)
                // A fresh connection may be routed to a healthier server.
                fetcher = HTTPFetcher(context: context, limiter: limiter, loop: loop)
            }
        }
    }

    /// A piece that takes far longer than its neighbours is fetched again on a new connection.
    private func patience(attempt: Int) -> TimeInterval? {
        guard (limiter?.bytesPerSecond ?? 0) == 0 else { return nil }
        let times = state.with { $0.elapsed }
        guard times.count >= 5 else { return nil }
        return max(10, times.reduce(0, +) / Double(times.count) * 5) * pow(2, Double(attempt))
    }

    /// A few pieces may vanish from a server, mostly on live streams; many mean something else is wrong.
    private func allowMissing(_ index: Int) -> Bool {
        state.with { s in
            guard s.progress.isLive || s.missing.count < max(1, s.pieces.count / 50) else { return false }
            s.missing.insert(index)
            return true
        }
    }

    private static func backOff(after error: Error, attempt: Int, limit: Int) async throws {
        if error is CancellationError || Task.isCancelled { throw CancellationError() }
        if let error = error as? XDMError { throw error }
        if HTTPDownload.isPermanent(error) { throw HTTPDownload.describe(error) }
        var limit = limit
        if let status = (error as? HTTPStatusError)?.status, (400..<500).contains(status), ![408, 425, 429].contains(status) { limit = 3 }
        guard attempt < limit else { throw HTTPDownload.describe(error, hadProgress: true) }
        let delay = (error as? HTTPStatusError)?.retryAfter ?? min(pow(2, Double(attempt - 1)) * 0.4, 20)
        try await Task.sleep(nanoseconds: UInt64(delay * 1e9))
    }

    private let maps = Shared<Int, Void>()
    private func fetchMap(_ index: Int, sequence: Int64, with fetcher: HTTPFetcher) async throws {
        let map = state.with { $0.maps[index] }, name = Self.mapName(index)
        try await maps.value(for: index) { [self] in
            guard !FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) else { return }
            var attempt = 0
            while true {
                do {
                    return try await fetch(map.url, range: map.range, key: map.key, sequence: sequence, to: name, timeout: nil, with: HTTPFetcher(context: context, loop: loop))
                } catch {
                    attempt += 1
                    try await Self.backOff(after: error, attempt: attempt, limit: 6)
                }
            }
        }
    }

    private let keys = Shared<URL, Data>()
    private func key(_ key: M3U8.Key) async throws -> Data {
        try await keys.value(for: key.url) { [context, loop] in
            if let inline = Self.dataURL(key.url) { return inline }
            let fetcher = HTTPFetcher(context: context, loop: loop)
            var attempt = 0
            while true {
                do { return try await fetcher.fetch(key.url, limit: 64 << 10).data } catch {
                    attempt += 1
                    try await Self.backOff(after: error, attempt: attempt, limit: 5)
                }
            }
        }
    }

    /// Fetches one resource into `name`, decrypting on the way. The file only appears under its name once complete.
    private func fetch(_ url: URL, range: Range<Int64>?, key: M3U8.Key?, sequence: Int64, to name: String,
                       timeout: TimeInterval?, with fetcher: HTTPFetcher) async throws {
        let target = folder.appendingPathComponent(name), temporary = target.appendingPathExtension("part")
        let decryptor = try await key.asyncMap { try CBCDecryptor(key: try await self.key($0), iv: $0.iv ?? Data(sequenceIV: sequence)) }
        let file = try PieceFile(temporary)
        let counted = Locked<Int64>(0)
        do {
            _ = try await fetcher.fetch(url, range: range, limit: 2 << 30, timeout: timeout) { [state] data in
                try file.write(decryptor.map { try $0.update(data) } ?? data)
                counted.with { $0 += Int64(data.count) }
                state.with { $0.progress.received += Int64(data.count) }
            }
            if let range, counted.current != range.upperBound - range.lowerBound { throw URLError(.networkConnectionLost) }
            if let decryptor { try file.write(decryptor.finish()) }
            try file.close()
            try Self.repairDisguise(temporary)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temporary, to: target)
        } catch {
            state.with { $0.progress.received -= counted.current }
            try? file.close()
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }

    /// Some hosts hide transport stream pieces behind the start of an image so they pass for one.
    static func repairDisguise(_ url: URL) throws {
        let start = RawFile.head(url, 16), text = String(decoding: start, as: UTF8.self).lowercased()
        if text.hasPrefix("<!doctype") || text.hasPrefix("<html") {
            throw XDMError(.expired, "The server sent a web page instead of the video. The link may have expired.")
        }
        let signatures: [[UInt8]] = [[0x89, 0x50, 0x4e, 0x47], [0xff, 0xd8, 0xff], [0x47, 0x49, 0x46, 0x38], [0x42, 0x4d]]
        guard signatures.contains(where: { start.starts(with: $0) }) else { return }
        let bytes = RawFile.head(url, 128 << 10)
        guard bytes.count > 188 * 3,
              let offset = (1..<bytes.count - 188 * 2).first(where: { bytes[$0] == 0x47 && bytes[$0 + 188] == 0x47 && bytes[$0 + 376] == 0x47 }) else { return }
        let rest = url.appendingPathExtension("rest"), file = try PieceFile(rest)
        try RawFile.read(url, from: offset) { try file.write($0) }
        try file.close()
        try FileManager.default.removeItem(at: url)
        try FileManager.default.moveItem(at: rest, to: url)
    }

    private static func dataURL(_ url: URL) -> Data? {
        guard url.scheme == "data", let comma = url.absoluteString.firstIndex(of: ",") else { return nil }
        let body = String(url.absoluteString[url.absoluteString.index(after: comma)...])
        return url.absoluteString[..<comma].hasSuffix(";base64") ? Data(base64Encoded: body.removingPercentEncoding ?? body) : body.removingPercentEncoding.map { Data($0.utf8) }
    }

    // MARK: Files

    private static let recordingMark = "# live recording"
    private var index: URL { folder.appendingPathComponent("index.m3u8") }
    private var whole: URL { folder.appendingPathComponent("whole.joined") }
    private static func name(_ index: Int) -> String { String(format: "%06d.seg", index) }
    private static func mapName(_ index: Int) -> String { "init-\(index).seg" }
    private static func size(of url: URL) -> Int64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size].flatMap { ($0 as? NSNumber)?.int64Value } ?? 0
    }

    private func entries(_ indices: [Int], in s: State) -> String {
        var text = "", map = indices.first.flatMap { $0 > 0 ? s.pieces[$0 - 1].map : nil }
        for i in indices {
            let piece = s.pieces[i]
            if piece.startsDiscontinuity, i != 0 { text += "#EXT-X-DISCONTINUITY\n" }
            if piece.map != map, let new = piece.map { text += "#EXT-X-MAP:URI=\"\(Self.mapName(new))\"\n" }
            map = piece.map
            text += "#EXTINF:\(piece.duration),\n\(piece.name)\n"
        }
        return text
    }

    /// The local playlist doubles as the record of what this folder holds.
    private func writeIndex(isComplete: Bool) throws {
        let (text, live) = state.with { s -> (String, Bool) in
            let included = s.pieces.indices.filter { !isComplete || s.done.contains($0) }
            let longest = s.pieces.map(\.duration).max() ?? 0
            var text = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:\(max(1, Int(limiting: longest.rounded(.up))))\n"
            if s.progress.isLive { text += Self.recordingMark + "\n" }
            text += entries(included, in: s)
            return (text, s.progress.isLive)
        }
        let end = isComplete || !live ? "#EXT-X-ENDLIST\n" : ""
        do { try Data((text + end).utf8).write(to: index, options: .atomic) } catch { throw Self.disk(error) }
    }

    private func appendToIndex(_ added: [Int]) throws {
        let text = state.with { entries(added, in: $0) }
        do {
            let handle = try FileHandle(forWritingTo: index)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(text.utf8))
        } catch { throw Self.disk(error) }
    }

    /// The lengths of all pieces in seconds are also those of the stream's other qualities. In bytes they differ.
    private func isSameStream() async -> Bool {
        let largest = state.with { $0.pieces }.map { ($0, Self.size(of: folder.appendingPathComponent($0.name))) }.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(2)
        for (piece, size) in largest {
            let real: Int64
            if let range = piece.range { real = range.upperBound - range.lowerBound } else {
                // If the server does not say, nothing speaks against it. If it refuses, the download itself will find out.
                let answer = try? await HTTPFetcher(context: context, loop: loop).fetch(piece.url, range: 0..<1, timeout: 10)
                guard let total = answer?.response.contentRange?.total else { continue }
                real = total
            }
            // A disguise or the end of an encrypted piece is not kept.
            if abs(real - size) > real / 50 + 4096 { return false }
        }
        return true
    }

    /// After a pause the playlist is fetched again, since its addresses may have expired. The earlier pieces
    /// are kept if it still describes the same stream.
    private func keepEarlierPieces() async {
        let now = state.with { $0.pieces.map(\.duration) }
        if let text = try? String(contentsOf: index, encoding: .utf8), case .media(let before)? = try? M3U8.parse(text, url: index),
           before.isComplete, before.segments.map(\.duration) == now, await isSameStream() {
            state.with { s in
                for i in s.pieces.indices {
                    let size = Self.size(of: folder.appendingPathComponent(s.pieces[i].name))
                    guard size > 0 else { continue }
                    s.done.insert(i)
                    s.doneBytes += size
                    s.doneSeconds += s.pieces[i].duration
                }
                s.progress.received = s.doneBytes
            }
        } else {
            clear()
        }
    }

    private func clear() {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where ["seg", "part", "m3u8", "joined"].contains(file.pathExtension) { try? FileManager.default.removeItem(at: file) }
    }

    /// A live recording that was interrupted cannot be continued, but what it saved is still good.
    private func salvageRecording() throws -> Track? {
        guard case .playlist = source, let text = try? String(contentsOf: index, encoding: .utf8), text.contains(Self.recordingMark),
              case .media(let before)? = try? M3U8.parse(text, url: index) else { return nil }
        guard before.segments.contains(where: { Self.size(of: $0.url) > 0 }) else { clear(); return nil }
        add(before.segments)
        state.with { s in
            s.progress.isLive = true
            for i in s.pieces.indices {
                s.pieces[i].name = s.pieces[i].url.lastPathComponent
                let size = Self.size(of: s.pieces[i].url)
                if size > 0 { s.done.insert(i); s.doneSeconds += s.pieces[i].duration; s.doneBytes += size }
            }
            s.progress.received = s.doneBytes
        }
        return try finish()
    }

    /// Joined fragments from a run that was interrupted later, while the file was being finished.
    private func earlierResult() -> Track? {
        guard case .fragments(let list) = source, Self.size(of: whole) > 0 else { return nil }
        return Track(inputs: [whole], container: Container(sniffing: whole), duration: list.reduce(0) { $0 + $1.duration }, missing: 0)
    }

    private func finish() throws -> Track {
        let s = state.with { $0 }
        let present = s.pieces.indices.filter { s.done.contains($0) }
        guard let first = present.first else { throw XDMError(.invalid, "Nothing was received from the stream.") }
        let head = folder.appendingPathComponent(s.pieces[first].map.map(Self.mapName) ?? s.pieces[first].name)
        var track = Track(inputs: [index], container: Container(sniffing: head), duration: s.doneSeconds, missing: s.missing.count)
        if case .fragments = source {
            track.inputs = [try join(present.map { s.pieces[$0].name }, into: whole)]
        } else if runs(present, in: s).count > 1 {
            // FFmpeg's HLS reader ignores a second, different initialization section, so such streams are
            // handed over as separate files.
            track.inputs = try runs(present, in: s).enumerated().map { n, run in
                try join([Self.mapName(s.pieces[run[0]].map!)] + run.map { s.pieces[$0].name },
                         into: folder.appendingPathComponent("run-\(n).joined"), keeping: [Self.mapName(s.pieces[run[0]].map!)])
            }
        } else {
            try writeIndex(isComplete: true)
        }
        return track
    }

    /// Groups pieces by the content of their initialization section.
    private func runs(_ indices: [Int], in s: State) -> [[Int]] {
        guard s.maps.count > 1 else { return [indices] }
        let contents = s.maps.indices.map { try? Data(contentsOf: folder.appendingPathComponent(Self.mapName($0))) }
        var runs: [[Int]] = [], current: Data??
        for i in indices {
            let map = s.pieces[i].map.flatMap { contents[$0] }
            if runs.isEmpty || map != current { runs.append([i]) } else { runs[runs.count - 1].append(i) }
            current = map
        }
        return runs.contains { s.pieces[$0[0]].map == nil } ? [indices] : runs
    }

    /// Joins files in order, deleting each as soon as it is copied so that the disk never holds everything twice.
    private func join(_ names: [String], into target: URL, keeping kept: Set<String> = []) throws -> URL {
        let temporary = target.appendingPathExtension("part")
        do {
            let output = try PieceFile(temporary)
            for name in names {
                let url = folder.appendingPathComponent(name)
                try RawFile.read(url) { try output.write($0) }
                if !kept.contains(name) { try FileManager.default.removeItem(at: url) }
            }
            try output.close()
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: temporary, to: target)
        } catch { throw Self.disk(error) }
        return target
    }

    private static func disk(_ error: Error) -> XDMError {
        (error as? XDMError) ?? XDMError(.disk, "Could not write to disk: \(error.localizedDescription)")
    }

    // MARK: Progress

    private func refresh() {
        let waiting = work.waiting, allowed = allowedConnections
        state.with { s in
            s.progress.pieces = s.pieces.count
            s.progress.finishedPieces = s.done.count
            s.progress.seconds = s.doneSeconds
            s.progress.connections = max(0, min(allowed, s.pieces.count - s.done.count - s.missing.count) - waiting)
            guard !s.progress.isLive, !s.pieces.isEmpty else { return }
            let whole = s.pieces.reduce(0) { $0 + $1.duration }
            let share = whole > 0 ? min(1, s.doneSeconds / whole) : Double(s.done.count) / Double(s.pieces.count)
            s.progress.fraction = share
            guard share > 0 else { return }
            s.progress.total = max(s.progress.received, Int64(limiting: Double(s.doneBytes) / share))
        }
    }
}

/// The kind of file a piece of media is, told from its first bytes.
public enum Container: String, Codable, Sendable {
    case ts, mp4, webm, aac, mp3, vtt, unknown

    public init(sniffing url: URL) { self.init(head: RawFile.head(url, 1024)) }

    init(head b: [UInt8]) {
        let box = b.count >= 8 ? String(decoding: b[4..<8], as: UTF8.self) : ""
        if b.count > 188 ? b[0] == 0x47 && b[188] == 0x47 : b.first == 0x47 { self = .ts }
        else if ["ftyp", "styp", "moof", "moov", "sidx", "emsg", "prft", "free"].contains(box) { self = .mp4 }
        else if b.starts(with: [0x1a, 0x45, 0xdf, 0xa3]) { self = .webm }
        else if b.count > 1, b[0] == 0xff, b[1] & 0xf6 == 0xf0 { self = .aac }
        else if b.count > 1, b[0] == 0xff, b[1] & 0xe0 == 0xe0 { self = .mp3 }
        else if String(decoding: b.prefix(9), as: UTF8.self).contains("WEBVTT") { self = .vtt }
        else if b.starts(with: Array("ID3".utf8)) { self = Self.afterID3(b) }
        else { self = .unknown }
    }

    /// HLS audio pieces start with an ID3 tag holding a timestamp; the audio follows it.
    private static func afterID3(_ b: [UInt8]) -> Container {
        guard b.count > 10 else { return .aac }
        let size = b[6..<10].reduce(0) { $0 << 7 | Int($1 & 0x7f) } + 10
        guard b.count > size + 1, b[size] == 0xff else { return .aac }
        return b[size + 1] & 0xf6 == 0xf0 ? .aac : .mp3
    }
}

/// Hands out indices to workers, which wait while there is nothing to do.
final class WorkQueue: @unchecked Sendable {
    private struct State {
        var items: [Int] = [], position = 0, isClosed = false
        var waiters: [CheckedContinuation<Int?, Never>] = []
    }
    private let state = Locked(State())

    var waiting: Int { state.with { $0.waiters.count } }
    var isOver: Bool { state.with { $0.isClosed && $0.position == $0.items.count } }

    func add(_ items: [Int]) {
        let ready: [(CheckedContinuation<Int?, Never>, Int)] = state.with { s in
            s.items += items
            var ready: [(CheckedContinuation<Int?, Never>, Int)] = []
            while !s.waiters.isEmpty, s.position < s.items.count {
                ready.append((s.waiters.removeFirst(), s.items[s.position]))
                s.position += 1
            }
            return ready
        }
        ready.forEach { $0.0.resume(returning: $0.1) }
    }

    /// Nil once the queue is closed and empty.
    func next() async -> Int? {
        await withCheckedContinuation { continuation in
            let result: Int?? = state.with { s in
                if s.position < s.items.count { s.position += 1; return .some(s.items[s.position - 1]) }
                if s.isClosed { return .some(nil) }
                s.waiters.append(continuation)
                return nil
            }
            if let result { continuation.resume(returning: result) }
        }
    }

    func close(discarding: Bool = false) {
        let waiters = state.with { s -> [CheckedContinuation<Int?, Never>] in
            s.isClosed = true
            if discarding { s.position = s.items.count }
            defer { s.waiters = [] }
            return s.waiters
        }
        waiters.forEach { $0.resume(returning: nil) }
    }
}

extension Optional {
    func asyncMap<T>(_ transform: (Wrapped) async throws -> T) async rethrows -> T? {
        guard let self else { return nil }
        return try await transform(self)
    }
}
