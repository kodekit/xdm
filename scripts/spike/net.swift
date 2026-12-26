import Foundation
// Usage: net conn <url> <sessions> <tasks>   |   net throttle <url> <block|suspend> <seconds>
func footprintMB() -> Double {
    var info = task_vm_info_data_t(); var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
    _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
    return Double(info.phys_footprint) / 1e6
}
final class D: NSObject, URLSessionDataDelegate {
    var bytes = 0; var mode = ""; var proto = Set<String>(); let done = DispatchSemaphore(value: 0); let lock = NSLock()
    func urlSession(_ s: URLSession, didReceive c: URLAuthenticationChallenge, completionHandler h: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let t = c.protectionSpace.serverTrust { h(.useCredential, URLCredential(trust: t)) } else { h(.performDefaultHandling, nil) } }
    func urlSession(_ s: URLSession, dataTask t: URLSessionDataTask, didReceive d: Data) {
        lock.lock(); bytes += d.count; lock.unlock()
        let delay = Double(d.count) / 20e6 // 20 MB/s
        if mode == "block" { usleep(useconds_t(delay * 1e6)) }
        if mode == "suspend" { t.suspend(); DispatchQueue.global().asyncAfter(deadline: .now() + delay) { t.resume() } } }
    func urlSession(_ s: URLSession, task: URLSessionTask, didFinishCollecting m: URLSessionTaskMetrics) {
        lock.lock(); m.transactionMetrics.forEach { proto.insert($0.networkProtocolName ?? "?") }; lock.unlock() }
    func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError e: Error?) { if let e, mode.isEmpty { print("ERR", e) }; done.signal() }
}
let a = CommandLine.arguments
if a[1] == "conn" {
    let d = D(), n = Int(a[3])!, tasks = Int(a[4])!
    let ss = (0..<n).map { _ in URLSession(configuration: .ephemeral, delegate: d, delegateQueue: nil) }
    for i in 0..<tasks { var r = URLRequest(url: URL(string: a[2])!); r.setValue("bytes=\(i * 1_000_000)-\((i + 1) * 1_000_000 - 1)", forHTTPHeaderField: "Range"); ss[i % n].dataTask(with: r).resume() }
    for _ in 0..<tasks { d.done.wait() }
    print("sessions=\(n) tasks=\(tasks) bytes=\(d.bytes) protocols=\(d.proto.sorted())")
} else {
    let d = D(); d.mode = a[3]; let s = URLSession(configuration: .ephemeral, delegate: d, delegateQueue: nil)
    let before = footprintMB(); s.dataTask(with: URL(string: a[2])!).resume(); Thread.sleep(forTimeInterval: Double(a[4])!)
    print("mode=\(a[3]) consumedMB=\(d.bytes / 1_000_000) footprint \(Int(before))MB -> \(Int(footprintMB()))MB"); exit(0)
}
