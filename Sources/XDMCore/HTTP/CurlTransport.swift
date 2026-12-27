import CCurl
import Foundation

/// Moves data with the libcurl that is part of macOS. It takes a fraction of the memory URLSession needs, because
/// what arrives goes from one small buffer straight to its receiver.
final class CurlTransport: HTTPTransport {
    private let queue: DispatchQueue
    private let limiter: RateLimiter?
    private let patience: TimeInterval
    private let loop: CurlLoop
    private var transfer: CurlTransfer?

    init(queue: DispatchQueue, limiter: RateLimiter?, patience: TimeInterval, loop: CurlLoop) {
        self.queue = queue
        self.limiter = limiter
        self.patience = patience
        self.loop = loop
    }

    func start(_ request: URLRequest, handler: HTTPHandler) {
        cancel()
        let transfer = CurlTransfer(request, queue: queue, limiter: limiter, patience: patience, handler: handler)
        self.transfer = transfer
        loop.add(transfer)
    }

    func cancel() {
        guard let transfer else { return }
        self.transfer = nil
        transfer.handler = nil
        loop.remove(transfer)
    }

    func invalidate() { cancel() }
}

/// Runs any number of transfers on one thread, which exists only while there is something to do.
///
/// Every request is made with HTTP/1.1 and so has a connection of its own; over HTTP/2 the "8 connections" of a
/// download would quietly become one. Connections stay open for the next request to the same server.
final class CurlLoop: @unchecked Sendable {
    /// For small things. A download has a loop of its own, so that a slow disk holds up nothing else.
    static let shared = CurlLoop(name: "xdm.fetch", quality: .userInitiated, rest: 20)

    private struct State {
        /// There exactly while the thread runs.
        var multi: UnsafeMutableRawPointer?
        var added: [CurlTransfer] = []
        var removed: [CurlTransfer] = []
    }

    private let state = Locked(State())
    private let name: String
    private let quality: QualityOfService
    private let rest: TimeInterval

    /// - Parameter rest: for how many seconds unused connections are kept.
    init(name: String = "xdm.transfer", quality: QualityOfService = .utility, rest: TimeInterval = 5) {
        self.name = name
        self.quality = quality
        self.rest = rest
    }

    var isRunning: Bool { state.with { $0.multi != nil } }

    private static let isReady: Bool = curl_global_init(Int(CURL_GLOBAL_ALL)) == CURLE_OK

    func add(_ transfer: CurlTransfer) {
        _ = Self.isReady
        state.with { s in
            s.added.append(transfer)
            if let multi = s.multi { curl_multi_wakeup(multi); return }
            s.multi = curl_multi_init()
            let thread = Thread { [self] in run() }
            thread.name = name
            thread.qualityOfService = quality
            thread.start()
        }
    }

    func remove(_ transfer: CurlTransfer) {
        state.with { s in
            guard let multi = s.multi else { return }
            s.removed.append(transfer)
            curl_multi_wakeup(multi)
        }
    }

    private func run() {
        guard let multi = state.with({ $0.multi }) else { return }
        var running: [UnsafeMutableRawPointer: CurlTransfer] = [:], lastUse = Clock.now
        while emptyingPool({ step(multi, &running, &lastUse) }) {}
        curl_multi_cleanup(multi)
    }

