import XCTest
@testable import XDMCore

final class HTTPDownloadTests: XCTestCase {
    private var server: TestServer!
    private var scratch: Scratch!

    override func setUp() { Watchdog.start(for: name); server = TestServer(); scratch = Scratch() }
    override func tearDown() { Watchdog.stop() }

    private func download(_ path: String, connections: Int = 8, maximumRequest: Int64? = nil, html: Bool = false, retries: Int = 10,
                          limiter: RateLimiter? = nil, context: HTTPContext = HTTPContext(), part: String = "part") -> HTTPDownload {
        HTTPDownload(url: server.url(path), context: context, part: scratch[part],
                     options: .init(connections: connections, maximumRequest: maximumRequest, allowsHTML: html, maximumRetries: retries), limiter: limiter)
    }

    private func assertFile(_ expected: Data, _ name: String = "part", line: UInt = #line) throws {
        let actual = try Data(contentsOf: scratch[name])
        XCTAssertEqual(actual.count, expected.count, line: line)
        XCTAssertTrue(actual == expected, "content differs", line: line)
    }

    private func error(_ body: () async throws -> Void) async -> Error? {
        do { try await body(); return nil } catch { return error }
    }

    // MARK: Parallelism

    func testUsesManyConnectionsAndIsFasterThanOne() async throws {
        let data = sampleData(6_000_000)
        server.file("/f.bin", data, .init(rate: 1_500_000)) // each connection capped at 1.5 MB/s: 4 s on one
        let start = Date()
        let info = try await download("/f.bin", connections: 8).run()
        let elapsed = Date().timeIntervalSince(start)
        try assertFile(data)
        XCTAssertEqual(info.filename, "f.bin")
        XCTAssertGreaterThanOrEqual(server.peakActive("/f.bin"), 6, "expected real parallel connections")
        XCTAssertLessThan(elapsed, 2, "8 capped connections should beat 4 s easily")
    }

