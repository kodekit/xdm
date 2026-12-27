import Foundation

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

    init(context: HTTPContext, limiter: RateLimiter? = nil, loop: CurlLoop = .shared) {
        self.context = context
        connection = HTTPConnection(queue: queue, limiter: limiter, jar: context.jar, loop: loop)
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
                            let expected = head.isIdentityEncoded ? head.length ?? -1 : -1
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
