import XCTest
@testable import XDMCore

final class M3U8Tests: XCTestCase {
    private let base = URL(string: "https://cdn.example.com/v/master.m3u8?token=1")!

    private func master(_ text: String) throws -> M3U8.Master {
        guard case .master(let m) = try M3U8.parse(text, url: base) else { throw XDMError(.invalid, "not a master playlist") }
        return m
    }
    private func media(_ text: String) throws -> M3U8.Media {
        guard case .media(let m) = try M3U8.parse(text, url: base) else { throw XDMError(.invalid, "not a media playlist") }
        return m
    }

    func testMaster() throws {
        let m = try master("""
        \u{FEFF}#EXTM3U\r
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="Deutsch",LANGUAGE="de",URI="de.m3u8"\r
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="aac",NAME="English, main",LANGUAGE="en",DEFAULT=YES,URI="en.m3u8"\r
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="muxed",NAME="x",DEFAULT=YES\r
        #EXT-X-STREAM-INF:BANDWIDTH=5000000,AVERAGE-BANDWIDTH=4000000,RESOLUTION=1920x1080,FRAME-RATE=59.940,CODECS="avc1.64002a,mp4a.40.2",AUDIO="aac"\r
        1080/index.m3u8\r
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360,CODECS="hvc1.2.4.L93.B0",VIDEO-RANGE=PQ,AUDIO="muxed"\r
        /abs/360.m3u8?x=1&y=2\r
        #EXT-X-I-FRAME-STREAM-INF:BANDWIDTH=1000,URI="iframes.m3u8"\r
        #EXT-X-STREAM-INF:BANDWIDTH=64000,CODECS="mp4a.40.5"\r
        audio only.m3u8\r
        """)
        XCTAssertEqual(m.variants.map(\.height), [1080, 360, nil])
        XCTAssertEqual(m.variants[0].url.absoluteString, "https://cdn.example.com/v/1080/index.m3u8")
        XCTAssertEqual(m.variants[1].url.absoluteString, "https://cdn.example.com/abs/360.m3u8?x=1&y=2")
        XCTAssertEqual(m.variants[2].url.absoluteString, "https://cdn.example.com/v/audio%20only.m3u8")
        XCTAssertEqual(m.variants[0].averageBandwidth, 4_000_000)
        XCTAssertEqual(m.variants[0].frameRate!, 59.94, accuracy: 0.001)
        XCTAssertEqual(m.variants[0].codecs, ["avc1.64002a", "mp4a.40.2"])
        XCTAssertTrue(m.variants[1].isHDR)
        XCTAssertFalse(m.variants[2].hasVideo)
        XCTAssertEqual(m.audio(for: m.variants[0])?.name, "English, main")
        XCTAssertNil(m.audio(for: m.variants[1]), "sound inside the video needs no second download")
        XCTAssertFalse(m.usesDRM)
    }

    func testMedia() throws {
        let m = try media("""
        #EXTM3U
        #EXT-X-TARGETDURATION:6
        #EXT-X-MEDIA-SEQUENCE:100
        #EXT-X-MAP:URI="init.mp4",BYTERANGE="700@0"
        #EXTINF:5.5,title, with comma
        #EXT-X-BYTERANGE:1000@700
        all.mp4
        #EXTINF:4
        #EXT-X-BYTERANGE:500
        all.mp4
        # just a comment
        #EXT-X-GAP
        #EXTINF:4,
        gone.mp4
        #EXT-X-DISCONTINUITY
        #EXT-X-KEY:METHOD=AES-128,URI="k?id=1",IV=0xAB
        #EXTINF:3,
        other.mp4
        #EXT-X-KEY:METHOD=NONE
        #EXTINF:3,
        clear.mp4
        #EXT-X-ENDLIST
        """)
        XCTAssertTrue(m.isComplete)
        XCTAssertEqual(m.segments.map(\.sequence), [100, 101, 103, 104])
        XCTAssertEqual(m.segments.map(\.range), [700..<1700, 1700..<2200, nil, nil])
        XCTAssertEqual(m.segments.map(\.startsDiscontinuity), [false, false, true, false])
        XCTAssertEqual(m.segments[0].map?.range, 0..<700)
        XCTAssertEqual(m.segments[2].key?.url.absoluteString, "https://cdn.example.com/v/k?id=1")
        XCTAssertEqual(m.segments[2].key?.iv, Data(count: 15) + [0xab])
        XCTAssertNil(m.segments[3].key)
        XCTAssertEqual(m.duration, 15.5)
        XCTAssertNil(m.protection)
    }

