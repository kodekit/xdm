// A server promises 3 MB, sends 250 kB and hangs up. How much of it does URLSession hand over?
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
setvbuf(stdout, nil, _IOLBF, 0)
#if os(Linux)
let stream = Int32(SOCK_STREAM.rawValue), flags = Int32(MSG_NOSIGNAL)
#else
let stream = SOCK_STREAM, flags: Int32 = 0
#endif
signal(SIGPIPE, SIG_IGN)
nonisolated(unsafe) var pause: UInt32 = 0, gap: UInt32 = 0 // before hanging up, and after every 25 kB, µs
let listener = socket(AF_INET, stream, 0)
var address = sockaddr_in(); address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
var size = socklen_t(MemoryLayout<sockaddr_in>.size)
withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { _ = bind(listener, $0, size); getsockname(listener, $0, &size) } }
listen(listener, 64)
let port = UInt16(bigEndian: address.sin_port), piece = [UInt8](repeating: 7, count: 250_000)
Thread.detachNewThread {
    while true {
        let fd = accept(listener, nil, nil); if fd < 0 { return }
        var buffer = [UInt8](repeating: 0, count: 8192); _ = recv(fd, &buffer, 8192, 0)
        let head = Array("HTTP/1.1 206 X\r\nContent-Length: 3000000\r\nContent-Range: bytes 0-2999999/3000000\r\n\r\n".utf8)
        _ = send(fd, head, head.count, flags); var sent = 0
        while sent < piece.count { let n = piece.withUnsafeBytes { send(fd, $0.baseAddress! + sent, min(25_000, piece.count - sent), flags) }; if n <= 0 { break }; sent += n; if gap > 0 { usleep(gap) } }
        usleep(pause); shutdown(fd, Int32(SHUT_RDWR)); close(fd)
    }
}
final class Client: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    let thinking: UInt32, done = DispatchSemaphore(value: 0); var received = 0
    init(_ thinking: UInt32) { self.thinking = thinking }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive r: URLResponse, completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) { usleep(thinking); completionHandler(.allow) }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { received += data.count }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) { done.signal() }
}
for (wait, thinking, slowly) in [(0, 0, 0), (0, 5_000, 0), (0, 50_000, 0), (50_000, 0, 0), (50_000, 100_000, 0), (0, 0, 2_000), (0, 5_000, 2_000), (0, 5_000, 20_000)] as [(UInt32, UInt32, UInt32)] {
    pause = wait; gap = slowly; var all: [Int] = []
    for _ in 0..<24 {
        let client = Client(thinking), session = URLSession(configuration: .ephemeral, delegate: client, delegateQueue: nil)
        session.dataTask(with: URL(string: "http://127.0.0.1:\(port)/")!).resume()
        _ = client.done.wait(timeout: .now() + 5); all.append(client.received); session.invalidateAndCancel()
    }
    print("25 kB every \(slowly / 1000) ms, hangs up after \(wait / 1000) ms, the client thinks for \(thinking / 1000) ms: \(all.reduce(0, +) / all.count / 1000) kB on average, everything \(all.filter { $0 == 250_000 }.count), something \(all.filter { $0 > 0 && $0 < 250_000 }.count), nothing \(all.filter { $0 == 0 }.count) of \(all.count)")
}
