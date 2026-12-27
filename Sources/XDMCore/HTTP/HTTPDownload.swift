import Foundation

/// Downloads one file over several connections at once, and can pick up where it left off.
///
/// The bytes go straight to their final offset in a part file. A small JSON file beside it records
/// which ranges are done, so a pause, crash or reboot loses at most a couple of seconds of work.
/// Running a finished download again returns at once. Both files are the caller's to remove.
public final class HTTPDownload: @unchecked Sendable {
    public struct Options: Sendable {
        public var connections: Int
        /// Largest range asked for in one request. YouTube throttles anything over 10 MB.
        public var maximumRequest: Int64?
        /// Accept an HTML page as the file. Otherwise HTML means a login or error page came back instead.
        public var allowsHTML: Bool
        public var maximumRetries: Int

        public init(connections: Int = 8, maximumRequest: Int64? = nil, allowsHTML: Bool = false, maximumRetries: Int = 10) {
            self.connections = max(1, min(32, connections))
            self.maximumRequest = maximumRequest
            self.allowsHTML = allowsHTML
            self.maximumRetries = maximumRetries
        }
    }

    /// What the server said about the file.
    public struct Info: Codable, Equatable, Sendable {
        public var url: URL
        public var filename: String
        public var mimeType: String?
        public var total: Int64?
        public var resumable: Bool
        var etag: String?
        var lastModified: String?

        /// False if the server says that its file has changed.
        func isSameVersion(etag tag: String?, lastModified date: String?) -> Bool {
            let sameTag = etag != nil && etag == tag
            // Mirrors of one file often disagree on the ETag, so an equal date settles it.
            if let lastModified, let date { return lastModified == date || sameTag }
            return etag == nil || tag == nil || sameTag
        }
    }

    public struct Progress: Sendable {
        public var received: Int64 = 0
        public var total: Int64?
        public var segments: [SegmentMap.Segment] = []
        public var connections = 0
    }

    /// Thrown when the address turns out to be a web page; the caller may try it as a media page.
    public struct IsWebPage: Error {}

    private struct Saved: Codable { var info: Info; var map: SegmentMap }

    private final class Lane {
        let connection: HTTPConnection
        var segment: Int64?
        var requestEnd: Int64 = .max
        var failures = 0
        var isWaiting = false
        /// Has this lane ever delivered data? A lane that never did may just be over the server's connection limit.
        var hasWorked = false
        var lastActivity = Date()
        /// The current request went to the address redirects led to earlier, not to the original link.
        var usedShortcut = false
        /// Bytes per second, smoothed. Zero until measured.
        var speed: Double = 0
        var window: (since: Date, bytes: Int64) = (Date(), 0)
        init(_ connection: HTTPConnection) { self.connection = connection }
    }

    private let url: URL
    private let context: HTTPContext
    private let options: Options
    private let limiter: RateLimiter?
    private let part: URL
    private let queue = DispatchQueue(label: "xdm.download", qos: .utility)
    private let loop = CurlLoop()

    // Everything below is only touched on `queue`.
    private var continuation: CheckedContinuation<Info, Error>?
    private var isCancelled = false
    private var file: Int32 = -1
    private var lanes: [Lane] = []
    private var laneLimit: Int
    private var info: Info?
    private var map: SegmentMap?
    /// Bytes written when the size is unknown and the file can only be streamed from the start.
    private var streamed: Int64 = 0
    private var isStreaming = false
    private var usesRanges = true
    /// A correct 206 has been seen, as opposed to a mere `Accept-Ranges` promise.
    private var rangesProven = false
    /// Where redirects led. Never saved: the address in use now may be a signed one that expires.
    private var resolved: URL?
    private var restarts = 0
    private var failuresSinceProgress = 0
    private var lastSave = Date.distantPast
    private var lastData = Date.distantPast
    private var watchdog: DispatchSourceTimer?
    private let saver = DispatchQueue(label: "xdm.download.save", qos: .utility)
    private var isSaving = false

    private var lastPublication = Date.distantPast
    private let published = Locked(Progress())
    public var progress: Progress { published.current }
    /// Called once, as soon as the server has described the file.
    public var onInfo: (@Sendable (Info) -> Void)?

    public static func stateFile(for part: URL) -> URL { part.appendingPathExtension("json") }

