import Foundation

/// Everything needed to repeat a request the way the browser made it.
public struct HTTPContext: Codable, Equatable, Sendable {
    public var headers: [String: String]
    public var jar: CookieJar
    /// The site the headers were captured for. A sign-in header is not sent to any other.
    public var host: String?

    public init(headers: [String: String] = [:], jar: CookieJar = CookieJar()) {
        // These are owned by the transport or by the jar; copying the browser's would break ranges or leak cookies.
        let owned: Set<String> = ["cookie", "range", "host", "content-length", "connection", "accept-encoding",
                                  "if-range", "if-none-match", "if-modified-since", "transfer-encoding", "te", "upgrade"]
        self.headers = headers.filter { !owned.contains($0.key.lowercased()) && !$0.key.hasPrefix(":") }
        self.jar = jar
    }

    public static let defaultUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36"

    func request(for url: URL, range: Range<Int64>? = nil, openEnded: Bool = false) -> URLRequest {
        var target = url, authorization: String?
        // URLSession drops credentials embedded in the address, so turn them into a header.
        if var parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let user = parts.user {
            authorization = "Basic " + Data("\(user):\(parts.password ?? "")".utf8).base64EncodedString()
            parts.user = nil
            parts.password = nil
            target = parts.url ?? url
        }
        var request = URLRequest(url: target, cachePolicy: .reloadIgnoringLocalCacheData)
        let isHome = host == nil || host == target.host?.lowercased()
        for (name, value) in headers where isHome || name.lowercased() != "authorization" { request.setValue(value, forHTTPHeaderField: name) }
        if request.value(forHTTPHeaderField: "User-Agent") == nil {
            request.setValue(Self.defaultUserAgent, forHTTPHeaderField: "User-Agent")
        }
        if let authorization, request.value(forHTTPHeaderField: "Authorization") == nil {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        // Compressed transfer would make byte offsets meaningless.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue(jar.header(for: target), forHTTPHeaderField: "Cookie")
        if let range {
            request.setValue("bytes=\(range.lowerBound)-\(openEnded ? "" : String(range.upperBound - 1))", forHTTPHeaderField: "Range")
        }
        return request
    }
}

/// One TCP connection.
///
/// Every instance owns a private URLSession on purpose. Requests that share a session are multiplexed
/// over a single HTTP/2 connection, which would quietly turn "8 connections" into one; separate
/// sessions never share. The owner's queue, given at init, guards everything here and runs the handlers.
final class HTTPConnection: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Handler {
        /// Return false to drop the response.
        var response: (HTTPURLResponse) -> Bool
        var data: (Data) -> Void
        /// Not called after `cancel()`.
        var finish: (Error?) -> Void
    }

    private let queue: DispatchQueue
    private let limiter: RateLimiter?
    private let patience: TimeInterval
    private var session: URLSession!
    /// Separate from the owner's, because a speed limit keeps it waiting.
    private let arrivals: DispatchQueue
    private var task: URLSessionDataTask?
    private var handler: Handler?
    private(set) var jar: CookieJar
    private var lastSign = DispatchTime.now()
    private var isWatching = false

    /// - Parameter patience: for how many seconds a server may be silent.
    init(queue: DispatchQueue, limiter: RateLimiter?, jar: CookieJar = CookieJar(), patience: TimeInterval = 30) {
        self.queue = queue
        self.limiter = limiter
        self.jar = jar
        self.patience = patience
        arrivals = DispatchQueue(label: "xdm.arrivals", qos: queue.qos)
        super.init()
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        let delegateQueue = OperationQueue()
        delegateQueue.maxConcurrentOperationCount = 1
        delegateQueue.underlyingQueue = arrivals
        session = URLSession(configuration: config, delegate: self, delegateQueue: delegateQueue)
    }

    func start(_ request: URLRequest, handler: Handler) {
        cancel()
        self.handler = handler
        var request = request
        request.timeoutInterval = 7 * 24 * 3600 // see watch()
        task = session.dataTask(with: request)
        lastSign = .now()
        watch()
        task?.resume()
    }

