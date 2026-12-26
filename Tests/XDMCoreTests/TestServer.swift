import Foundation
@testable import XDMCore

/// A tiny HTTP/1.1 server that can misbehave on demand, so the engine is tested against the servers
/// it will really meet: throttled, flaky, connection-limited, range-less, expiring.
final class TestServer: @unchecked Sendable {
    struct Request {
        let method: String, path: String, query: String, headers: [String: String]
        /// Counts accepted sockets, so a test can prove how many TCP connections were used.
        let connection: Int
        let number: Int
        var range: (from: Int, to: Int?)? {
            guard let value = headers["range"], value.hasPrefix("bytes=") else { return nil }
            let parts = value.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false)
            guard let from = Int(parts[0]) else { return nil }
            return (from, parts.count > 1 ? Int(parts[1]) : nil)
        }
    }

    struct Serving {
        var ranges = true
        var headers: [String: String] = [:]
        /// Bytes per second for each connection, like a host that caps every stream.
        var rate: Int?
        /// Cut the connection after this many body bytes, for the first `cuts` responses.
        var cutAfter: Int?
        var cuts = Int.max
        /// Refuse additional simultaneous downloads with this status.
        var maximumActive: Int?
        var refusal = 503
        /// Omit Content-Length and use chunked encoding.
        var chunked = false
    }

    final class Response {
        fileprivate let fd: Int32
        fileprivate(set) var keepAlive = true
        fileprivate init(_ fd: Int32) { self.fd = fd }

        @discardableResult
        func write(_ data: Data) -> Bool {
            data.withUnsafeBytes { buffer in
                var sent = 0
                while sent < buffer.count {
                    let n = Foundation.send(fd, buffer.baseAddress! + sent, buffer.count - sent, Int32(noSignal))
                    if n <= 0 { return false }
                    sent += n
                }
                return true
            }
        }
        func head(_ status: Int, _ headers: [String: String]) {
            var text = "HTTP/1.1 \(status) X\r\n"
            for (k, v) in headers { text += "\(k): \(v)\r\n" }
            write(Data((text + "\r\n").utf8))
        }
        func send(_ status: Int, _ headers: [String: String] = [:], _ body: Data = Data()) {
            head(status, headers.merging(["Content-Length": "\(body.count)"]) { a, _ in a })
            write(body)
        }
        func send(_ status: Int, _ type: String, _ text: String) { send(status, ["Content-Type": type], Data(text.utf8)) }
        func hangUp() { keepAlive = false; shutdown(fd, Int32(SHUT_RDWR)) }
    }

    #if os(Linux)
    static let noSignal = Int(MSG_NOSIGNAL)
    #else
    static let noSignal = 0
    #endif

    private let listener: Int32
    let port: UInt16
    private let lock = NSLock()
    private var routes: [String: (Request, Response) -> Void] = [:]
    private(set) var connections = 0
    private(set) var requests: [Request] = []
    private var active: [String: Int] = [:]
    private var peak: [String: Int] = [:]
    private var cutsDone: [String: Int] = [:]
    private var bytes: [String: Int] = [:]

    init() {
        #if os(Linux)
        let fd = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        #endif
        listener = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, 4)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { p in
                precondition(bind(fd, p, size) == 0)
                getsockname(fd, p, &size)
            }
        }
        port = UInt16(bigEndian: address.sin_port)
        listen(fd, 128)
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { return }
                var on: Int32 = 1
                #if !os(Linux)
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                #endif
                setsockopt(client, Int32(IPPROTO_TCP), TCP_NODELAY, &on, 4)
                guard let self else { close(client); return }
                self.lock.lock()
                self.connections += 1
                let id = self.connections
                self.lock.unlock()
                let thread = Thread { [weak self] in self?.handle(client, id); close(client) }
                thread.qualityOfService = .userInteractive // otherwise macOS may stretch its short pauses by 75 ms
                thread.start()
            }
        }
    }

    deinit { shutdown(listener, Int32(SHUT_RDWR)); close(listener) }

    func url(_ path: String) -> URL { URL(string: "http://127.0.0.1:\(port)\(path)")! }
    func route(_ path: String, _ handler: @escaping (Request, Response) -> Void) { lock.lock(); routes[path] = handler; lock.unlock() }
    func peakActive(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return peak[path] ?? 0 }
    /// Bytes of a file that the network has taken so far.
    func sent(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return bytes[path] ?? 0 }
    func count(_ path: String) -> Int { lock.lock(); defer { lock.unlock() }; return requests.filter { $0.path == path }.count }
    func seen(_ path: String) -> [Request] { lock.lock(); defer { lock.unlock() }; return requests.filter { $0.path == path } }

    /// Serves `content` like a file server with the given quirks.
    func file(_ path: String, _ content: Data, _ serving: Serving = Serving()) {
        route(path) { [unowned self] request, response in
            lock.lock()
            active[path, default: 0] += 1
            let now = active[path]!
            if let limit = serving.maximumActive, now > limit {
                active[path]! -= 1
                lock.unlock()
                return response.send(serving.refusal, ["Content-Type": "text/plain"], Data("busy".utf8))
            }
            peak[path] = max(peak[path] ?? 0, now)
            let cutHere = serving.cutAfter != nil && cutsDone[path, default: 0] < serving.cuts
            if cutHere { cutsDone[path, default: 0] += 1 }
            lock.unlock()
            defer { lock.lock(); active[path]! -= 1; lock.unlock() }

            var headers = ["Content-Type": "application/octet-stream"].merging(serving.headers) { $1 }
            var body = content
            if serving.ranges, let range = request.range {
                guard range.from < content.count else {
                    return response.send(416, ["Content-Range": "bytes */\(content.count)"])
                }
                let end = min(range.to ?? content.count - 1, content.count - 1)
                body = content.subdata(in: range.from..<end + 1)
                headers["Content-Range"] = "bytes \(range.from)-\(end)/\(content.count)"
                headers["Content-Length"] = "\(body.count)"
                response.head(206, headers)
            } else if serving.chunked {
                headers["Transfer-Encoding"] = "chunked"
                response.head(200, headers)
            } else {
                headers["Content-Length"] = "\(body.count)"
                response.head(200, headers)
            }
            let stop = cutHere ? min(serving.cutAfter!, body.count) : body.count
            let step = serving.rate.map { max($0 / 50, 256) } ?? 64 << 10
            var sent = 0, pace = Pace()
            while sent < stop {
                let piece = body.subdata(in: sent..<min(sent + step, stop))
                if serving.chunked { response.write(Data("\(String(piece.count, radix: 16))\r\n".utf8)) }
                guard response.write(piece) else { return response.hangUp() }
                if serving.chunked { response.write(Data("\r\n".utf8)) }
                sent += piece.count
                lock.lock(); bytes[path, default: 0] += piece.count; lock.unlock()
                if let rate = serving.rate { pace.wait(Double(piece.count) / Double(rate)) }
            }
            if sent < body.count { return response.hangUp() }
            if serving.chunked { response.write(Data("0\r\n\r\n".utf8)) }
        }
    }

    private func handle(_ fd: Int32, _ id: Int) {
        var buffer = Data()
        let response = Response(fd)
        while response.keepAlive {
            while buffer.range(of: Data("\r\n\r\n".utf8)) == nil {
                var chunk = [UInt8](repeating: 0, count: 8192)
                let n = recv(fd, &chunk, chunk.count, 0)
                if n <= 0 { return }
                buffer.append(contentsOf: chunk[0..<n])
            }
            let end = buffer.range(of: Data("\r\n\r\n".utf8))!
            let lines = String(decoding: buffer[buffer.startIndex..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
            buffer = Data(buffer[end.upperBound...])
            let first = lines[0].split(separator: " ").map(String.init)
            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
            let target = first[1].split(separator: "?", maxSplits: 1).map(String.init)
            lock.lock()
            let request = Request(method: first[0], path: target[0], query: target.count > 1 ? target[1] : "", headers: headers,
                                  connection: id, number: requests.filter { $0.path == target[0] }.count + 1)
            requests.append(request)
            let handler = routes[target[0]]
            lock.unlock()
            if let handler { handler(request, response) } else { response.send(404) }
        }
    }
}

/// Pauses that follow the clock: when one takes longer than it should, the next ones are shorter. On macOS every
/// short sleep takes longer than it should, and hundreds of them would add up to seconds.
struct Pace {
    private var due = ProcessInfo.processInfo.systemUptime

    mutating func wait(_ seconds: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        due = max(due, now - 0.1) + seconds
        if due > now { usleep(UInt32((due - now) * 1e6)) }
    }
}

/// Repeatable pseudo-random bytes, so that any misplaced block shows up as a mismatch.
func sampleData(_ count: Int, seed: UInt64 = 42) -> Data {
    var state = seed, words = [UInt64](repeating: 0, count: count / 8 + 1)
    for i in words.indices {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        words[i] = state ^ (state >> 29)
    }
    return words.withUnsafeBytes { Data($0.prefix(count)) }
}

final class Scratch {
    let url: URL
    init() {
        // Short, because the path of a socket may only have 104 characters on macOS.
        url = FileManager.default.temporaryDirectory.appendingPathComponent("xdm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }
    deinit { try? FileManager.default.removeItem(at: url) }
    subscript(_ name: String) -> URL { url.appendingPathComponent(name) }
}

/// Turns a test that hangs into one that fails with its name.
enum Watchdog {
    private static let current = Locked<UUID?>(nil)

    static func start(for name: String, seconds: Double = 40) {
        let id = UUID()
        current.with { $0 = id }
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
            if current.current == id { fatalError("\(name) hung for \(Int(seconds)) seconds") }
        }
    }

    static func stop() { current.with { $0 = nil } }
}
