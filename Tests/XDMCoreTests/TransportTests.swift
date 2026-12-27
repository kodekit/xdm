import XCTest
@testable import XDMCore

/// The ways data takes: libcurl for nearly everything, URLSession where that does not work.
final class TransportTests: XCTestCase {
    private var server: TestServer!
    private var scratch: Scratch!

    override func setUp() { Watchdog.start(for: name); server = TestServer(); scratch = Scratch(); Roads.forgetAll() }
    override func tearDown() { Watchdog.stop(); Roads.isForAll.with { $0 = false } }

    private func status(of body: () async throws -> Void) async -> Int? {
        do { try await body(); return nil } catch { return (error as? HTTPStatusError)?.status }
    }

    private func fetch(_ path: String) async throws -> Data { try await HTTPFetcher(context: HTTPContext()).fetch(server.url(path)).data }

    // MARK: Which way

    func testAServerThatTurnsCurlAwayGetsURLSession() async throws {
        Roads.isForAll.with { $0 = true }
        let data = sampleData(2_000_000)
        server.route("/f") { request, response in
            if request.number == 1 { return response.send(403) }
            let range = request.range!, end = min(range.to ?? data.count - 1, data.count - 1), body = data.subdata(in: range.from..<end + 1)
            response.send(206, ["Content-Range": "bytes \(range.from)-\(end)/\(data.count)"], body)
        }
        XCTAssertEqual(Roads.road(to: server.url("/f")), .curl)
        _ = try await HTTPDownload(url: server.url("/f"), context: HTTPContext(), part: scratch["part"], options: .init(connections: 4)).run()
        XCTAssertTrue(try Data(contentsOf: scratch["part"]) == data)
        XCTAssertEqual(Roads.road(to: server.url("/f")), .session, "remembered for the other connections")
    }

    func testARefusalByBothIsReportedOnce() async throws {
        Roads.isForAll.with { $0 = true }
        server.route("/f") { _, response in response.send(403) }
        let first = await status { _ = try await self.fetch("/f") }
        XCTAssertEqual(first, 403)
        XCTAssertEqual(server.count("/f"), 2)
        XCTAssertEqual(Roads.road(to: server.url("/f")), .curl, "nothing was learned")
    }

    func testAServerThatLikedCurlIsNotAskedTwice() async throws {
        Roads.isForAll.with { $0 = true }
        server.route("/good") { _, response in response.send(200, [:], Data("yes".utf8)) }
        server.route("/expired") { _, response in response.send(403) }
        _ = try await fetch("/good")
        _ = await status { _ = try await self.fetch("/expired") }
        XCTAssertEqual(server.count("/expired"), 1)
    }

    func testURLSessionFollowsTheSameRules() async throws {
        Roads.isForAll.with { $0 = true }
        let other = TestServer(), data = sampleData(300_000)
        other.file("/real", data)
        server.route("/start") { request, response in request.number == 1 ? response.send(429) : response.send(302, ["Location": "/next", "Set-Cookie": "a=1; Path=/"]) }
        server.route("/next") { _, response in response.send(302, ["Location": "http://localhost:\(other.port)/real"]) }
        let context = HTTPContext(headers: ["Authorization": "Bearer t"])
        let got = try await HTTPFetcher(context: context).fetch(server.url("/start"))
        XCTAssertTrue(got.data == data)
        XCTAssertEqual(server.seen("/next").first?.headers["cookie"], "a=1")
        XCTAssertEqual(server.seen("/next").first?.headers["authorization"], "Bearer t")
        XCTAssertNil(other.seen("/real").first?.headers["cookie"])
        XCTAssertNil(other.seen("/real").first?.headers["authorization"])
    }

    // MARK: Answers

    func testRedirectsThatNeverEnd() async throws {
        server.route("/around") { _, response in response.send(302, ["Location": "/around"]) }
        do {
            _ = try await fetch("/around")
            XCTFail("should have given up")
        } catch { XCTAssertEqual((error as? URLError)?.code, .httpTooManyRedirects) }
        XCTAssertEqual(server.count("/around"), 21)
    }