    /// Ends a request on which the server has gone silent. The clock of URLSession would not do: it also runs
    /// while the speed limit holds the connection back.
    private func watch() {
        guard !isWatching else { return }
        isWatching = true
        queue.asyncAfter(deadline: lastSign + patience) { [weak self] in
            guard let self else { return }
            isWatching = false
            guard task != nil else { return }
            if .now() < lastSign + patience { return watch() }
            let handler = handler
            cancel()
            handler?.finish(URLError(.timedOut))
        }
    }

    func cancel() {
        handler = nil
        task?.cancel()
        task = nil
    }

    /// Must be called once the connection is no longer needed; a session keeps its delegate alive until then.
    func invalidate() {
        cancel()
        session.invalidateAndCancel()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(queue.sync { follow(response, from: task.originalRequest, to: newRequest) })
    }

    private func follow(_ response: HTTPURLResponse, from original: URLRequest?, to newRequest: URLRequest) -> URLRequest? {
        guard let original, let target = newRequest.url, ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return nil }
        lastSign = .now()
        jar.absorb(response)
        var next = newRequest
        for (name, value) in original.allHTTPHeaderFields ?? [:] where name.lowercased() != "host" {
            next.setValue(value, forHTTPHeaderField: name)
        }
        // Secrets stay with the site they belong to.
        next.setValue(jar.header(for: target), forHTTPHeaderField: "Cookie")
        if original.url?.host?.lowercased() != target.host?.lowercased() || original.url?.scheme != target.scheme && target.scheme == "http" {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        let isWanted = queue.sync { () -> Bool in
            guard dataTask === task, let handler, let http = response as? HTTPURLResponse else { return false }
            lastSign = .now()
            #if !canImport(Darwin)
            // Linux Foundation also reports a proxy's bare "200 Connection established". The real answer follows.
            if http.statusCode == 200, http.allHeaderFields.isEmpty { return true }
            #endif
            return handler.response(http) && dataTask === task
        }
        completionHandler(isWanted ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        var rest = data
        while !rest.isEmpty {
            // A Mac hands over up to 4 MB at once. Under a limit they are passed on bit by bit, so that progress is steady.
            let limit = limiter?.bytesPerSecond ?? 0, piece = limit > 0 ? rest.prefix(Int(max(16 << 10, limit / 4))) : rest
            rest = rest.dropFirst(piece.count)
            let goesOn = queue.sync { () -> Bool in
                guard dataTask === task, let handler else { return false }
                lastSign = .now()
                handler.data(piece)
                limiter?.note(piece.count)
                return dataTask === task
            }
            guard goesOn else { return }
            // URLSession reads on once this returns. Nothing else holds a connection back: a suspended task goes on
            // receiving at full speed. The steps are short so that a new limit, or the end of the task, is noticed soon.
            while let pause = limiter?.pause, pause > 0, queue.sync(execute: { lastSign = .now(); return dataTask === task }) {
                Thread.sleep(forTimeInterval: min(pause, 0.2))
            }
        }
    }

    func urlSession(_ session: URLSession, task finished: URLSessionTask, didCompleteWithError error: Error?) {
        queue.sync {
            guard finished === task, let handler else { return }
            self.handler = nil
            task = nil
            handler.finish(error)
        }
    }
}

/// Fetches small resources and media fragments whole, on one reusable connection.
/// Runs one request at a time.
final class HTTPFetcher: @unchecked Sendable {
    typealias Result = (data: Data, response: HTTPURLResponse)

    /// Lives on `queue`, so cancelling before, during or after the request is always observed.
    private final class Operation: @unchecked Sendable {
        var isCancelled = false
        var end: ((Swift.Result<Result, Error>) -> Void)?
    }

    private let queue = DispatchQueue(label: "xdm.fetch")
    private let connection: HTTPConnection
    private let context: HTTPContext

    init(context: HTTPContext, limiter: RateLimiter? = nil) {
        self.context = context
        connection = HTTPConnection(queue: queue, limiter: limiter, jar: context.jar)
    }

    deinit { connection.invalidate() }