    func testVariables() throws {
        let m = try media("#EXTM3U\n#EXT-X-DEFINE:NAME=\"host\",VALUE=\"https://b.example\"\n#EXT-X-DEFINE:QUERYPARAM=\"token\"\n#EXTINF:1,\n{$host}/a.ts?t={$token}\n#EXT-X-ENDLIST")
        XCTAssertEqual(m.segments[0].url.absoluteString, "https://b.example/a.ts?t=1")
    }

    func testRecognisesDRM() throws {
        let fairplay = "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n"
        let widevine = "#EXT-X-KEY:METHOD=SAMPLE-AES-CTR,URI=\"data:text/plain;base64,AAAA\",KEYFORMAT=\"urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed\"\n"
        let plain = "#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n", segment = "#EXTINF:1,\na.ts\n"
        XCTAssertEqual(try media("#EXTM3U\n" + fairplay + widevine + segment).protection, .drm)
        XCTAssertEqual(try media("#EXTM3U\n" + plain + segment + fairplay + segment).protection, .drm, "an earlier ordinary key must not hide it")
        XCTAssertNil(try media("#EXTM3U\n" + fairplay + plain + segment).protection, "an ordinary key is offered as well")
        XCTAssertNil(try media("#EXTM3U\n" + plain + fairplay + segment).protection)
        XCTAssertEqual(try media("#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"k\"\n" + segment).protection, .unsupported("SAMPLE-AES"))
        XCTAssertTrue(try master("#EXTM3U\n#EXT-X-SESSION-KEY:METHOD=SAMPLE-AES,URI=\"skd://x\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n#EXT-X-STREAM-INF:BANDWIDTH=1\na.m3u8").usesDRM)
    }

    func testRejectsWhatIsNotAPlaylist() {
        XCTAssertThrowsError(try M3U8.parse("<html>sorry</html>", url: base))
        XCTAssertThrowsError(try M3U8.parse("", url: base))
        XCTAssertTrue(M3U8.looksLikePlaylist(Data("\n #EXTM3U\n".utf8)))
        XCTAssertFalse(M3U8.looksLikePlaylist(Data("nope".utf8)))
    }

    func testContainers() {
        func container(_ text: String = "", _ bytes: [UInt8] = []) -> Container { Container(head: Array(text.utf8) + bytes) }
        var ts = [UInt8](repeating: 0, count: 400)
        (ts[0], ts[188]) = (0x47, 0x47)
        XCTAssertEqual(Container(head: ts), .ts)
        XCTAssertEqual(container("\0\0\0\u{18}ftypmp42"), .mp4)
        XCTAssertEqual(container("", [0x1a, 0x45, 0xdf, 0xa3, 1]), .webm)
        XCTAssertEqual(container("", [0xff, 0xf1, 0x50]), .aac)
        XCTAssertEqual(container("ID3", [4, 0, 0, 0, 0, 0, 2, 9, 9, 0xff, 0xfb]), .mp3)
        XCTAssertEqual(container("ID3", [4, 0, 0, 0, 0, 0, 2, 9, 9, 0xff, 0xf1]), .aac)
        XCTAssertEqual(container("WEBVTT\n"), .vtt)
        XCTAssertEqual(container(), .unknown)
    }
}

final class StreamDownloadTests: XCTestCase {
    private var server: TestServer!
    private var scratch: Scratch!
    override func setUp() { Watchdog.start(for: name); server = TestServer(); scratch = Scratch() }
    override func tearDown() { Watchdog.stop() }

