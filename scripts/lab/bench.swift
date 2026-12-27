// bench session|network ADDRESS CONNECTIONS MEGABYTES FILE [PIECE]
// Fetches a file over several connections at once, the way XDM does, and tells what that took.
import Foundation
import Network

let words = CommandLine.arguments, how = words[1], url = URL(string: words[2])!, count = Int(words[3])!, bytes = Int64(words[4])! << 20
let file = open(words[5], O_RDWR | O_CREAT | O_TRUNC, 0o644), piece = words.count > 6 ? Int(words[6])! : 128 << 10
let share = bytes / Int64(count), group = DispatchGroup()
ftruncate(file, bytes)
let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36"
let largest = NSMutableArray(), got = NSCountedSet()
var total: Int64 = 0, most = 0
let sum = NSLock()
func write(_ data: UnsafeRawBufferPointer, at offset: Int64) { pwrite(file, data.baseAddress!, data.count, offset); sum.lock(); total += Int64(data.count); most = max(most, data.count); sum.unlock() }

final class Session: NSObject, URLSessionDataDelegate {
    var offset: Int64, session: URLSession!
    init(_ n: Int) {
        offset = Int64(n) * share; super.init()
        let c = URLSessionConfiguration.ephemeral; c.urlCache = nil; c.httpCookieStorage = nil; c.httpMaximumConnectionsPerHost = 1
        let q = OperationQueue(); q.maxConcurrentOperationCount = 1
        session = URLSession(configuration: c, delegate: self, delegateQueue: q)
        var r = URLRequest(url: url); r.setValue("bytes=\(offset)-\(offset + share - 1)", forHTTPHeaderField: "Range"); r.setValue("identity", forHTTPHeaderField: "Accept-Encoding"); r.setValue(agent, forHTTPHeaderField: "User-Agent")
        session.dataTask(with: r).resume()
    }
    func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) { for r in data.regions { r.withUnsafeBytes { write($0, at: offset) }; offset += Int64(r.count) } }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e { print("error:", e.localizedDescription) }; group.leave() }
}

final class Lane {
    let link: NWConnection, queue = DispatchQueue(label: "lane"); var offset: Int64, left = share, head = Data(), inBody = false, isDone = false
    init(_ n: Int) {
        offset = Int64(n) * share
        let isSecure = url.scheme == "https", tcp = NWProtocolTCP.Options(); tcp.noDelay = true
        let tls = isSecure ? NWProtocolTLS.Options() : nil
        if let tls { sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1") }
        let how = NWParameters(tls: tls, tcp: tcp)
        link = NWConnection(host: .init(url.host!), port: .init(rawValue: UInt16(url.port ?? (isSecure ? 443 : 80)))!, using: how)
        link.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                let path = url.path + (url.query.map { "?" + $0 } ?? "")
                let text = "GET \(path) HTTP/1.1\r\nHost: \(url.host!)\r\nUser-Agent: \(agent)\r\nAccept: */*\r\nRange: bytes=\(offset)-\(offset + share - 1)\r\nConnection: close\r\n\r\n"
                link.send(content: Data(text.utf8), completion: .contentProcessed { _ in }); more()
            case .failed(let e): print("error:", e); done()
            default: break
            }
        }
        link.start(queue: queue)
    }
    func done() { if !isDone { isDone = true; link.cancel(); group.leave() } }
    func more() {
        link.receive(minimumIncompleteLength: 1, maximumLength: piece) { [self] data, _, end, error in
            if var data {
                if !inBody { head.append(data); guard let e = head.range(of: Data("\r\n\r\n".utf8)) else { return more() }; inBody = true; data = head[e.upperBound...]; if offset < share { print(String(decoding: head[..<head.firstIndex(of: 13)!], as: UTF8.self)) } }
                for r in data.regions { r.withUnsafeBytes { if $0.count > 0 { write($0, at: offset) } }; offset += Int64(r.count); left -= Int64(r.count) }
            }
            if left <= 0 || end || error != nil { if left > 0 { print("ended early", left, error as Any) }; done() } else { more() }
        }
    }
}

let begin = Date(); var keep: [AnyObject] = []
for n in 0..<count { group.enter(); keep.append(how == "session" ? Session(n) : Lane(n)) }
group.notify(queue: .main) {
    var info = task_vm_info_data_t(), size = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4), u = rusage()
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size) } }
    getrusage(RUSAGE_SELF, &u)
    let cpu = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6, time = Date().timeIntervalSince(begin)
    print(String(format: "%@ x%d: %.0f MB in %.2f s = %.0f MB/s, processor %.2f s, memory at the end %.1f MB, at most %.1f MB, largest piece %d KB", how, count, Double(total) / 1e6, time, Double(total) / 1e6 / time, cpu,
                 Double(info.phys_footprint) / 1048576, Double(info.ledger_phys_footprint_peak) / 1048576, most >> 10))
    exit(0)
}
dispatchMain()
