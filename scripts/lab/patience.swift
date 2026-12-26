// Does URLSession lose its patience while the delegate keeps it waiting for longer than its time limit?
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
    let start = Date(), done = DispatchSemaphore(value: 0)
    var received = 0, calls = 0
    func say(_ text: String) { print(String(format: "   %5.2f s: ", Date().timeIntervalSince(start)) + text) }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        received += data.count; calls += 1
        if calls == 1 || calls == 4 { say("piece \(calls) of \(data.count) bytes, waiting 7 s"); Thread.sleep(forTimeInterval: 7) }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        say("finished with \(received) bytes: \(error.map { "\(($0 as NSError).domain) \(($0 as NSError).code)" } ?? "fine")"); done.signal()
    }
}
let server = Server(size: 60_000_000), configuration = URLSessionConfiguration.ephemeral, client = Client(), arrivals = OperationQueue()
configuration.timeoutIntervalForRequest = 2
arrivals.maxConcurrentOperationCount = 1
print("a time limit of 2 s")
URLSession(configuration: configuration, delegate: client, delegateQueue: arrivals).dataTask(with: URL(string: "http://127.0.0.1:\(server.port)/")!).resume()
if client.done.wait(timeout: .now() + 25) == .timedOut { print("still running") }
