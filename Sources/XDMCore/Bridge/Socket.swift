import Foundation

/// JSON messages preceded by their length in four bytes. Chrome's native messaging uses the same format,
/// so `xdm-host` only has to pass bytes along.
enum Frame {
    static let limit = 64 << 20

    static func read(from fd: Int32) -> Data? {
        guard let head = read(4, from: fd) else { return nil }
        let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard length <= limit else { return nil }
        return read(length, from: fd)
    }

    private static func read(_ count: Int, from fd: Int32) -> Data? {
        var data = Data(count: count), position = 0
        while position < count {
            let n = data.withUnsafeMutableBytes { recv(fd, $0.baseAddress! + position, count - position, 0) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return nil }
            position += n
        }
        return data
    }

    @discardableResult
    static func write(_ data: Data, to fd: Int32) -> Bool {
        var frame = withUnsafeBytes(of: UInt32(data.count).littleEndian) { Data($0) }
        frame.append(data)
        return frame.withUnsafeBytes { buffer in
            var position = 0
            while position < buffer.count {
                let n = send(fd, buffer.baseAddress! + position, buffer.count - position, 0)
                if n < 0, errno == EINTR { continue }
                if n <= 0 { return false }
                position += n
            }
            return true
        }
    }

    // MARK: Unix sockets

    static func socket() throws -> Int32 {
        #if os(Linux)
        let fd = Foundation.socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        let fd = Foundation.socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { throw XDMError(.invalid, "Too many files are open.") }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        return fd
    }

    static func withAddress<T>(_ path: URL, _ body: (UnsafePointer<sockaddr>, socklen_t) throws -> T) throws -> T {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw XDMError(.invalid, "The path of XDM's folder is too long.") }
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            for (i, byte) in bytes.enumerated() { buffer[i] = UInt8(bitPattern: byte) }
        }
        return try withUnsafePointer(to: &address) {
            try $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { try body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
    }

    /// Nil if nobody is listening.
    static func connect(to path: URL) throws -> Int32? {
        let fd = try socket()
        if try withAddress(path, { Foundation.connect(fd, $0, $1) }) == 0 { return fd }
        close(fd)
        return nil
    }
}

/// The socket through which the browser extension (by way of `xdm-host`) and the command line reach the app.
/// It lives in a folder only the user can open.
public final class BridgeServer: @unchecked Sendable {
    /// Returns the answer. What is passed to the function goes to the client ahead of it.
    public typealias Handler = @Sendable (BridgeRequest, @escaping @Sendable (BridgeReply) -> Void) async -> BridgeReply

    private final class Client: @unchecked Sendable {
        let fd: Int32
        private let lock = NSLock()
        private var isOpen = true
        init(_ fd: Int32) { self.fd = fd }

        func send(_ reply: BridgeReply) {
            guard let data = try? JSONEncoder().encode(reply) else { return }
            lock.lock()
            defer { lock.unlock() }
            if isOpen { Frame.write(data, to: fd) }
        }
        func hangUp() { shutdown(fd, Int32(SHUT_RDWR)) }
        func finish() {
            lock.lock()
            isOpen = false
            close(fd)
            lock.unlock()
        }
    }

    private struct State { var isStopped = true; var clients: [ObjectIdentifier: Client] = [:] }
    private let path: URL
    private let handler: Handler
    private let state = Locked(State())

    public init(path: URL = Paths.socket, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
    }

    /// Fails if another copy of XDM is already listening.
    public func start() throws {
        signal(SIGPIPE, SIG_IGN)
        try Paths.ensurePrivateDirectory(path.deletingLastPathComponent())
        if let running = try Frame.connect(to: path) {
            close(running)
            throw XDMError(.invalid, "XDM is already running.")
        }
        unlink(path.path) // left behind by a crash
        let listener = try Frame.socket()
        guard try Frame.withAddress(path, { bind(listener, $0, $1) }) == 0, chmod(path.path, 0o600) == 0, listen(listener, 16) == 0 else {
            let reason = String(cString: strerror(errno))
            close(listener)
            throw XDMError(.invalid, "XDM cannot be reached from the browser: \(reason)")
        }
        state.with { $0.isStopped = false }
        Thread.detachNewThread { [self] in
            while true {
                let fd = accept(listener, nil, nil)
                if state.current.isStopped { if fd >= 0 { close(fd) }; break }
                guard fd >= 0 else { if errno == EMFILE { usleep(200_000) }; continue }
                _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
                let client = Client(fd)
                state.with { $0.clients[ObjectIdentifier(client)] = client }
                Thread.detachNewThread { [self] in serve(client) }
            }
            close(listener)
        }
    }

    public func stop() {
        guard state.with({ s in defer { s.isStopped = true }; return !s.isStopped }) else { return }
        if let wake = try? Frame.connect(to: path) { close(wake) } // so that the listener notices
        unlink(path.path)
        state.current.clients.values.forEach { $0.hangUp() }
    }

    private func serve(_ client: Client) {
        while let data = Frame.read(from: client.fd) {
            do {
                let request = try JSONDecoder().decode(BridgeRequest.self, from: data)
                Task { [handler] in client.send(await handler(request) { client.send($0) }) }
            } catch {
                let id = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["id"] as? Int
                client.send(.failure(XDMError(.invalid, "The app does not understand this request. The extension or the app may need an update."), id: id))
            }
        }
        state.with { $0.clients[ObjectIdentifier(client)] = nil }
        client.finish()
    }
}

/// Talks to the running app. Used by the command line.
public final class BridgeClient {
    private let fd: Int32

    /// Nil if the app is not running.
    public init?(path: URL = Paths.socket) throws {
        signal(SIGPIPE, SIG_IGN)
        guard let fd = try Frame.connect(to: path) else { return nil }
        self.fd = fd
    }
    deinit { close(fd) }

    public func send(_ request: BridgeRequest) throws -> BridgeReply {
        guard Frame.write(try JSONEncoder().encode(request), to: fd), let data = Frame.read(from: fd) else { throw XDMError(.network, "XDM closed the connection.") }
        return try JSONDecoder().decode(BridgeReply.self, from: data)
    }
}