    private func stream(_ path: String, connections: Int = 6, limiter: RateLimiter? = nil) -> StreamDownload {
        StreamDownload(source: .playlist(server.url(path)), context: HTTPContext(headers: ["Referer": "http://site/"]), folder: scratch["s"], connections: connections, limiter: limiter)
    }

    /// Joins what the local playlist refers to, the way a player would read it.
    private func contents(_ track: StreamDownload.Track) throws -> Data {
        guard track.isPlaylist else { return try track.inputs.reduce(Data()) { $0 + (try Data(contentsOf: $1)) } }
        guard case .media(let media) = try M3U8.parse(String(contentsOf: track.inputs[0], encoding: .utf8), url: track.inputs[0]) else { return Data() }
        XCTAssertTrue(media.isComplete)
        var data = Data(), map: M3U8.Map?
        for s in media.segments {
            if s.map != map, let new = s.map { data += try Data(contentsOf: new.url) }
            map = s.map
            data += try Data(contentsOf: s.url)
        }
        return data
    }

    private func playlist(_ names: [String], header: String = "", complete: Bool = true, first: Int = 0) -> String {
        "#EXTM3U\n#EXT-X-TARGETDURATION:1\n#EXT-X-MEDIA-SEQUENCE:\(first)\n\(header)" + names.map { "#EXTINF:1.001,\n\($0)\n" }.joined() + (complete ? "#EXT-X-ENDLIST\n" : "")
    }

    private func error(_ body: () async throws -> Void) async -> XDMError? {
        do { try await body(); return nil } catch { return error as? XDMError }
    }

    func testDownloadsPiecesInParallelAndInOrder() async throws {
        let pieces = (0..<24).map { sampleData(60_000 + $0 * 1000, seed: UInt64($0 + 1)) }
        for (i, piece) in pieces.enumerated() { server.file("/p\(i)", piece, .init(rate: 400_000)) } // ~0.17 s each, 4 s one by one
        server.route("/m.m3u8") { [self] in $1.send(200, "application/vnd.apple.mpegurl", playlist(pieces.indices.map { "p\($0)" })) }
        let start = Date(), download = stream("/m.m3u8", connections: 8)
        let track = try await download.run()
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
        XCTAssertEqual(try contents(track), pieces.reduce(Data(), +))
        XCTAssertEqual(track.duration, 24 * 1.001, accuracy: 0.01)
        XCTAssertEqual(download.progress.finishedPieces, 24)
        XCTAssertEqual(download.progress.received, Int64(pieces.reduce(0) { $0 + $1.count }))
        XCTAssertEqual(download.progress.total, download.progress.received)
        XCTAssertEqual(server.seen("/p0").first?.headers["referer"], "http://site/")
        XCTAssertLessThanOrEqual(server.connections, 9, "connections should be reused")
    }

