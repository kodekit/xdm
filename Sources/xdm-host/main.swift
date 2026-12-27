// Chrome starts this program and talks to it over standard input and output. Everything is passed on
// unchanged to the app's socket, and back. If the app is not running, it is started for the first real request.
//
// Only the C library is used, so that it starts instantly and stays under a megabyte of memory.

#if canImport(Darwin)
import Darwin
import MachO // _NSGetExecutablePath
#else
import Glibc
#endif

func socketPath() -> String {
    if let home = getenv("XDM_HOME"), home.pointee != 0 { return String(cString: home) + "/xdm.sock" }
    let user = getpwuid(getuid()).map { String(cString: $0.pointee.pw_dir) } ?? "/tmp"
    #if os(macOS)
    return user + "/Library/Application Support/XDM/xdm.sock"
    #else
    return user + "/.local/share/XDM/xdm.sock"
    #endif
}

func connectToApp(_ path: String) -> Int32? {
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8CString)
    guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        for (i, byte) in bytes.enumerated() { buffer[i] = UInt8(bitPattern: byte) }
    }
    #if canImport(Darwin)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    #else
    let fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
    #endif
    guard fd >= 0 else { return nil }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    if result == 0 { return fd }
    close(fd)
    return nil
}

/// Opens the app this program is part of, in the background so that the browser stays in front.
func startApp() {
    #if os(macOS)
    var buffer = [CChar](repeating: 0, count: 4096), size = UInt32(buffer.count)
    guard _NSGetExecutablePath(&buffer, &size) == 0, let resolved = realpath(buffer, nil) else { return }
    defer { free(resolved) }
    // XDM.app/Contents/Helpers/xdm-host
    let parts = String(cString: resolved).split(separator: "/").dropLast(3)
    guard let bundle = parts.last, bundle.hasSuffix(".app") else { return }
    let words: [String] = ["/usr/bin/open", "-g", "/" + parts.joined(separator: "/"), "--args", "--background"]
    let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    // Its output must not end up in the middle of the messages to Chrome.
    for fd in 0...2 { posix_spawn_file_actions_addopen(&actions, Int32(fd), "/dev/null", O_RDWR, 0) }
    var pid: pid_t = 0
    if posix_spawn(&pid, "/usr/bin/open", &actions, nil, arguments, environ) == 0 { waitpid(pid, nil, 0) }
    #endif
}

func writeAll(_ fd: Int32, _ bytes: UnsafeRawBufferPointer) -> Bool {
    var position = 0
    while position < bytes.count {
        let n = write(fd, bytes.baseAddress! + position, bytes.count - position)
        if n < 0, errno == EINTR { continue }
        if n <= 0 { return false }
        position += n
    }
    return true
}

/// The next message, with its length in front. Nil if the browser has gone.
func readFrame() -> [UInt8]? {
    var frame: [UInt8] = []
    func fill(_ count: Int) -> Bool {
        let start = frame.count
        frame += [UInt8](repeating: 0, count: count)
        var position = start
        while position < frame.count {
            let n = frame.withUnsafeMutableBytes { read(0, $0.baseAddress! + position, $0.count - position) }
            if n < 0, errno == EINTR { continue }
            if n <= 0 { return false }
            position += n
        }
        return true
    }
    guard fill(4) else { return nil }
    let length = frame.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
    return length <= 64 << 20 && fill(length) ? frame : nil
}

/// Where the text after `key` starts in a message. Quotes inside a value are escaped, so no title can look like a key.
func value(of key: StaticString, in message: [UInt8]) -> Int? {
    message.withUnsafeBytes { all in
        memmem(all.baseAddress!, all.count, key.utf8Start, key.utf8CodeUnitCount).map { all.baseAddress!.distance(to: UnsafeRawPointer($0)) + key.utf8CodeUnitCount }
    }
}

func refuse(_ message: [UInt8]?, _ reason: String) {
    let id = message.flatMap { message in value(of: "\"id\":", in: message).map { String(decoding: message[$0...].prefix { (48...57).contains($0) }, as: UTF8.self) } } ?? ""
    let answer = Array("{\"ok\":false,\(id.isEmpty ? "" : "\"id\":\(id),")\"error\":{\"kind\":\"unavailable\",\"message\":\"\(reason)\"}}".utf8)
    var length = UInt32(answer.count).littleEndian
    _ = withUnsafeBytes(of: &length) { writeAll(1, $0) }
    _ = answer.withUnsafeBytes { writeAll(1, $0) }
}

/// Starts the app and waits until it listens.
func appAfterStart(_ path: String) -> Int32? {
    // Several browsers may ask at the same moment, for example after logging in. Only one of them starts the app.
    let lock = open(path.dropLast("xdm.sock".count) + "launch.lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    defer { if lock >= 0 { close(lock) } }
    if lock < 0 || flock(lock, LOCK_EX | LOCK_NB) == 0 { startApp() }
    for _ in 0..<200 {
        // Stop waiting if the browser has lost interest.
        var input = pollfd(fd: 0, events: 0, revents: 0)
        if poll(&input, 1, 100) > 0, input.revents & Int16(POLLHUP) != 0 { exit(0) }
        if let app = connectToApp(path) { return app }
    }
    return nil
}

signal(SIGPIPE, SIG_IGN)
let path = socketPath()
var connection = connectToApp(path)
while connection == nil {
    guard let message = readFrame() else { exit(0) }
    connection = connectToApp(path)
    // What the browser asks just in case is no reason to start the app.
    if connection == nil, value(of: "\"quiet\":true", in: message) != nil {
        refuse(message, "XDM is not running.")
        continue
    }
    connection = connection ?? appAfterStart(path)
    guard let app = connection else {
        refuse(nil, "XDM is not running and could not be started.")
        exit(1)
    }
    guard message.withUnsafeBytes({ writeAll(app, $0) }) else { exit(0) }
}
let app = connection!

var buffer = [UInt8](repeating: 0, count: 64 << 10)
var ends = [pollfd(fd: 0, events: Int16(POLLIN), revents: 0), pollfd(fd: app, events: Int16(POLLIN), revents: 0)]
while true {
    if poll(&ends, 2, -1) < 0 { if errno == EINTR { continue }; exit(1) }
    for (from, to) in [(0, app), (1, Int32(1))] where ends[from].revents != 0 {
        let n = read(ends[from].fd, &buffer, buffer.count)
        if n < 0, errno == EINTR { continue }
        guard n > 0, buffer.withUnsafeBytes({ writeAll(to, UnsafeRawBufferPointer(rebasing: $0[0..<n])) }) else { exit(0) }
    }
}