    func testFinishedConnectionsHelpTheSlowOnes() async throws {
        // The second half of the file is ten times slower, so without re-splitting this takes ~4 s.
        let data = sampleData(4_000_000)
        server.route("/uneven") { request, response in
            let range = request.range!, end = min(range.to ?? data.count - 1, data.count - 1)
            response.head(206, ["Content-Length": "\(end - range.from + 1)", "Content-Range": "bytes \(range.from)-\(end)/\(data.count)"])
            var sent = range.from, pace = Pace()
            while sent <= end {
                let piece = min(16_000, end - sent + 1)
                guard response.write(data.subdata(in: sent..<sent + piece)) else { return response.hangUp() }
                pace.wait(sent < 2_000_000 ? 0.004 : 0.032) // 4 MB/s, then 0.5 MB/s
                sent += piece
            }
        }
        let start = Date()
        _ = try await download("/uneven", connections: 4).run()
        try assertFile(data)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.6)
        XCTAssertGreaterThan(server.count("/uneven"), 4, "idle connections should have taken over more work")
    }

    func testRespectsMaximumRequestSize() async throws {
        let data = sampleData(5_000_000)
        server.file("/yt", data)
        _ = try await download("/yt", connections: 4, maximumRequest: 1 << 20).run()
        try assertFile(data)
        for request in server.seen("/yt") {
            let range = try XCTUnwrap(request.range)
            XCTAssertLessThanOrEqual(try XCTUnwrap(range.to) - range.from + 1, 1 << 20)
        }
        XCTAssertLessThan(server.connections, server.count("/yt"), "requests in a row should reuse their connection")
    }

    func testSmallFilesUseOneRequest() async throws {
        let data = sampleData(200_000)
        server.file("/small", data)
        _ = try await download("/small").run()
        try assertFile(data)
        XCTAssertEqual(server.count("/small"), 1)
    }

    // MARK: Servers that limit or lack ranges

    func testCarriesOnWhenTheServerLimitsConnections() async throws {
        for (status, limit) in [(503, 2), (403, 1), (429, 3)] {
            let data = sampleData(3_000_000, seed: UInt64(status)), path = "/limited\(status)"
            server.file(path, data, .init(rate: 3_000_000, maximumActive: limit, refusal: status))
            _ = try await download(path, connections: 8, part: "p\(status)").run()
            try assertFile(data, "p\(status)")
            XCTAssertLessThanOrEqual(server.peakActive(path), limit)
        }
    }

    func testServerWithoutRanges() async throws {
        let data = sampleData(3_000_000)
        server.file("/plain", data, .init(ranges: false))
        let info = try await download("/plain").run()
        try assertFile(data)
        XCTAssertFalse(info.resumable)
        XCTAssertEqual(server.count("/plain"), 1)
    }

    func testUnknownLength() async throws {
        let data = sampleData(1_234_567)
        server.file("/chunked", data, .init(ranges: false, chunked: true))
        let info = try await download("/chunked").run()
        try assertFile(data)
        XCTAssertEqual(info.total, 1_234_567)
    }

    func testServerThatRejectsRangeHeaders() async throws {
        let data = sampleData(500_000)
        server.route("/norange") { request, response in
            request.headers["range"] == nil ? response.send(200, [:], data) : response.send(400)
        }
        _ = try await download("/norange").run()
        try assertFile(data)
    }

    /// Says 206 to everything but always sends the file from the start. Trusting it would corrupt the download.
    func testServerThatSendsTheWrongRange() async throws {
        let data = sampleData(4_000_000)
        server.route("/liar") { request, response in
            guard let range = request.range else { return response.send(200, [:], data) }
            if range.from == 0 {
                response.send(206, ["Content-Range": "bytes 0-\(data.count - 1)/\(data.count)"], data)
            } else {
                response.send(206, ["Content-Range": "bytes 0-\(data.count - 1)/\(data.count)"], data)
            }
        }
        _ = try await download("/liar", connections: 4).run()
        try assertFile(data)
    }

    func testEmptyFile() async throws {
        server.file("/empty", Data())
        _ = try await download("/empty").run()
        try assertFile(Data())
        server.file("/empty2", Data(), .init(ranges: false))
        _ = try await download("/empty2", part: "part2").run()
        try assertFile(Data(), "part2")
    }

    // MARK: Failure and recovery

    func testRecoversFromDroppedConnections() async throws {
        let data = sampleData(4_000_000)
        server.file("/flaky", data, .init(cutAfter: 300_000, cuts: 12))
        _ = try await download("/flaky", connections: 4).run()
        try assertFile(data)
    }

    func testRecoversWithoutRangesByStartingOver() async throws {
        let data = sampleData(1_000_000)
        server.file("/flakyplain", data, .init(ranges: false, cutAfter: 400_000, cuts: 2))
        _ = try await download("/flakyplain").run()
        try assertFile(data)
        XCTAssertEqual(server.count("/flakyplain"), 3)
    }

    func testRetriesServerErrors() async throws {
        let data = sampleData(100_000)
        server.route("/busy") { request, response in
            request.number < 3 ? response.send(503, ["Retry-After": "0"]) : response.send(200, [:], data)
        }
        _ = try await download("/busy").run()
        try assertFile(data)
    }

    func testReportsPermanentErrors() async throws {
        let missing = await error { _ = try await self.download("/nothing").run() }
        XCTAssertEqual((missing as? XDMError)?.kind, .http)
        XCTAssertTrue(missing!.localizedDescription.contains("404"))
        server.route("/forbidden") { $1.send(403) }
        let forbidden = await error { _ = try await self.download("/forbidden").run() }
        XCTAssertEqual((forbidden as? XDMError)?.kind, .expired)
        server.route("/login") { $1.send(200, "text/html", "<html>please sign in</html>") }
        let page = await error { _ = try await self.download("/login").run() }
        XCTAssertTrue(page is HTTPDownload.IsWebPage)
        _ = try await download("/login", html: true, part: "page").run()
        try assertFile(Data("<html>please sign in</html>".utf8), "page")
    }

    func testGivesUpEventuallyWhenTheServerIsGone() async throws {
        let dead = HTTPDownload(url: URL(string: "http://127.0.0.1:1/x")!, context: HTTPContext(), part: scratch["dead"], options: .init(maximumRetries: 1))
        let failure = await error { _ = try await dead.run() }
        XCTAssertEqual((failure as? XDMError)?.kind, .network)
    }

    func testExpiredLinkKeepsProgressForTheNextAddress() async throws {
        let data = sampleData(3_000_000)
        let served = Locked(0)
        server.route("/signed") { request, response in
            let from = request.range!.from, to = min(request.range!.to ?? .max, from + 249_999, data.count - 1)
            guard served.with({ $0 += 1; return $0 }) <= 4 else { return response.send(403) }
            // Less than was asked for, but not cut off: what a broken connection had already brought may be lost on a Mac.
            response.send(206, ["Content-Range": "bytes \(from)-\(to)/\(data.count)"], data.subdata(in: from..<to + 1))
        }
        let first = download("/signed", connections: 2, retries: 4)
        let failure = await error { _ = try await first.run() }
        XCTAssertEqual((failure as? XDMError)?.kind, .expired)
        XCTAssertEqual(first.progress.received, 1_000_000)
        server.file("/fresh", data)
        let second = download("/fresh")
        _ = try await second.run()
        try assertFile(data)
        let fetched = server.seen("/fresh").compactMap(\.range).map(\.from).min()
        XCTAssertNotEqual(fetched, 0, "the part already downloaded should not be fetched again")
    }

    func testGoesBackToTheOriginalLinkWhenTheRedirectTargetExpires() async throws {
        let data = sampleData(3_000_000), issued = Locked(0)
        // Every visit to /get hands out a new signed address that only works for one request.
        server.route("/get") { [unowned server] _, response in
            let n = issued.with { $0 += 1; return $0 }
            let used = Locked(false)
            server!.route("/signed\(n)") { request, response in
                guard !used.with({ let was = $0; $0 = true; return was }) else { return response.send(403) }
                let range = request.range!, end = min(range.to ?? data.count - 1, data.count - 1, range.from + 499_999)
                response.head(206, ["Content-Length": "\(end - range.from + 1)", "Content-Range": "bytes \(range.from)-\(end)/\(data.count)"])
                response.write(data.subdata(in: range.from..<end + 1))
            }
            response.send(302, ["Location": "/signed\(n)"])
        }
        _ = try await download("/get", connections: 2).run()
        try assertFile(data)
    }

    func testReplacesAConnectionThatGoesSilent() async throws {
        let data = sampleData(4_000_000), stuck = Locked(false)
        server.route("/tail") { request, response in
            let range = request.range!, end = min(range.to ?? data.count - 1, data.count - 1)
            response.head(206, ["Content-Length": "\(end - range.from + 1)", "Content-Range": "bytes \(range.from)-\(end)/\(data.count)"])
            // The first request that includes the end of the file delivers a little and then hangs.
            if range.from > 0, end == data.count - 1, !stuck.with({ let was = $0; $0 = true; return was }) {
                response.write(data.subdata(in: range.from..<range.from + 1000))
                sleep(25)
                return response.hangUp()
            }
            response.write(data.subdata(in: range.from..<end + 1))
        }
        let start = Date()
        _ = try await download("/tail", connections: 3).run()
        try assertFile(data)
        XCTAssertTrue(stuck.current)
        XCTAssertLessThan(Date().timeIntervalSince(start), 12)
    }

    /// Answers 200 to the opening request yet honours ranges, as some CDNs do for `bytes=0-`.
    func testGoesParallelWhenRangesAreOnlyAdvertised() async throws {
        let data = sampleData(6_000_000)
        server.route("/shy") { request, response in
            let range = request.range ?? (0, nil), end = min(range.to ?? data.count - 1, data.count - 1)
            var headers = ["Accept-Ranges": "bytes", "Content-Length": "\(end - range.from + 1)"]
            if range.from > 0 { headers["Content-Range"] = "bytes \(range.from)-\(end)/\(data.count)" }
            response.head(range.from > 0 ? 206 : 200, headers)
            var at = range.from, pace = Pace()
            while at <= end {
                let piece = min(30_000, end - at + 1)
                guard response.write(data.subdata(in: at..<at + piece)) else { return response.hangUp() }
                at += piece
                pace.wait(0.02)
            }
        }
        let start = Date()
        _ = try await download("/shy", connections: 6).run()
        try assertFile(data)
        XCTAssertGreaterThan(server.count("/shy"), 3)
        XCTAssertLessThan(Date().timeIntervalSince(start), 2.5, "one connection needs 4 s")
    }

    func testAdvertisedButMissingRangesDoNotRestartTheDownload() async throws {
        let data = sampleData(4_000_000)
        server.file("/fib", data, .init(ranges: false, headers: ["Accept-Ranges": "bytes"], rate: 4_000_000))
        let info = try await download("/fib", connections: 4).run()
        try assertFile(data)
        XCTAssertTrue(info.total == 4_000_000)
        XCTAssertFalse(info.resumable)
        XCTAssertLessThanOrEqual(server.count("/fib"), 4)
        XCTAssertEqual(server.seen("/fib").filter { $0.range?.from == 0 || $0.range == nil }.count, 1, "the first connection should have carried on")
    }

    func testServerWhoseFileKeepsChanging() async throws {
        let data = sampleData(3_000_000)
        server.route("/unstable") { request, response in
            let headers = ["ETag": "\"\(request.number)\""]
            guard let range = request.range else { return response.send(200, headers, data) }
            let end = min(range.to ?? data.count - 1, data.count - 1)
            response.send(206, headers.merging(["Content-Range": "bytes \(range.from)-\(end)/\(data.count)"]) { $1 }, data.subdata(in: range.from..<end + 1))
        }
        _ = try await download("/unstable", connections: 4).run()
        try assertFile(data)
    }

    // MARK: Pause and resume

    func testPauseAndResume() async throws {
        let data = sampleData(6_000_000)
        server.file("/f", data, .init(headers: ["ETag": "\"v1\""], rate: 1_000_000))
        let first = download("/f", connections: 4)
        let task = Task { try await first.run() }
        try await Task.sleep(nanoseconds: 700_000_000)
        task.cancel()
        let result = await error { _ = try await task.value }
        XCTAssertTrue(result is CancellationError)
        let saved = first.progress.received
        XCTAssertGreaterThan(saved, 500_000)
        XCTAssertLessThan(saved, 6_000_000)

        server.file("/f", data, .init(headers: ["ETag": "\"v1\""]))
        let before = server.count("/f")
        _ = try await download("/f", connections: 4).run()
        try assertFile(data)
        let refetched = server.seen("/f").dropFirst(before).compactMap(\.range).map(\.from)
        XCTAssertFalse(refetched.contains(0), "resume must not start from the beginning")
    }

    /// The app may quit after the last byte but before the parts are merged.
    func testFinishedDownloadIsNotFetchedAgain() async throws {
        let data = sampleData(700_000)
        server.file("/ranged", data)
        server.file("/plain", data, .init(ranges: false))
        server.file("/chunked", data, .init(ranges: false, chunked: true))
        server.file("/empty", Data())
        for path in ["ranged", "plain", "chunked", "empty"] {
            let first = try await download("/" + path, part: path).run()
            let before = server.requests.count
            let again = try await download("/" + path, part: path).run()
            XCTAssertEqual(server.requests.count, before, path)
            XCTAssertEqual(first, again, path)
            try assertFile(path == "empty" ? Data() : data, path)
        }
    }

    func testCancelBeforeStart() async throws {
        server.file("/f", sampleData(1000))
        let task = Task { try await Task.sleep(nanoseconds: 50_000_000); return try await self.download("/f").run() }
        task.cancel()
        let result = await error { _ = try await task.value }
        XCTAssertTrue(result is CancellationError)
        let immediate = Task { () -> HTTPDownload.Info in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await self.download("/f").run()
        }
        let second = await error { _ = try await immediate.value }
        XCTAssertTrue(second is CancellationError)
    }

    func testStartsOverWhenTheFileChangedOnTheServer() async throws {
        server.file("/f", sampleData(3_000_000, seed: 1), .init(rate: 800_000))
        let task = Task { try await self.download("/f", connections: 2).run() }
        try await Task.sleep(nanoseconds: 500_000_000)
        task.cancel()
        _ = await error { _ = try await task.value }
        let changed = sampleData(3_500_000, seed: 2)
        server.file("/f", changed)
        _ = try await download("/f", connections: 2).run()
        try assertFile(changed)
    }

    // MARK: Requests

    func testRedirectKeepsRangeAndDropsForeignCookies() async throws {
        let data = sampleData(2_000_000)
        let other = TestServer()
        other.file("/real.zip", data)
        server.route("/go") { _, response in
            response.send(302, ["Location": "http://localhost:\(other.port)/real.zip", "Set-Cookie": "hop=1; Path=/"])
        }
        let context = HTTPContext(headers: ["Referer": "http://page/", "Authorization": "Bearer t"],
                                  jar: CookieJar([CookieRecord(name: "sid", value: "secret", domain: "127.0.0.1", hostOnly: true)]))
        let info = try await download("/go", connections: 2, context: context).run()
        try assertFile(data)
        XCTAssertEqual(info.filename, "real.zip")
        XCTAssertEqual(server.seen("/go").first?.headers["cookie"], "sid=secret")
        for request in other.seen("/real.zip") {
            XCTAssertNil(request.headers["cookie"], "a cookie for one site reached another")
            XCTAssertNil(request.headers["authorization"])
            XCTAssertNotNil(request.range)
            XCTAssertEqual(request.headers["referer"], "http://page/")
            XCTAssertEqual(request.headers["accept-encoding"], "identity")
        }
    }

    func testCredentialsInTheAddress() async throws {
        let data = sampleData(1000)
        server.route("/private") { request, response in
            request.headers["authorization"] == "Basic dXNlcjpwYXNz" ? response.send(200, [:], data) : response.send(401)
        }
        let url = URL(string: "http://user:pass@127.0.0.1:\(server.port)/private")!
        _ = try await HTTPDownload(url: url, context: HTTPContext(), part: scratch["part"]).run()
        try assertFile(data)
        let denied = await error { _ = try await self.download("/private", part: "x").run() }
        XCTAssertEqual((denied as? XDMError)?.kind, .needsLogin)
    }

    func testSpeedLimit() async throws {
        let data = sampleData(4_000_000)
        server.file("/f", data)
        server.file("/plain", data, .init(ranges: false, rate: 40_000_000))
        // The last second's worth may arrive early, so 4 MB at 1.6 MB/s takes between 1.5 and 2.5 s.
        for path in ["/f", "/plain"] {
            let start = Date()
            _ = try await download(path, connections: 4, limiter: RateLimiter(bytesPerSecond: 1_600_000), part: "p" + path.dropFirst()).run()
            let elapsed = Date().timeIntervalSince(start)
            try assertFile(data, "p" + path.dropFirst())
            XCTAssertGreaterThan(elapsed, 1.4, path)
            XCTAssertLessThan(elapsed, 3.5, path)
        }
        XCTAssertLessThanOrEqual(server.peakActive("/f"), 4)
    }

    /// Without ranges a server sends everything in one go. The connection itself has to be held back then, and still end at once.
    func testSpeedLimitReachesTheNetwork() async throws {
        server.file("/f", Data(count: 100_000_000), .init(ranges: false))
        let download = download("/f", limiter: RateLimiter(bytesPerSecond: 4_000_000)), task = Task { try await download.run() }
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertGreaterThan(download.progress.received, 4_000_000)
        XCTAssertLessThan(download.progress.received, 20_000_000)
        #if canImport(Darwin) // Linux Foundation reads on and keeps in memory what the delegate has not taken yet
        XCTAssertLessThan(server.sent("/f"), 40_000_000, "the system itself holds some megabytes")
        #endif
        let start = Date()
        task.cancel()
        _ = try? await task.value
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    func testOnlyTheSilenceOfTheServerCounts() async throws {
        @Sendable func load(_ path: String, limiter: RateLimiter? = nil) async -> (bytes: Int, largestPiece: Int, error: Error?) {
            let queue = DispatchQueue(label: "test"), connection = HTTPConnection(queue: queue, limiter: limiter, patience: 1)
            defer { queue.async { connection.invalidate() } }
            let request = HTTPContext().request(for: server.url(path))
            return await withCheckedContinuation { continuation in
                queue.async {
                    var bytes = 0, largest = 0
                    connection.start(request, handler: .init(response: { _ in true }, data: { bytes += $0.count; largest = max(largest, $0.count) },
                                                             finish: { continuation.resume(returning: (bytes, largest, $0)) }))
                }
            }
        }
        server.route("/silent") { _, response in
            response.head(200, ["Content-Length": "10"])
            response.write(Data("begin".utf8))
            Thread.sleep(forTimeInterval: 3)
        }
        server.file("/f", Data(count: 25_000), .init(ranges: false))
        async let silent = load("/silent")
        async let limited = load("/f", limiter: RateLimiter(bytesPerSecond: 10_000))
        let (one, two) = await (silent, limited)
        XCTAssertEqual((one.error as? URLError)?.code, .timedOut)
        XCTAssertNil(two.error, "the limit alone made the connection wait")
        XCTAssertEqual(two.bytes, 25_000)
        XCTAssertLessThanOrEqual(two.largestPiece, 16 << 10, "a Mac receives all of it at once, but it must not count at once")
    }

    func testFetcher() async throws {
        let data = sampleData(50_000)
        server.file("/seg", data)
        server.file("/whole", data, .init(ranges: false))
        let fetcher = HTTPFetcher(context: HTTPContext())
        let all = try await fetcher.fetch(server.url("/seg")).data
        XCTAssertEqual(all, data)
        let middle = try await fetcher.fetch(server.url("/seg"), range: 100..<200).data
        XCTAssertEqual(middle, data.subdata(in: 100..<200))
        let sliced = try await fetcher.fetch(server.url("/whole"), range: 100..<200).data
        XCTAssertEqual(sliced, data.subdata(in: 100..<200))
        let missing = await error { _ = try await fetcher.fetch(self.server.url("/none")) }
        XCTAssertEqual((missing as? HTTPStatusError)?.status, 404)
        let huge = await error { _ = try await fetcher.fetch(self.server.url("/seg"), limit: 1000) }
        XCTAssertEqual((huge as? XDMError)?.kind, .invalid)
    }
}
