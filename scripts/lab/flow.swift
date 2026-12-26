// What does URLSession do with the network while a task is suspended, and while the delegate takes its time?
//   flow            four ways of keeping a limit, against a server on this computer that sends as fast as it can
import Foundation
setvbuf(stdout, nil, _IONBF, 0)

/// Sends `size` bytes to whoever asks and counts what the system takes from it.
final class Server: @unchecked Sendable {
    private(set) var port: UInt16 = 0
    private let lock = NSLock()
    private var count = 0
    var sent: Int { lock.withLock { count } }
    init(size: Int) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        withUnsafeMutablePointer(to: &address) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(listener, $0, length); getsockname(listener, $0, &length) }
        }
        port = UInt16(bigEndian: address.sin_port)
        listen(listener, 8)
        Thread.detachNewThread { [self] in
            while case let client = accept(listener, nil, nil), client >= 0 {
                var on: Int32 = 1
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, 4)
                Thread.detachNewThread { [self] in
                    var buffer = [UInt8](repeating: 1, count: 64 << 10), left = size
                    _ = recv(client, &buffer, buffer.count, 0)
                    let head = Array("HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: \(size)\r\n\r\n".utf8)
                    _ = send(client, head, head.count, 0)
                    while left > 0, case let n = send(client, buffer, min(left, buffer.count), 0), n > 0 { left -= n; lock.withLock { count += n } }
                }
            }
        }
    }
}

final class Client: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let way: String, rate: Double, queue = DispatchQueue(label: "client")
    private(set) var received = 0, calls = 0, largest = 0
    let done = DispatchSemaphore(value: 0)
    private var tokens = 0.0, last = ProcessInfo.processInfo.systemUptime, isPaused = false, session: URLSession!
    init(_ way: String, _ rate: Double) {
        (self.way, self.rate) = (way, rate)
        super.init()
        let operations = OperationQueue()
        operations.maxConcurrentOperationCount = 1
        operations.underlyingQueue = queue
        session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: operations)
    }
    func start(_ url: URL) { session.dataTask(with: url).resume() }
    func end() { session.invalidateAndCancel() }
    private func pause(_ count: Int) -> Double {
        let now = ProcessInfo.processInfo.systemUptime
        tokens = min(rate / 4, tokens + (now - last) * rate) - Double(count)
        last = now
        return tokens < 0 ? -tokens / rate : 0
    }
    private func resume(_ task: URLSessionTask) {
        let p = pause(0)
        guard p > 0 else { isPaused = false; return task.resume() }
        queue.asyncAfter(deadline: .now() + min(p, 1)) { [self] in resume(task) }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received += data.count; calls += 1; largest = max(largest, data.count)
        let p = pause(data.count)
        guard p > 0 else { return }
        if way.contains("suspend"), !isPaused { isPaused = true; dataTask.suspend(); resume(dataTask) }
        if way.contains("wait") { Thread.sleep(forTimeInterval: way.contains("suspend") ? min(p, 0.1) : p) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { done.signal() }
}

func memory() -> Int {
    var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Int(info.phys_footprint)
}
func mb(_ n: Int) -> String { String(format: "%.1f", Double(n) / 1e6) }

for way in ["no limit", "suspend", "wait", "suspend and wait"] {
    print("== \(way): 400 MB at 4 MB/s")
    let server = Server(size: 400_000_000), client = Client(way, way == "no limit" ? .infinity : 4e6), before = memory()
    client.start(URL(string: "http://127.0.0.1:\(server.port)/")!)
    for _ in 0..<5 {
        if client.done.wait(timeout: .now() + 1) == .success { break }
        print("   sent \(mb(server.sent)) MB, received \(client.queue.sync { "\(mb(client.received)) MB in \(client.calls) pieces of at most \(mb(client.largest))" }) MB, memory +\(mb(memory() - before)) MB")
    }
    client.end()
    let small = Server(size: 4_000_000), other = Client(way, 1.6e6), start = Date()
    other.start(URL(string: "http://127.0.0.1:\(small.port)/")!)
    _ = other.done.wait(timeout: .now() + 6)
    print(String(format: "   4 MB at 1.6 MB/s took %.2f s", Date().timeIntervalSince(start)))
    other.end()
}
