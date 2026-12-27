import Foundation

/// Moves data with URLSession, for everything libcurl cannot do. See `Roads`.
///
/// Every instance owns a private session on purpose. Requests that share one are multiplexed over a single HTTP/2
/// connection, which would quietly turn "8 connections" into one; separate sessions never share.
final class SessionTransport: NSObject, HTTPTransport, URLSessionDataDelegate, @unchecked Sendable {
    private let queue: DispatchQueue
    private let limiter: RateLimiter?
    private let patience: TimeInterval
    private var session: URLSession!
    /// Separate from the owner's, because a speed limit keeps it waiting.
    private let arrivals: DispatchQueue
    private var task: URLSessionDataTask?
    private var handler: HTTPHandler?
    private var lastSign = DispatchTime.now()
    private var isWatching = false

    init(queue: DispatchQueue, limiter: RateLimiter?, patience: TimeInterval) {
        self.queue = queue
        self.limiter = limiter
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

    func start(_ request: URLRequest, handler: HTTPHandler) {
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

    /// A session keeps its delegate alive until then.
    func invalidate() {
        cancel()
        session.invalidateAndCancel()
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil) // the owner looks at it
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
            if handler.response(http), dataTask === task { return true }
            if dataTask === task { cancel() }
            return false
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