    /// Returns the whole body, or hands it on piece by piece if `onData` is given and then returns none of it.
    /// Less than `range` comes back if the resource is shorter than that.
    /// - Parameter timeout: how long the entire transfer may take. A silent connection times out regardless.
    func fetch(_ url: URL, range: Range<Int64>? = nil, limit: Int = 512 << 20, timeout: TimeInterval? = nil,
               onData: (@Sendable (Data) throws -> Void)? = nil) async throws -> Result {
        let operation = Operation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    if operation.isCancelled { return continuation.resume(throwing: CancellationError()) }
                    let connection = connection
                    var body = Data(), head: HTTPURLResponse?, position: Int64 = 0, wanted: Range<Int64>?
                    operation.end = { result in
                        operation.end = nil
                        connection.cancel()
                        continuation.resume(with: result)
                    }
                    connection.start(context.request(for: url, range: range), handler: .init(
                        response: { response in
                            head = response
                            guard (200..<300).contains(response.statusCode) else {
                                operation.end?(.failure(HTTPStatusError(status: response.statusCode, retryAfter: response.retryAfter)))
                                return false
                            }
                            // A server without range support answers 200 with the whole file.
                            wanted = response.statusCode == 200 ? range : nil
                            return true
                        },
                        data: { data in
                            var piece = data
                            if let wanted {
                                let from = min(max(0, wanted.lowerBound - position), Int64(data.count))
                                let to = min(max(0, wanted.upperBound - position), Int64(data.count))
                                piece = data.dropFirst(Int(from)).prefix(Int(max(0, to - from)))
                            }
                            position += Int64(data.count)
                            if let onData {
                                do { try onData(piece) } catch { operation.end?(.failure(error)); return }
                            } else {
                                body.append(piece)
                            }
                            if let wanted, position >= wanted.upperBound, let head { operation.end?(.success((body, head))); return }
                            if position > Int64(limit) {
                                operation.end?(.failure(XDMError(.invalid, "The server sent far more data than expected.")))
                            }
                        },
                        finish: { error in
                            if let error { operation.end?(.failure(error)); return }
                            guard let head else { operation.end?(.failure(URLError(.badServerResponse))); return }
                            let expected = head.isIdentityEncoded ? head.expectedContentLength : -1
                            if position < expected { operation.end?(.failure(URLError(.networkConnectionLost))); return }
                            operation.end?(.success((body, head)))
                        }))
                    if let timeout {
                        queue.asyncAfter(deadline: .now() + timeout) { operation.end?(.failure(URLError(.timedOut))) }
                    }
                }
            }
        } onCancel: {
            queue.async {
                operation.isCancelled = true
                operation.end?(.failure(CancellationError()))
            }
        }
    }
}

struct HTTPStatusError: Error, Equatable {
    let status: Int
    var retryAfter: TimeInterval?
}

extension HTTPURLResponse {
    func header(_ name: String) -> String? { value(forHTTPHeaderField: name) }

    var retryAfter: TimeInterval? { header("Retry-After").flatMap(Double.init).flatMap { $0 >= 0 ? min($0, 60) : nil } }

    var isIdentityEncoded: Bool {
        guard let encoding = header("Content-Encoding")?.trimmingCharacters(in: .whitespaces).lowercased() else { return true }
        return encoding.isEmpty || encoding == "identity"
    }

    /// Parses `Content-Range: bytes 0-99/1234`. `total` is nil for `*`.
    var contentRange: (start: Int64, end: Int64, total: Int64?)? {
        guard let value = header("Content-Range")?.trimmingCharacters(in: .whitespaces).lowercased(), value.hasPrefix("bytes") else { return nil }
        let parts = value.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " =")).split(separator: "/")
        guard parts.count == 2 else { return nil }
        let bounds = parts[0].split(separator: "-").compactMap { Int64($0.trimmingCharacters(in: .whitespaces)) }
        guard bounds.count == 2, bounds[0] <= bounds[1], bounds[1] < .max else { return nil }
        return (bounds[0], bounds[1], Int64(parts[1].trimmingCharacters(in: .whitespaces)))
    }
}