    func testRedirectToAnAddressThatWasNotEscaped() async throws {
        server.route("/go") { _, response in response.send(302, ["Location": "/a file (1) ü.txt?x=1 2"]) }
        server.route("/a%20file%20(1)%20%C3%BC.txt") { _, response in response.send(200, [:], Data("here".utf8)) }
        let data = try await fetch("/go")
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "here")
    }

    func testUnusualHeads() async throws {
        server.route("/odd") { request, response in
            if request.headers["cookie"] == nil {
                // Signs of life first, then two cookies in lines of their own.
                response.write(Data("HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 103 Early Hints\r\nLink: </style.css>\r\n\r\n".utf8))
                response.write(Data("HTTP/1.1 302 Found\r\nset-cookie: a=1; Path=/; Expires=Wed, 09 Jun 2099 10:18:14 GMT\r\nSet-Cookie: b=2\r\nLOCATION: /odd\r\nContent-Length: 0\r\n\r\n".utf8))
            } else {
                response.write(Data("HTTP/1.1 200 OK\r\ncontent-type:  Video/MP4 ; codecs=x\r\nX-Folded: one\r\n two\r\nX-Latin: caf\u{e9}\r\nContent-Length: 2\r\n\r\nok".unicodeScalars.map { UInt8($0.value) }))
            }
        }
        let (data, response) = try await HTTPFetcher(context: HTTPContext()).fetch(server.url("/odd"))
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok")
        XCTAssertEqual(server.seen("/odd").last?.headers["cookie"].map { Set($0.components(separatedBy: "; ")) }, ["a=1", "b=2"])
        XCTAssertEqual(response.contentType, "video/mp4")
        XCTAssertEqual(response.header("x-folded"), "one two")
        XCTAssertEqual(response.header("X-Latin"), "caf\u{e9}")
        XCTAssertEqual(response.length, 2)
    }

    func testAShortAnswerIsAnError() async throws {
        server.route("/short") { _, response in
            response.head(200, ["Content-Length": "100"])
            response.write(Data("only this".utf8))
            response.hangUp()
        }
        do { _ = try await fetch("/short"); XCTFail("accepted") } catch { XCTAssertEqual((error as? URLError)?.code, .networkConnectionLost) }
        do { _ = try await HTTPFetcher(context: HTTPContext()).fetch(URL(string: "http://127.0.0.1:1/")!); XCTFail("accepted") } catch {
            XCTAssertEqual((error as? URLError)?.code, .cannotConnectToHost)
        }
    }

    // MARK: The loop

    func testConnectionsAreKeptAndTheThreadEnds() async throws {
        server.route("/f") { _, response in response.send(200, [:], Data("x".utf8)) }
        let loop = CurlLoop(rest: 0.3), fetcher = HTTPFetcher(context: HTTPContext(), loop: loop)
        for _ in 0..<5 { _ = try await fetcher.fetch(server.url("/f")) }
        XCTAssertEqual(Set(server.seen("/f").map(\.connection)).count, 1, "one connection for all")
        XCTAssertTrue(loop.isRunning)
        try await Task.sleep(nanoseconds: 2_500_000_000)
        XCTAssertFalse(loop.isRunning, "nothing to do, no thread")
        _ = try await fetcher.fetch(server.url("/f"))
        XCTAssertTrue(loop.isRunning, "and back when needed")
    }

    func testManyAtOnce() async throws {
        let data = sampleData(200_000)
        server.file("/f", data)
        let loop = CurlLoop()
        try await withThrowingTaskGroup(of: Bool.self) { [server] group in
            for n in 0..<40 {
                group.addTask {
                    let fetcher = HTTPFetcher(context: HTTPContext(), loop: loop), from = Int64(n * 1000)
                    let part = try await fetcher.fetch(server!.url("/f"), range: from..<from + 100_000).data
                    return part == data.subdata(in: Int(from)..<Int(from) + 100_000)
                }
            }
            for try await isRight in group { XCTAssertTrue(isRight) }
        }
    }

    func testEndingARequestFromWithinItsOwnData() async throws {
        server.file("/f", Data(count: 3_000_000))
        let queue = DispatchQueue(label: "test"), loop = CurlLoop()
        for _ in 0..<20 {
            let connection = HTTPConnection(queue: queue, limiter: nil, loop: loop), request = HTTPContext().request(for: server.url("/f"))
            let count = Locked(0)
            let calls: Int = await withCheckedContinuation { continuation in
                queue.async {
                    connection.start(request, handler: .init(response: { _ in true }, data: { _ in
                        guard count.with({ $0 += 1; return $0 == 3 }) else { return }
                        connection.invalidate()
                        queue.asyncAfter(deadline: .now() + 0.02) { continuation.resume(returning: count.current) }
                    }, finish: { _ in count.with { $0 += 100 } }))
                }
            }
            XCTAssertEqual(calls, 3, "nothing may follow")
        }
    }

    func testMessagesAreInPlainWords() {
        for code: URLError.Code in [.timedOut, .cannotFindHost, .networkConnectionLost, .serverCertificateUntrusted, .httpTooManyRedirects] {
            let text = HTTPDownload.describe(URLError(code)).message
            XCTAssertFalse(text.contains("NSURL") || text.contains("error"), text)
        }
    }
}