    /// - Returns: false once the thread is no longer needed.
    private func step(_ multi: UnsafeMutableRawPointer, _ running: inout [UnsafeMutableRawPointer: CurlTransfer], _ lastUse: inout TimeInterval) -> Bool {
        let isIdle = running.isEmpty && Clock.now - lastUse > rest
        let (added, removed, isOver) = state.with { s -> ([CurlTransfer], [CurlTransfer], Bool) in
            defer { s.added = []; s.removed = [] }
            let isOver = isIdle && s.added.isEmpty
            if isOver { s.multi = nil }
            return (s.added, s.removed, isOver)
        }
        if isOver { return false }

        for transfer in added {
            guard let easy = transfer.prepare() else { transfer.end(URLError(.badURL)); continue }
            running[easy] = transfer
            curl_multi_add_handle(multi, easy)
        }
        func drop(_ transfer: CurlTransfer) {
            guard let easy = transfer.easy, running.removeValue(forKey: easy) != nil else { return }
            curl_multi_remove_handle(multi, easy)
            transfer.clean()
        }
        removed.forEach(drop)

        var count: Int32 = 0
        for transfer in running.values { transfer.goOn() }
        curl_multi_perform(multi, &count)
        while let message = curl_multi_info_read(multi, &count) {
            guard message.pointee.msg == CURLMSG_DONE, let transfer = running[message.pointee.easy_handle] else { continue }
            let error = CurlTransfer.error(message.pointee.data.result)
            drop(transfer)
            transfer.end(error)
        }

        var pause = 1.0
        for transfer in Array(running.values) {
            let wait = transfer.wait
            if wait <= 0 {
                drop(transfer)
                transfer.end(URLError(.timedOut))
            } else { pause = min(pause, wait) }
        }
        if !running.isEmpty { lastUse = Clock.now }
        curl_multi_poll(multi, nil, 0, Int32(max(1, pause * 1000)), nil)
        return true
    }
}

/// One request. The handler belongs to the owner's queue, everything else to the thread of the loop.
final class CurlTransfer: @unchecked Sendable {
    var handler: HTTPHandler?
    private let request: URLRequest
    private let queue: DispatchQueue
    private let limiter: RateLimiter?
    private let patience: TimeInterval

    private(set) var easy: UnsafeMutableRawPointer?
    private var headers: UnsafeMutablePointer<curl_slist>?
    private var status = 0
    private var fields: [String: String] = [:]
    private var lastField: String?
    private var hasAnswered = false
    private var lastSign = Clock.now
    /// Until then the speed limit holds this connection back.
    private var pausedUntil: TimeInterval?

    init(_ request: URLRequest, queue: DispatchQueue, limiter: RateLimiter?, patience: TimeInterval, handler: HTTPHandler) {
        self.request = request
        self.queue = queue
        self.limiter = limiter
        self.patience = patience
        self.handler = handler
    }

    func prepare() -> UnsafeMutableRawPointer? {
        guard let address = request.url?.absoluteString, let easy = curl_easy_init() else { return nil }
        self.easy = easy
        lastSign = Clock.now
        xdm_set_text(easy, CURLOPT_URL, address)
        xdm_set_basics(easy, Int(patience) + 1)
        #if os(Linux)
        if let file = Self.trusted { xdm_set_text(easy, CURLOPT_CAINFO, file) }
        #endif
        for (name, value) in (request.allHTTPHeaderFields ?? [:]).sorted(by: { $0.key < $1.key }) {
            let line = "\(name): \(value)".filter { !$0.isNewline }
            headers = curl_slist_append(headers, value.isEmpty ? "\(name);" : line)
        }
        xdm_set_headers(easy, headers)
        let context = Unmanaged.passUnretained(self).toOpaque()
        xdm_set_receivers(easy, { text, size, count, context in
            Unmanaged<CurlTransfer>.fromOpaque(context!).takeUnretainedValue().received(line: UnsafeRawBufferPointer(start: text, count: size * count)) ? size * count : 0
        }, { bytes, size, count, context in
            Unmanaged<CurlTransfer>.fromOpaque(context!).takeUnretainedValue().received(bytes!, size * count)
        }, context)
        return easy
    }

    #if os(Linux)
    private static let trusted = ["CURL_CA_BUNDLE", "SSL_CERT_FILE"].lazy.compactMap { ProcessInfo.processInfo.environment[$0] }.first
    #endif

    func clean() {
        curl_easy_cleanup(easy)
        curl_slist_free_all(headers)
        (easy, headers) = (nil, nil)
    }

    /// Seconds until this transfer needs attention again; zero if the server has been silent for too long.
    var wait: TimeInterval { max(0, pausedUntil.map { max(0.001, $0 - Clock.now) } ?? lastSign + patience - Clock.now) }

