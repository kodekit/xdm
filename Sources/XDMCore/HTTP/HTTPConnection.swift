import Foundation
#if canImport(CFNetwork)
import CFNetwork
#endif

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

/// What a connection tells its owner, on the owner's queue.
struct HTTPHandler {
    /// Return false to drop the response. Nothing else follows then.
    var response: (HTTPURLResponse) -> Bool
    /// The data is only valid during the call.
    var data: (Data) -> Void
    /// Not called after `cancel()`.
    var finish: (Error?) -> Void
}

/// Moves the bytes of one request at a time and leaves redirects to its owner. Everything happens on the owner's queue.
protocol HTTPTransport: AnyObject {
    /// Replaces a request that is still running.
    func start(_ request: URLRequest, handler: HTTPHandler)
    func cancel()
    func invalidate()
}

/// One connection of a download. It follows redirects, keeps every site's cookies apart and picks the way the data takes.
///
/// The owner's queue, given at init, guards everything here and runs the handlers.
final class HTTPConnection: @unchecked Sendable {
    enum Road: Sendable { case curl, session }

    private let queue: DispatchQueue
    private let limiter: RateLimiter?
    private let patience: TimeInterval
    private let loop: CurlLoop
    private var transport: (road: Road, HTTPTransport)?
    private var handler: HTTPHandler?
    private var hops = 0
    private(set) var jar: CookieJar

    /// - Parameter patience: for how many seconds a server may be silent.
    init(queue: DispatchQueue, limiter: RateLimiter?, jar: CookieJar = CookieJar(), patience: TimeInterval = 30, loop: CurlLoop = .shared) {
        self.queue = queue
        self.limiter = limiter
        self.jar = jar
        self.patience = patience
        self.loop = loop
    }

    func start(_ request: URLRequest, handler: HTTPHandler) {
        self.handler = handler
        hops = 0
        send(request, by: request.url.map(Roads.road) ?? .curl)
    }

    func cancel() {
        handler = nil
        transport?.1.cancel()
    }

    /// Must be called once the connection is no longer needed.
    func invalidate() {
        handler = nil
        transport?.1.invalidate()
        transport = nil
    }

    private func send(_ request: URLRequest, by road: Road) {
        if transport?.road != road {
            transport?.1.invalidate()
            transport = (road, road == .curl ? CurlTransport(queue: queue, limiter: limiter, patience: patience, loop: loop)
                : SessionTransport(queue: queue, limiter: limiter, patience: patience))
        }
        guard let handler, let transport = transport?.1 else { return }
        transport.start(request, handler: HTTPHandler(response: { [weak self] response in
            guard let self, self.handler != nil else { return false }
            if let next = follow(response, from: request) {
                hops += 1
                if hops > 20 { fail(URLError(.httpTooManyRedirects)) } else { send(next, by: next.url.map(Roads.road) ?? road) }
                return false
            }
            if Roads.isWorthAnotherTry(request.url, by: road, status: response.statusCode) { send(request, by: .session); return false }
            Roads.note(request.url, by: road, status: response.statusCode)
            return handler.response(response)
        }, data: handler.data, finish: { [weak self] error in
            guard let self, self.handler != nil else { return }
            if let error, Roads.isWorthAnotherTry(request.url, by: road, error: error) { return send(request, by: .session) }
            fail(error)
        }))
    }

    private func fail(_ error: Error?) {
        let handler = handler
        cancel()
        handler?.finish(error)
    }

    /// The request a redirect asks for.
    private func follow(_ response: HTTPURLResponse, from request: URLRequest) -> URLRequest? {
        guard [301, 302, 303, 307, 308].contains(response.statusCode), let place = response.header("Location"), let url = request.url,
              let target = URL(lenient: place, relativeTo: url), ["http", "https"].contains(target.scheme?.lowercased() ?? "") else { return nil }
        jar.absorb(response)
        var next = request
        next.url = target
        // Secrets stay with the site they belong to.
        next.setValue(jar.header(for: target), forHTTPHeaderField: "Cookie")
        if url.host?.lowercased() != target.host?.lowercased() || url.scheme != target.scheme && target.scheme == "http" {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        return next
    }
}

/// Which way to take to a server. The small one is libcurl. URLSession is for networks with a proxy, whose settings
/// and passwords only the system knows, and for servers that turn curl away because of how it introduces itself.
enum Roads {
    private static let known = Locked<[String: HTTPConnection.Road]>([:])
    /// Lets tests, whose servers do not speak TLS, take part.
    static let isForAll = Locked(false)

    static func road(to url: URL) -> HTTPConnection.Road {
        if let road = url.host.flatMap({ host in known.with { $0[host.lowercased()] } }), road == .session { return .session }
        return SystemProxy.applies(to: url) ? .session : .curl
    }

    static func isWorthAnotherTry(_ url: URL?, by road: HTTPConnection.Road, status: Int) -> Bool {
        [403, 406, 429, 503].contains(status) && isUndecided(url, road)
    }

    static func isWorthAnotherTry(_ url: URL?, by road: HTTPConnection.Road, error: Error) -> Bool {
        guard let code = (error as? URLError)?.code else { return false }
        return [.secureConnectionFailed, .serverCertificateUntrusted].contains(code) && isUndecided(url, road)
    }

    private static func isUndecided(_ url: URL?, _ road: HTTPConnection.Road) -> Bool {
        guard road == .curl, let url, let host = url.host?.lowercased(), url.scheme?.lowercased() == "https" || isForAll.current else { return false }
        return known.with { $0[host] == nil }
    }

    static func note(_ url: URL?, by road: HTTPConnection.Road, status: Int) {
        guard (200..<300).contains(status), let host = url?.host?.lowercased() else { return }
        known.with { if $0[host] == nil { $0[host] = road } }
    }

    static func forgetAll() { known.with { $0 = [:] } }
}

/// The proxy settings of the Mac.
enum SystemProxy {
    static func applies(to url: URL) -> Bool {
        #if canImport(Darwin)
        guard let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue(),
              let proxies = CFNetworkCopyProxiesForURL(url as CFURL, settings).takeRetainedValue() as? [[String: Any]],
              let kind = proxies.first?[kCFProxyTypeKey as String] as? String else { return false }
        return kind != kCFProxyTypeNone as String
        #else
        return false // libcurl reads the usual variables
        #endif
    }
}

extension URL {
    /// Also reads addresses with characters in them that should have been escaped, as servers send them.
    init?(lenient text: String, relativeTo base: URL? = nil) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text, relativeTo: base) { self = url.absoluteURL; return }
        let allowed = CharacterSet(charactersIn: "!#$%&'()*+,-./:;=?@_~").union(.alphanumerics.intersection(CharacterSet(charactersIn: "\0"..."\u{7f}")))
        guard let escaped = text.addingPercentEncoding(withAllowedCharacters: allowed), let url = URL(string: escaped, relativeTo: base) else { return nil }
        self = url.absoluteURL
    }
}

struct HTTPStatusError: Error, Equatable {
    let status: Int
    var retryAfter: TimeInterval?
}

extension HTTPURLResponse {
    func header(_ name: String) -> String? { value(forHTTPHeaderField: name) }

    /// How much data was announced.
    var length: Int64? { header("Content-Length").flatMap { Int64($0) }.flatMap { $0 >= 0 ? $0 : nil } }

    /// Such as `video/mp4`, without the details after it.
    var contentType: String? {
        header("Content-Type")?.split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.flatMap { $0.isEmpty ? nil : $0 }
    }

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