    private static func saved(for part: URL) -> Saved? {
        (try? Data(contentsOf: stateFile(for: part))).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }.flatMap { $0.map.isValid ? $0 : nil }
    }

    /// What the server said about the file when it was begun, if something of it is here.
    static func begun(_ part: URL) -> Info? { saved(for: part).flatMap { $0.map.received > 0 ? $0.info : nil } }

    /// Lets the download go on with what is here, although a server calls its file another version of it.
    static func accept(_ new: Info, for part: URL) throws {
        guard var saved = saved(for: part) else { return }
        (saved.info.etag, saved.info.lastModified) = (new.etag, new.lastModified)
        try JSONEncoder().encode(saved).write(to: stateFile(for: part), options: .atomic)
    }

    public init(url: URL, context: HTTPContext, part: URL, options: Options = Options(), limiter: RateLimiter? = nil) {
        self.url = url
        self.context = context
        self.part = part
        self.options = options
        self.limiter = limiter
        laneLimit = options.connections
    }

    /// Runs until the part file is complete. Cancelling the task pauses: progress is saved and can be resumed.
    public func run() async throws -> Info {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    self.continuation = continuation
                    isCancelled ? finish(.failure(CancellationError())) : begin()
                }
            }
        } onCancel: {
            queue.async { [self] in
                isCancelled = true
                finish(.failure(CancellationError()))
            }
        }
    }

    // MARK: Start and finish

    private func begin() {
        do {
            try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch { return finish(.failure(XDMError(.disk, "Cannot create the download folder: \(error.localizedDescription)"))) }
        file = open(part.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard file >= 0 else {
            return finish(.failure(XDMError(.disk, "Cannot write to \(part.deletingLastPathComponent().path): \(String(cString: strerror(errno)))")))
        }
        if let saved = Self.saved(for: part), lseek(file, 0, SEEK_END) == saved.map.total {
            info = saved.info
            map = saved.map
            publish()
            if saved.map.isComplete { return finish(.success(saved.info)) }
        } else {
            ftruncate(file, 0)
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(200))
        timer.setEventHandler { [weak self] in self?.replaceStalledLane() }
        timer.resume()
        watchdog = timer
        // One connection first: its response tells us whether more are possible, and its data is kept.
        addLane()
    }

    private func finish(_ result: Result<Info, Error>) {
        guard let continuation else { return }
        self.continuation = nil
        watchdog?.cancel()
        watchdog = nil
        lanes.forEach { $0.connection.invalidate() }
        lanes = []
        map?.releaseAll()
        saver.sync {} // a save in progress still uses the file
        var result = result
        if file >= 0 {
            if case .success = result, fsync(file) != 0 { result = .failure(XDMError.disk()) }
            // Also kept after success: whoever uses the file may be interrupted and ask for it again.
            if let state { Self.write(state, for: part, after: file) }
            close(file)
            file = -1
        }
        publish()
        continuation.resume(with: result)
    }

    private var state: Saved? {
        guard let info, var map, info.resumable || map.isComplete else { return nil }
        map.releaseAll()
        return Saved(info: info, map: map)
    }

    private func save() {
        guard !isSaving, let state else { return }
        isSaving = true
        lastSave = Date()
        saver.async { [self, file] in
            Self.write(state, for: part, after: file)
            queue.async { self.isSaving = false }
        }
    }

    /// The data has to reach the disk before the note saying it did, or a power cut could leave holes in the file.
    private static func write(_ state: Saved, for part: URL, after file: Int32) {
        guard fsync(file) == 0, let data = try? JSONEncoder().encode(state) else { return }
        try? data.write(to: stateFile(for: part), options: .atomic)
    }

    private func publish() {
        let progress = Progress(received: map?.received ?? streamed, total: map?.total, segments: map?.segments ?? [],
                                connections: lanes.filter { $0.segment != nil && $0.hasWorked }.count)
        published.with { $0 = progress }
        lastPublication = Date()
    }

    /// Throws everything away and starts over, for when the server's file is not the one we began with.
    private func restart(streaming: Bool) {
        lanes.forEach { $0.connection.invalidate() }
        lanes = []
        map = nil
        info = nil
        resolved = nil
        streamed = 0
        isStreaming = false
        restarts += 1
        // A server that describes the file differently each time can only be trusted within one response.
        if streaming || restarts > 3 { usesRanges = false }
        saver.sync {}
        try? FileManager.default.removeItem(at: Self.stateFile(for: part))
        ftruncate(file, 0)
        addLane()
    }

    // MARK: Scheduling

    private func addLane() {
        let lane = Lane(HTTPConnection(queue: queue, limiter: limiter, jar: context.jar, loop: loop))
        lanes.append(lane)
        assign(lane)
    }

    /// Opens connections until the limit is reached or there is nothing left worth splitting.
    private func fillLanes() {
        guard usesRanges, info?.resumable == true else { return }
        while lanes.count < allowedLanes, continuation != nil {
            let before = lanes.count
            addLane()
            if lanes.count <= before { break }
        }
    }

    private func secondsLeft(_ segment: SegmentMap.Segment) -> Double {
        let measured = lanes.filter { $0.speed > 0 }
        let own = lanes.first { $0.segment == segment.start }?.speed ?? 0
        // Before anything is measured, assume a modest line so that files over a megabyte are divided at once.
        let speed = own > 0 ? own : measured.isEmpty ? 512_000 : measured.reduce(0) { $0 + $1.speed } / Double(measured.count)
        return Double(segment.remaining) / speed
    }

    private var allowedLanes: Int { limiter?.connections(atMost: laneLimit) ?? laneLimit }

    /// The largest range worth asking for at once. Under a speed limit that is about a second's worth, because
    /// data already on its way cannot be held back.
    private var requestSize: Int64 {
        let size = options.maximumRequest ?? .max
        guard let limit = limiter?.bytesPerSecond, limit > 0 else { return size }
        return min(size, max(256 << 10, limit / Int64(allowedLanes)))
    }

    private func assign(_ lane: Lane) {
        guard continuation != nil else { return }
        lane.isWaiting = false
        guard map != nil else { return request(lane, from: 0, end: requestSize) }
        if let start = lane.segment, let segment = map?[start], !segment.isComplete { return request(lane, segment) }
        if let done = lane.segment { map?.release(done); lane.segment = nil }
        if let segment = map?.claim(secondsLeft: secondsLeft) {
            lane.segment = segment.start
            request(lane, segment)
        } else {
            retire(lane)
        }
    }

    private func request(_ lane: Lane, _ segment: SegmentMap.Segment) {
        let size = requestSize
        request(lane, from: segment.position, end: segment.remaining > size ? segment.position + size : segment.end)
    }

    private func request(_ lane: Lane, from: Int64, end: Int64) {
        lane.requestEnd = end
        lane.lastActivity = Date()
        lane.window = (lane.lastActivity, 0)
        lane.usedShortcut = resolved != nil && resolved != url
        var request = context.request(for: resolved ?? url, range: usesRanges ? from..<end : nil, openEnded: end == .max)
        // A password for the original site is none of the business of wherever it redirected to.
        if request.url?.host?.lowercased() != url.host?.lowercased() { request.setValue(nil, forHTTPHeaderField: "Authorization") }
        // The jar on the connection has seen redirects; prefer it.
        request.setValue(lane.connection.jar.header(for: request.url!), forHTTPHeaderField: "Cookie")
        lane.connection.start(request, handler: .init(
            response: { [weak self, weak lane] response in
                guard let self, let lane else { return false }
                return self.received(response, on: lane, from: from)
            },
            data: { [weak self, weak lane] data in
                guard let self, let lane else { return }
                self.received(data, on: lane)
            },
            finish: { [weak self, weak lane] error in
                guard let self, let lane else { return }
                self.completed(lane, error: error)
            }))
    }

    private func retire(_ lane: Lane) {
        if let start = lane.segment { map?.release(start); lane.segment = nil }
        lane.connection.invalidate()
        lanes.removeAll { $0 === lane }
        if map?.isComplete == true, let info { return finish(.success(info)) }
        // Never leave unfinished work with nobody on it.
        if lanes.isEmpty, continuation != nil { addLane() }
    }

    /// A connection that went quiet while others are fine is replaced long before it would time out,
    /// so a download does not sit at 99%.
    private func replaceStalledLane() {
        guard continuation != nil, !isStreaming, info?.resumable == true, (limiter?.bytesPerSecond ?? 0) == 0 else { return }
        let now = Date()
        guard let stalled = lanes.first(where: { $0.segment != nil && !$0.isWaiting && now.timeIntervalSince($0.lastActivity) > 6 }) else { return }
        // With every connection quiet the network itself is the problem, and the normal timeout and backoff apply.
        guard now.timeIntervalSince(lastData) < 3 || lanes.count < laneLimit && now.timeIntervalSince(lastData) < 9 else { return }
        if !stalled.hasWorked, othersWork(besides: stalled) {
            // Accepted but never served: over the server's limit.
            laneLimit = max(1, lanes.count - 1)
            return retire(stalled)
        }
        stalled.connection.cancel()
        assign(stalled)
    }

    private func othersWork(besides lane: Lane) -> Bool {
        lanes.contains { $0 !== lane && $0.segment != nil && $0.hasWorked && !$0.isWaiting }
    }

    // MARK: Responses

    private func received(_ response: HTTPURLResponse, on lane: Lane, from: Int64) -> Bool {
        switch response.statusCode {
        case 206: return receivedPartial(response, on: lane, from: from)
        case 200..<300: return receivedWhole(response, on: lane)
        case 416:
            // An empty file has no satisfiable range.
            if map == nil, response.header("Content-Range")?.hasSuffix("/0") == true { completeEmpty(response) } else { restart(streaming: map == nil) }
            return false
        default:
            failed(lane, HTTPStatusError(status: response.statusCode, retryAfter: response.retryAfter))
            return false
        }
    }

    private func receivedPartial(_ response: HTTPURLResponse, on lane: Lane, from: Int64) -> Bool {
        guard let range = response.contentRange, range.start == from, response.isIdentityEncoded else {
            // The server mishandles ranges, so its data cannot be placed safely.
            rangesUnsupported(lane)
            return false
        }
        guard let total = range.total else {
            restart(streaming: true)
            return false
        }
        if let map, let known = info {
            guard map.total == total, known.isSameVersion(etag: response.header("ETag"), lastModified: response.header("Last-Modified")) else {
                restart(streaming: false)
                return false
            }
            if resolved == nil { resolved = response.url }
        } else {
            guard describe(response, total: total, resumable: true) else { return false }
            var fresh = SegmentMap(total: total)
            lane.segment = fresh.claim(secondsLeft: { _ in 0 })?.start
            map = fresh
            guard reserve(total) else { return false }
        }
        rangesProven = true
        lane.requestEnd = min(lane.requestEnd, range.end + 1)
        queue.async { [weak self] in self?.fillLanes() }
        return true
    }

    private func receivedWhole(_ response: HTTPURLResponse, on lane: Lane) -> Bool {
        if map != nil {
            // Asked for a middle part and got the whole file.
            rangesUnsupported(lane)
            return false
        }
        let length = response.isIdentityEncoded ? response.length : nil
        // Some servers answer 200 to a range covering the whole file but do support ranges. Worth a try:
        // every later response is checked before its data is used.
        let promised = usesRanges && length != nil && response.header("Accept-Ranges")?.lowercased() == "bytes"
        guard describe(response, total: length, resumable: promised) else { return false }
        if let length {
            if length == 0 { completeEmpty(response); return false }
            var fresh = SegmentMap(total: length)
            lane.segment = fresh.claim(secondsLeft: { _ in 0 })?.start
            map = fresh
            guard reserve(length) else { return false }
        } else {
            isStreaming = true
        }
        lane.requestEnd = .max
        if promised { queue.async { [weak self] in self?.fillLanes() } }
        return true
    }

    private func rangesUnsupported(_ lane: Lane) {
        guard lanes.contains(where: { $0 !== lane && $0.segment != nil }) else { return restart(streaming: true) }
        // Either one odd server behind a load balancer, or an empty promise; the others carry on.
        laneLimit = max(1, lanes.count - 1)
        if !rangesProven { info?.resumable = false; laneLimit = 1 }
        retire(lane)
    }

    private func describe(_ response: HTTPURLResponse, total: Int64?, resumable: Bool) -> Bool {
        let mime = response.contentType
        if !options.allowsHTML, mime == "text/html" || mime == "application/xhtml+xml" {
            finish(.failure(IsWebPage()))
            return false
        }
        let described = Info(
            // Redirects are followed once; later requests go straight to where they led.
            url: response.url ?? url,
            filename: Filename.suggested(disposition: response.header("Content-Disposition"), url: response.url ?? url, mimeType: mime),
            mimeType: mime, total: total, resumable: resumable,
            etag: response.header("ETag"), lastModified: response.header("Last-Modified"))
        info = described
        resolved = described.url
        onInfo?(described)
        return true
    }

    private func completeEmpty(_ response: HTTPURLResponse) {
        if info == nil { guard describe(response, total: 0, resumable: false) else { return } }
        map = SegmentMap(total: 0)
        if let info { finish(.success(info)) }
    }

    /// Checks for space and sizes the file up front, so running out is reported before hours of downloading.
    private func reserve(_ total: Int64) -> Bool {
        if let free = FreeSpace.available(at: part), free < total {
            finish(.failure(XDMError(.disk, "Not enough disk space: \(Format.bytes(total)) needed, \(Format.bytes(free)) free.")))
            return false
        }
        guard ftruncate(file, off_t(total)) == 0 else { finish(.failure(XDMError.disk())); return false }
        save()
        return true
    }

    // MARK: Data

    private func received(_ data: Data, on lane: Lane) {
        lane.hasWorked = true
        lane.failures = 0
        lane.lastActivity = Date()
        lastData = lane.lastActivity
        failuresSinceProgress = 0
        measure(lane, data.count)

        if isStreaming {
            guard write(data, at: streamed) else { return }
            streamed += Int64(data.count)
            if lastData.timeIntervalSince(lastPublication) > 0.1 { publish() }
            return
        }
        guard let start = lane.segment, let segment = map?[start] else { return lane.connection.cancel() }
        let usable = Int(min(Int64(data.count), segment.remaining))
        guard write(data.prefix(usable), at: segment.position) else { return }
        map?.advance(start, by: Int64(usable))
        if lastData.timeIntervalSince(lastSave) > 2 { save() }
        if lastData.timeIntervalSince(lastPublication) > 0.1 { publish() }

        // Another connection may have taken over the tail of this range; stop at the new boundary.
        if let now = map?[start], now.isComplete {
            if map?.isComplete == true, let info { return finish(.success(info)) }
            if now.end < lane.requestEnd {
                lane.connection.cancel()
                assign(lane)
            }
        }
    }

    private func write(_ data: Data, at offset: Int64) -> Bool {
        var position = off_t(offset)
        for region in data.regions {
            let ok = region.withUnsafeBytes { buffer -> Bool in
                var written = 0
                while written < buffer.count {
                    let n = pwrite(file, buffer.baseAddress! + written, buffer.count - written, position)
                    if n < 0 && errno == EINTR { continue }
                    if n <= 0 { return false }
                    written += n
                    position += off_t(n)
                }
                return true
            }
            if !ok { finish(.failure(XDMError.disk())); return false }
        }
        return true
    }

    private func measure(_ lane: Lane, _ count: Int) {
        lane.window.bytes += Int64(count)
        let elapsed = lane.lastActivity.timeIntervalSince(lane.window.since)
        guard elapsed >= 0.3 else { return }
        let current = Double(lane.window.bytes) / elapsed
        lane.speed = lane.speed == 0 ? current : lane.speed * 0.5 + current * 0.5
        lane.window = (lane.lastActivity, 0)
    }

    // MARK: Completion and failure

    private func completed(_ lane: Lane, error: Error?) {
        if let error { return failed(lane, error) }
        if isStreaming {
            info?.total = streamed
            var whole = SegmentMap(total: streamed)
            whole.advance(0, by: streamed)
            map = whole
            if let info { finish(.success(info)) }
            return
        }
        guard let start = lane.segment, let segment = map?[start] else { return assign(lane) }
        if segment.isComplete || segment.position >= lane.requestEnd { return assign(lane) }
        failed(lane, URLError(.networkConnectionLost)) // ended early
    }

    private func failed(_ lane: Lane, _ error: Error) {
        guard continuation != nil else { return }
        Log.debug("connection of \(lanes.count) failed: \(error) \(Log.name(resolved ?? url))")
        lane.connection.cancel()
        lane.failures += 1
        failuresSinceProgress += 1
        let othersWork = othersWork(besides: lane)

        // The signed address a redirect led to may have expired, while the original link still works.
        if let status = (error as? HTTPStatusError)?.status, [401, 403, 404, 410].contains(status),
           lane.usedShortcut {
            resolved = nil
            lane.failures -= 1
            failuresSinceProgress -= 1
            return assign(lane)
        }
        // Refused only because too many are open: carry on with the ones the server does accept.
        if othersWork, !lane.hasWorked || lane.failures > 3 {
            laneLimit = max(1, lanes.count - 1)
            return retire(lane)
        }
        if let status = error as? HTTPStatusError {
            if usesRanges, map == nil, [400, 403, 405, 501].contains(status.status), lane.failures == 1 {
                usesRanges = false // some servers reject any Range header
                return assign(lane)
            }
            let permanent = (400..<500).contains(status.status) && ![408, 425, 429].contains(status.status)
            if permanent, lane.failures >= 2 { return finish(.failure(Self.describe(status, hadProgress: (map?.received ?? 0) > 0))) }
        } else if Self.isPermanent(error) {
            return finish(.failure(Self.describe(error)))
        }
        guard failuresSinceProgress <= options.maximumRetries else { return finish(.failure(Self.describe(error))) }
        if isStreaming || info?.resumable == false {
            // Without range support the only way to retry is from the beginning.
            return wait(lane, error) { [weak self] in self?.restart(streaming: true) }
        }
        wait(lane, error) { [weak self, weak lane] in if let self, let lane { self.assign(lane) } }
    }

    private func wait(_ lane: Lane, _ error: Error, then retry: @escaping () -> Void) {
        lane.isWaiting = true
        let backoff = min(pow(2, Double(failuresSinceProgress - 1)) * 0.5, 30)
        let delay = (error as? HTTPStatusError)?.retryAfter ?? backoff
        queue.asyncAfter(deadline: .now() + delay) { [weak self, weak lane] in
            guard let self, let lane, self.continuation != nil, lane.isWaiting, self.lanes.contains(where: { $0 === lane }) else { return }
            retry()
        }
    }

    static func isPermanent(_ error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.unsupportedURL, .badURL, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid,
                .serverCertificateHasUnknownRoot, .appTransportSecurityRequiresSecureConnection].contains(code)
    }

    static func describe(_ error: Error, hadProgress: Bool = false) -> XDMError {
        if let error = error as? XDMError { return error }
        if let status = (error as? HTTPStatusError)?.status {
            switch status {
            case 401, 407: return XDMError(.needsLogin, "The server asked for a sign-in (HTTP \(status)).")
            case 403, 410: return XDMError(.expired, hadProgress ? "The link has expired (HTTP \(status))." : "The server refused access (HTTP \(status)). The link may have expired.")
            case 404: return XDMError(.http, "The file was not found on the server (HTTP 404).")
            case 429: return XDMError(.http, "The server says there were too many requests (HTTP 429). Try again later.")
            default: return XDMError(.http, "The server returned an error (HTTP \(status)).")
            }
        }
        return XDMError(.network, Self.text(for: error))
    }

    private static func text(for error: Error) -> String {
        switch (error as? URLError)?.code {
        case .notConnectedToInternet: return "There is no connection to the internet."
        case .cannotFindHost, .dnsLookupFailed: return "The server was not found. Check the address and your connection to the internet."
        case .cannotConnectToHost: return "The server does not accept connections."
        case .timedOut: return "The server did not answer in time."
        case .networkConnectionLost: return "The connection was lost."
        case .httpTooManyRedirects: return "The address leads around in circles."
        case .badServerResponse: return "The server sent something that makes no sense."
        case .unsupportedURL, .badURL: return "This is not an address XDM can download from."
        case .secureConnectionFailed: return "A secure connection to the server could not be made."
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            return "The server's certificate is not valid, so nobody can say who it really is."
        default: return "Network error: \(error.localizedDescription)"
        }
    }
}

enum FreeSpace {
    static func available(at url: URL) -> Int64? {
        let folder = url.deletingLastPathComponent()
        #if os(macOS)
        // Counts space macOS will free on demand, matching what Finder shows.
        if let n = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, n > 0 { return n }
        #endif
        return (try? FileManager.default.attributesOfFileSystem(forPath: folder.path))?[.systemFreeSize].flatMap { ($0 as? NSNumber)?.int64Value }
    }
}