    /// Continues after a pause made for the speed limit.
    func goOn() {
        guard let until = pausedUntil, until <= Clock.now else { return }
        pausedUntil = nil
        lastSign = Clock.now
        curl_easy_pause(easy, CURLPAUSE_CONT)
    }

    // MARK: What the server sends

    private func received(line bytes: UnsafeRawBufferPointer) -> Bool {
        lastSign = Clock.now
        let text = (String(validatingUTF8: bytes.map { CChar(bitPattern: $0) } + [0]) ?? String(bytes: bytes, encoding: .isoLatin1) ?? "")
        let line = text.trimmingCharacters(in: .newlines)
        if hasAnswered { return true } // after the body
        if line.isEmpty { return status < 200 ? true : answer() } // before that, only a sign that the answer will take longer
        if line.hasPrefix("HTTP/") {
            status = line.split(separator: " ").dropFirst().first.flatMap { Int($0) } ?? 0
            fields = [:]
        } else if line.first == " " || line.first == "\t" {
            if let lastField { fields[lastField]? += " " + line.trimmingCharacters(in: .whitespaces) }
        } else if let colon = line.firstIndex(of: ":") {
            let written = line[..<colon].trimmingCharacters(in: .whitespaces), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let name = fields.keys.first { $0.caseInsensitiveCompare(written) == .orderedSame } ?? written
            fields[name] = fields[name].map { $0 + ", " + value } ?? value
            lastField = name
        }
        return true
    }

    private func answer() -> Bool {
        hasAnswered = true
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: fields) else { return false }
        return queue.sync {
            guard let handler else { return false }
            if handler.response(response), self.handler != nil { return true }
            self.handler = nil
            return false
        }
    }

    private func received(_ bytes: UnsafeMutablePointer<CChar>, _ count: Int) -> Int {
        lastSign = Clock.now
        if let pause = limiter?.pause, pause > 0 {
            pausedUntil = lastSign + min(pause, 0.5) // not longer, so that a new limit is noticed soon
            return Int(CURL_WRITEFUNC_PAUSE)
        }
        // Valid only during this call. Every receiver writes it down or copies it at once.
        let data = Data(bytesNoCopy: bytes, count: count, deallocator: .none)
        let goesOn = queue.sync { () -> Bool in
            handler?.data(data)
            return handler != nil
        }
        limiter?.note(count)
        return goesOn ? count : 0
    }

    func end(_ error: Error?) {
        queue.sync {
            guard let handler else { return }
            self.handler = nil
            handler.finish(error)
        }
    }

    static func error(_ code: CURLcode) -> Error? {
        switch code {
        case CURLE_OK: return nil
        case CURLE_UNSUPPORTED_PROTOCOL: return URLError(.unsupportedURL)
        case CURLE_URL_MALFORMAT: return URLError(.badURL)
        case CURLE_COULDNT_RESOLVE_HOST, CURLE_COULDNT_RESOLVE_PROXY: return URLError(.cannotFindHost)
        case CURLE_COULDNT_CONNECT: return URLError(.cannotConnectToHost)
        case CURLE_OPERATION_TIMEDOUT: return URLError(.timedOut)
        case CURLE_SSL_CONNECT_ERROR, CURLE_SSL_CIPHER, CURLE_SSL_ENGINE_INITFAILED: return URLError(.secureConnectionFailed)
        case CURLE_PEER_FAILED_VERIFICATION, CURLE_SSL_ISSUER_ERROR: return URLError(.serverCertificateUntrusted)
        case CURLE_WEIRD_SERVER_REPLY, CURLE_BAD_CONTENT_ENCODING: return URLError(.badServerResponse)
        default: return URLError(.networkConnectionLost)
        }
    }
}

/// Seconds that pass evenly, whatever happens to the date.
enum Clock { static var now: TimeInterval { ProcessInfo.processInfo.systemUptime } }

/// Threads of our own do not give back temporary Objective-C objects by themselves.
private func emptyingPool<Result>(_ body: () -> Result) -> Result {
    #if canImport(Darwin)
    return autoreleasepool(invoking: body)
    #else
    return body()
    #endif
}