    func testStepsThroughAMasterPlaylist() async throws {
        server.route("/master.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\nlow.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=9\nhigh.m3u8\n") }
        server.route("/high.m3u8") { [self] in $1.send(200, "x", playlist(["a"])) }
        server.file("/a", sampleData(100))
        let track = try await stream("/master.m3u8").run()
        XCTAssertEqual(try contents(track), sampleData(100))
    }

    func testDecryptsWithExplicitAndImpliedIV() async throws {
        let bytes = Data(hexString: "6c7e6676e13e89337aa66ecdee3ff56daa5e0c7d7873242ad3b663aa43cd592f1694500c4ffb537614974ee75b84e929")
        server.file("/s7", bytes)
        server.file("/s8", bytes)
        server.file("/init", Data(hexString: "cf7acda1dbb7b9ee93505bc43258b29d"))
        server.file("/key", Data((0..<16).map { UInt8($0) }))
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(["s7", "s8"], header:
            "#EXT-X-KEY:METHOD=AES-128,URI=\"key\",IV=0xaa\n#EXT-X-MAP:URI=\"init\"\n#EXT-X-KEY:METHOD=AES-128,URI=\"key\"\n", first: 7)) }
        let track = try await stream("/m.m3u8").run()
        XCTAssertEqual(String(decoding: try contents(track), as: UTF8.self),
                       "INIT sectionsegment number 7 has its own wordssegment number 8 has its own words")
        XCTAssertEqual(server.count("/key"), 1, "the key is only fetched once")
        XCTAssertEqual(server.count("/init"), 1)
    }

    func testByteRangesOfOneFile() async throws {
        let data = sampleData(50_000)
        for (path, ranges) in [("/ranged", true), ("/whole", false)] {
            server.file(path, data, .init(ranges: ranges))
            server.route("/m.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXT-X-MAP:URI=\"\(path)\",BYTERANGE=\"1000@0\"\n#EXTINF:1,\n#EXT-X-BYTERANGE:20000@1000\n\(path)\n#EXTINF:1,\n#EXT-X-BYTERANGE:29000\n\(path)\n#EXT-X-ENDLIST") }
            let track = try await StreamDownload(source: .playlist(server.url("/m.m3u8")), context: HTTPContext(), folder: scratch["f" + path]).run()
            XCTAssertEqual(try contents(track), data, path)
        }
    }

    func testRetriesAndGapsAndFailures() async throws {
        let good = sampleData(5000)
        server.route("/busy") { $0.number < 3 ? $1.send(503, ["Retry-After": "0"]) : $1.send(200, [:], good) }
        server.file("/cut", good, .init(cutAfter: 1000, cuts: 2))
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(["busy", "cut"])) }
        let first = stream("/m.m3u8"), result = try await first.run()
        XCTAssertEqual(try contents(result), good + good)
        XCTAssertEqual(first.progress.received, 10_000, "failed attempts must not count")

        // One piece in a hundred is missing: worth keeping the rest, but it has to be reported.
        for i in 0..<100 where i != 50 { server.file("/q\(i)", Data([UInt8(i)])) }
        server.route("/n.m3u8") { [self] in $1.send(200, "x", playlist((0..<100).map { "q\($0)" })) }
        let track = try await StreamDownload(source: .playlist(server.url("/n.m3u8")), context: HTTPContext(), folder: scratch["n"]).run()
        XCTAssertEqual(track.missing, 1)
        XCTAssertEqual(try contents(track).count, 99)

        server.route("/o.m3u8") { [self] in $1.send(200, "x", playlist(["none1", "none2", "none3"])) }
        let failure = await error { _ = try await StreamDownload(source: .playlist(self.server.url("/o.m3u8")), context: HTTPContext(), folder: self.scratch["o"]).run() }
        XCTAssertEqual(failure?.kind, .http)
    }

    func testRefusesDRM() async throws {
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(["a"], header: "#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://k\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n")) }
        let failure = await error { _ = try await self.stream("/m.m3u8").run() }
        XCTAssertEqual(failure?.kind, .drm)
        XCTAssertEqual(server.count("/a"), 0)
    }

    func testPauseKeepsFinishedPiecesEvenIfAddressesChange() async throws {
        let pieces = (0..<20).map { sampleData(20_000, seed: UInt64($0 + 1)) }
        for (i, piece) in pieces.enumerated() {
            server.route("/old/\(i)") { usleep(100_000); $1.send(200, [:], piece) }
            server.file("/new/\(i)", piece)
        }
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(pieces.indices.map { "old/\($0)?sig=a" })) }
        let first = stream("/m.m3u8", connections: 2)
        let task = Task { try await first.run() }
        try await Task.sleep(nanoseconds: 650_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("should have been cancelled") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        let done = first.progress.finishedPieces
        XCTAssertGreaterThan(done, 4)
        XCTAssertLessThan(done, 20)

        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(pieces.indices.map { "new/\($0)?sig=b" })) }
        let track = try await stream("/m.m3u8").run()
        XCTAssertEqual(try contents(track), pieces.reduce(Data(), +))
        // A look at two of the old ones shows that it is the same picture, not another quality.
        XCTAssertEqual(server.requests.filter { $0.path.hasPrefix("/new/") }.count, 20 - done + 2)

        // Neither may another quality, whose pieces last just as long.
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(pieces.indices.map { "large/\($0)" })) }
        let large = pieces.indices.map { sampleData(60_000, seed: UInt64($0 + 100)) }
        for (i, piece) in large.enumerated() { server.file("/large/\(i)", piece) }
        let quality = try await stream("/m.m3u8").run()
        XCTAssertEqual(try contents(quality), large.reduce(Data(), +))

        // A different stream at the same place must not inherit the old pieces.
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(["new/3"])) }
        let other = try await stream("/m.m3u8").run()
        XCTAssertEqual(try contents(other), pieces[3])
    }

    private func live(_ published: Locked<Int>, ends: Locked<Bool>, in folder: String = "") {
        for i in 0..<200 { server.file("\(folder)/l\(i)", Data("[\(i)]".utf8)) }
        server.route("\(folder)/live.m3u8") { [self] _, response in
            let count = published.current, from = max(0, count - 4) // a sliding window of four
            response.send(200, "x", playlist((from..<count).map { "l\($0)" }, complete: ends.current, first: from))
        }
    }

    func testRecordsLiveStreamUntilItEnds() async throws {
        let published = Locked(3), ends = Locked(false)
        live(published, ends: ends)
        let download = stream("/live.m3u8")
        let task = Task { try await download.run() }
        for _ in 0..<5 { try await Task.sleep(nanoseconds: 700_000_000); published.with { $0 += 1 } }
        XCTAssertTrue(download.progress.isLive)
        ends.with { $0 = true }
        let track = try await task.value
        XCTAssertEqual(String(decoding: try contents(track), as: UTF8.self), "[0][1][2][3][4][5][6][7]")
    }

    /// The address people see is often only the way to a server nearby.
    func testRecordsThroughAListAndARedirect() async throws {
        let published = Locked(3), ends = Locked(false)
        live(published, ends: ends, in: "/edge")
        server.route("/all.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=1\ngo.m3u8\n") }
        server.route("/go.m3u8") { $1.send(302, ["Location": "/edge/live.m3u8"]) }
        let download = stream("/all.m3u8"), task = Task { try await download.run() }
        for _ in 0..<3 { try await Task.sleep(nanoseconds: 700_000_000); published.with { $0 += 1 } }
        ends.with { $0 = true }
        let track = try await task.value
        XCTAssertEqual(String(decoding: try contents(track), as: UTF8.self), "[0][1][2][3][4][5]")
        XCTAssertEqual(track.missing, 0)
    }

    func testStoppingALiveRecordingKeepsIt() async throws {
        let published = Locked(4), ends = Locked(false)
        live(published, ends: ends)
        let download = stream("/live.m3u8")
        let task = Task { try await download.run() }
        try await Task.sleep(nanoseconds: 600_000_000)
        download.stop()
        let track = try await task.value
        XCTAssertEqual(String(decoding: try contents(track), as: UTF8.self), "[0][1][2][3]")
        // Asking again, for example because finishing the file failed, must return the recording and not start a new one.
        published.with { $0 = 100 }
        let again = try await stream("/live.m3u8").run()
        XCTAssertEqual(String(decoding: try contents(again), as: UTF8.self), "[0][1][2][3]")
    }

    func testInterruptedLiveRecordingIsSalvaged() async throws {
        let published = Locked(4), ends = Locked(false)
        live(published, ends: ends)
        let task = Task { try await self.stream("/live.m3u8").run() }
        try await Task.sleep(nanoseconds: 600_000_000)
        task.cancel()
        _ = try? await task.value
        published.with { $0 = 100 }
        let track = try await stream("/live.m3u8").run()
        XCTAssertEqual(String(decoding: try contents(track), as: UTF8.self), "[0][1][2][3]")
    }

    func testFragmentsAreJoinedIntoOneFile() async throws {
        let pieces = (0..<10).map { sampleData(9000, seed: UInt64($0 + 1)) }
        for (i, piece) in pieces.enumerated() { server.file("/d\(i)", piece) }
        let source = StreamDownload.Source.fragments(pieces.indices.map { .init(url: server.url("/d\($0)")) })
        let make = { StreamDownload(source: source, context: HTTPContext(), folder: self.scratch["d"]) }
        let track = try await make().run()
        XCTAssertFalse(track.isPlaylist)
        XCTAssertEqual(try Data(contentsOf: track.inputs[0]), pieces.reduce(Data(), +))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch["d"].path).filter { $0.hasSuffix(".seg") }, [])
        let before = server.requests.count
        _ = try await make().run()
        XCTAssertEqual(server.requests.count, before, "already joined, nothing to fetch")
    }

    func testDifferentInitializationSectionsBecomeSeparateFiles() async throws {
        for name in ["i1", "i2", "i1copy", "a", "b", "c", "d"] { server.file("/" + name, Data((name == "i1copy" ? "i1" : name).utf8)) }
        server.route("/m.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXT-X-MAP:URI=\"i1\"\n#EXTINF:1,\na\n#EXT-X-MAP:URI=\"i1copy\"\n#EXTINF:1,\nb\n#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"i2\"\n#EXTINF:1,\nc\n#EXT-X-DISCONTINUITY\n#EXT-X-MAP:URI=\"i1\"\n#EXTINF:1,\nd\n#EXT-X-ENDLIST") }
        let track = try await stream("/m.m3u8").run()
        XCTAssertEqual(try track.inputs.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) }, ["i1ab", "i2c", "i1d"])
    }

    func testUnmasksPiecesDisguisedAsImages() async throws {
        var ts = Data(count: 188 * 6)
        for i in 0..<6 { ts[i * 188] = 0x47 }
        let png = Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) + sampleData(300)
        server.file("/a", png + ts)
        server.file("/b", ts)
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(["a", "b"])) }
        let track = try await stream("/m.m3u8").run()
        XCTAssertEqual(try contents(track), ts + ts)
        XCTAssertEqual(track.container, .ts)
        server.route("/login") { $1.send(200, "text/html", "<!DOCTYPE html><p>Sign in") }
        server.route("/n.m3u8") { [self] in $1.send(200, "x", playlist(["login"])) }
        let failure = await error { _ = try await StreamDownload(source: .playlist(self.server.url("/n.m3u8")), context: HTTPContext(), folder: self.scratch["n"]).run() }
        XCTAssertEqual(failure?.kind, .expired)
    }

    func testSpeedLimit() async throws {
        for i in 0..<30 { server.file("/p\(i)", sampleData(100_000)) }
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist((0..<30).map { "p\($0)" })) }
        let start = Date()
        _ = try await stream("/m.m3u8", limiter: RateLimiter(bytesPerSecond: 1_500_000)).run()
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertGreaterThan(elapsed, 1.2, "3 MB at 1.5 MB/s")
        XCTAssertLessThan(elapsed, 4)
    }

    func testLowSpeedLimitMeansFewConnections() async throws {
        server.file("/p", sampleData(50_000), .init(rate: 500_000)) // a tenth of a second each
        server.route("/m.m3u8") { [self] in $1.send(200, "x", playlist(Array(repeating: "p", count: 40))) }
        let limiter = RateLimiter(bytesPerSecond: 600_000), download = stream("/m.m3u8", limiter: limiter), task = Task { try await download.run() }
        while download.progress.finishedPieces < 8 { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(server.peakActive("/p"), 2)
        XCTAssertEqual(download.progress.connections, 2)
        limiter.bytesPerSecond = 0
        _ = try await task.value
        XCTAssertEqual(server.peakActive("/p"), 6, "without a limit the others join in")
    }
}

extension Data {
    init(hexString text: String) {
        var bytes: [UInt8] = [], rest = Substring(text)
        while !rest.isEmpty { bytes.append(UInt8(rest.prefix(2), radix: 16)!); rest = rest.dropFirst(2) }
        self.init(bytes)
    }
}
