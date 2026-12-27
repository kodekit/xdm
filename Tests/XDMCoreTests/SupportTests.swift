import XCTest
@testable import XDMCore

final class SegmentMapTests: XCTestCase {
    /// Every connection at 1 MB/s.
    private let even: (SegmentMap.Segment) -> Double = { Double($0.remaining) / 1_048_576 }

    func testClaimsDivideTheFileEvenlyAndCoverIt() {
        var map = SegmentMap(total: 80 << 20)
        for _ in 0..<8 { XCTAssertNotNil(map.claim(secondsLeft: even)) }
        XCTAssertEqual(map.segments.count, 8)
        XCTAssertTrue(map.isValid)
        XCTAssertTrue(map.segments.allSatisfy { $0.end - $0.start == 10 << 20 })
    }

    func testIdleConnectionTakesHalfOfTheLargestRemainder() {
        var map = SegmentMap(total: 64 << 20)
        let a = map.claim(secondsLeft: even)!, b = map.claim(secondsLeft: even)!
        map.advance(b.start, by: 32 << 20)
        map.release(b.start)
        map.advance(a.start, by: 8 << 20) // 24 MB of a remain
        let c = map.claim(secondsLeft: even)!
        XCTAssertEqual(c.start, 20 << 20)
        XCTAssertEqual(c.end, 32 << 20)
        XCTAssertEqual(map[a.start]!.end, 20 << 20)
        XCTAssertTrue(map.isValid)
    }

    func testSlowConnectionIsHelpedBeforeAFastOneWithMoreLeft() {
        var map = SegmentMap(total: 64 << 20)
        let fast = map.claim(secondsLeft: even)!, slow = map.claim(secondsLeft: even)!
        map.advance(slow.start, by: 20 << 20) // 12 MB left at 0.5 MB/s, against 32 MB at 10 MB/s
        let next = map.claim { $0.start == fast.start ? Double($0.remaining) / 10_000_000 : Double($0.remaining) / 500_000 }!
        XCTAssertGreaterThan(next.start, slow.start)
        XCTAssertEqual(map[fast.start]!.end, 32 << 20)
    }

    func testReleasedWorkIsHandedOutBeforeAnythingIsSplit() {
        var map = SegmentMap(total: 10 << 20)
        let a = map.claim(secondsLeft: even)!, b = map.claim(secondsLeft: even)!
        map.advance(a.start, by: 100)
        map.release(a.start)
        XCTAssertEqual(map.claim(secondsLeft: even)!.position, 100)
        XCTAssertNotNil(map[b.start])
    }

    func testUnstartedWorkGoesBackToTheConnectionBeforeIt() {
        var map = SegmentMap(total: 10 << 20)
        let a = map.claim(secondsLeft: even)!, b = map.claim(secondsLeft: even)!
        map.advance(a.start, by: 100)
        map.release(b.start)
        XCTAssertNil(map[b.start])
        XCTAssertEqual(map[a.start]!.end, 10 << 20)
        XCTAssertTrue(map.isValid)
    }

    func testWorkThatIsNearlyDoneIsNotSplit() {
        var map = SegmentMap(total: 1 << 20)
        XCTAssertNotNil(map.claim(secondsLeft: even))
        XCTAssertNil(map.claim { _ in 0.9 })
        var tiny = SegmentMap(total: 100_000)
        XCTAssertNotNil(tiny.claim(secondsLeft: even))
        XCTAssertNil(tiny.claim { _ in 100 })
    }

    /// Random splitting, progress and abandonment must never lose or duplicate a byte.
    func testRandomScheduleAlwaysCompletesExactly() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let total = Int64.random(in: 1...(40 << 20), using: &generator)
            var map = SegmentMap(total: total), working: [Int64] = [], written: Int64 = 0
            while !map.isComplete {
                if working.count < 8, let s = map.claim(secondsLeft: { _ in Double.random(in: 0...4) }) { working.append(s.start) }
                guard let start = working.randomElement(using: &generator), let s = map[start] else { continue }
                let n = min(s.remaining, Int64.random(in: 0...(3 << 20), using: &generator))
                map.advance(start, by: n)
                written += n
                XCTAssertTrue(map.isValid)
                if map[start]!.isComplete || Int.random(in: 0..<6, using: &generator) == 0 {
                    map.release(start)
                    working.removeAll { $0 == start }
                    XCTAssertTrue(map.isValid)
                }
            }
            XCTAssertEqual(written, total)
            XCTAssertEqual(map.received, total)
        }
    }

    func testDamagedStateIsRejected() throws {
        let gap = #"{"total":100,"segments":[{"start":0,"end":40,"position":40},{"start":50,"end":100,"position":50}]}"#
        XCTAssertFalse(try JSONDecoder().decode(SegmentMap.self, from: Data(gap.utf8)).isValid)
        let short = #"{"total":100,"segments":[{"start":0,"end":40,"position":41}]}"#
        XCTAssertFalse(try JSONDecoder().decode(SegmentMap.self, from: Data(short.utf8)).isValid)
    }
}

final class CookieTests: XCTestCase {
    let jar = CookieJar([
        CookieRecord(name: "session", value: "s3cret", domain: ".example.com", secure: true),
        CookieRecord(name: "host", value: "h", domain: "www.example.com", hostOnly: true),
        CookieRecord(name: "deep", value: "d", domain: "example.com", path: "/a/b"),
        CookieRecord(name: "old", value: "x", domain: "example.com", expires: 1000),
    ])

    func testCookiesAreSentOnlyWhereTheyBelong() {
        let header = { self.jar.header(for: URL(string: $0)!) }
        XCTAssertEqual(header("https://www.example.com/"), "session=s3cret; host=h")
        XCTAssertEqual(header("https://cdn.example.com/x"), "session=s3cret")
        XCTAssertNil(header("http://cdn.example.com/x"), "secure cookie over plain HTTP")
        XCTAssertNil(header("https://notexample.com/"), "suffix must match on a dot")
        XCTAssertNil(header("https://example.com.evil.net/"))
        XCTAssertEqual(header("http://example.com/a/b/c"), "deep=d")
        XCTAssertNil(header("http://example.com/a/bc"), "path must match on a slash")
    }

    func testReadsTheCookieStringYtdlpAttachesToFormats() {
        var jar = CookieJar()
        jar.add(ytdlp: #"YSC=abc; Domain=.youtube.com; Path=/; Secure; Expires=0; VISITOR="x=y"; Domain=www.youtube.com; Path=/watch"#)
        XCTAssertEqual(jar.cookies.count, 2)
        XCTAssertEqual(jar.header(for: URL(string: "https://www.youtube.com/watch?v=1")!), "VISITOR=x=y; YSC=abc")
        XCTAssertEqual(jar.header(for: URL(string: "https://m.youtube.com/watch")!), "YSC=abc")
        jar = CookieJar()
        jar.add(ytdlp: "orphan=1")
        XCTAssertTrue(jar.isEmpty, "a cookie without a domain must not be sent anywhere")
    }

    func testNetscapeFileFormat() {
        let lines = jar.netscapeFile().split(separator: "\n").map(String.init)
        XCTAssertEqual(lines[0], "# Netscape HTTP Cookie File")
        // you-get drops cookies that have no end.
        XCTAssertTrue(lines.contains(".example.com\tTRUE\t/\tTRUE\t2147483647\tsession\ts3cret"), "\(lines)")
        XCTAssertTrue(lines.contains("www.example.com\tFALSE\t/\tFALSE\t2147483647\thost\th"), "\(lines)")
    }

    func testDecodesChromeCookies() throws {
        let json = #"{"name":"a","value":"b","domain":".x.com","hostOnly":false,"path":"/","secure":true,"httpOnly":true,"session":false,"expirationDate":4102444800.5,"sameSite":"lax","storeId":"0"}"#
        let cookie = try JSONDecoder().decode(CookieRecord.self, from: Data(json.utf8))
        XCTAssertEqual(cookie.domain, "x.com")
        XCTAssertEqual(cookie.expires, 4102444800.5)
        XCTAssertEqual(try JSONDecoder().decode(CookieRecord.self, from: JSONEncoder().encode(cookie)), cookie)
    }
}

final class FilenameTests: XCTestCase {
    private func name(_ disposition: String?, _ url: String = "https://x.com/path/file.zip", _ mime: String? = nil) -> String {
        Filename.suggested(disposition: disposition, url: URL(string: url)!, mimeType: mime)
    }

    func testContentDisposition() {
        XCTAssertEqual(name(#"attachment; filename="report; final.pdf""#), "report; final.pdf")
        XCTAssertEqual(name("attachment; filename=plain.zip"), "plain.zip")
        XCTAssertEqual(name("attachment; filename=\"x.bin\"; filename*=UTF-8''na%C3%AFve%20%E2%82%AC.txt"), "naïve €.txt")
        XCTAssertEqual(name("inline"), "file.zip")
        let latin = String(data: Data("attachment; filename=\"परीक्षा.mp4\"".utf8), encoding: .isoLatin1)!
        XCTAssertEqual(name(latin), "परीक्षा.mp4", "raw UTF-8 that HTTP stacks expose as Latin-1")
    }

    func testFallsBackToURLAndMIME() {
        XCTAssertEqual(name(nil, "https://x.com/a/My%20File.tar.gz?sig=1"), "My File.tar.gz")
        XCTAssertEqual(name(nil, "https://x.com/get", "video/mp4; codecs=avc1"), "get.mp4")
        XCTAssertEqual(name(nil, "https://x.com/", "application/pdf"), "download.pdf")
        XCTAssertEqual(name(nil, "https://x.com/get.php?id=7", "application/zip"), "get.zip")
        XCTAssertEqual(name(nil, "https://x.com/get.php?id=7", "application/octet-stream"), "get.php")
        XCTAssertEqual(name("attachment; filename=source.php", "https://x.com/get.php", "text/plain"), "source.php")
    }

    func testCannotEscapeTheDownloadFolder() {
        XCTAssertEqual(name(#"attachment; filename="../../etc/passwd""#), "-..-etc-passwd")
        XCTAssertEqual(name("attachment; filename*=UTF-8''..%2F..%2Fx.sh"), "-..-x.sh")
        XCTAssertEqual(name(#"attachment; filename=".bashrc""#), "bashrc")
        XCTAssertEqual(Filename.sanitize("a\u{0}b\nc"), "a b c")
        XCTAssertEqual(Filename.sanitize("..."), "download")
        XCTAssertEqual(Filename.sanitize(" .. Swipe left to see more. "), "Swipe left to see more")
    }

    func testLongNamesKeepTheirExtension() {
        let long = Filename.sanitize(String(repeating: "अ", count: 300) + ".mp4")
        XCTAssertLessThanOrEqual(long.utf8.count, 200)
        XCTAssertTrue(long.hasSuffix(".mp4"))
    }

    func testUniqueNames() throws {
        let scratch = Scratch()
        try Data().write(to: scratch["a.zip"])
        XCTAssertEqual(Filename.unique("a.zip", in: scratch.url).lastPathComponent, "a (1).zip")
        XCTAssertEqual(Filename.unique("a.zip", in: scratch.url, reserved: [scratch["a (1).zip"].path]).lastPathComponent, "a (2).zip")
        XCTAssertEqual(Filename.unique("b.zip", in: scratch.url).lastPathComponent, "b.zip")
    }

    func testCategoriesAndFormatting() {
        XCTAssertEqual(Category(filename: "x.MKV"), .video)
        XCTAssertEqual(Category(filename: "x.dmg"), .programs)
        XCTAssertEqual(Category(filename: "x"), .other)
        XCTAssertEqual(Format.bytes(0), "0 B")
        XCTAssertEqual(Format.bytes(282_209_171), "282 MB")
        XCTAssertEqual(Format.bytes(999_999), "1.00 MB")
        XCTAssertEqual(Format.duration(3725), "1h 2m")
        XCTAssertEqual(Format.clock(634.5), "10:35")
    }
}

final class RawFileTests: XCTestCase {
    func testReadsAndWrites() throws {
        let scratch = Scratch(), data = sampleData(700_001), file = scratch["whole"], copy = scratch["copy"]
        try data.write(to: file)
        for start in [0, 1, 262_144, 700_000, 700_001, 800_000] {
            let output = try PieceFile(copy)
            var pieces = 0
            try RawFile.read(file, from: start) { try output.write($0); pieces += 1 }
            try output.close()
            XCTAssertEqual(try Data(contentsOf: copy), data.dropFirst(start), "from \(start)")
            if start == 0 { XCTAssertGreaterThan(pieces, 2) }
        }
        XCTAssertEqual(RawFile.head(file, 5), [UInt8](data.prefix(5)))
        XCTAssertEqual(RawFile.head(file, 1 << 20).count, 700_001)
        XCTAssertEqual(RawFile.head(scratch["none"], 5), [])
    }

    func testSaysWhatIsWrong() throws {
        let scratch = Scratch()
        XCTAssertThrowsError(try RawFile.read(scratch["none"]) { _ in }) { XCTAssertEqual($0.localizedDescription, "The disk could not be used: No such file or directory") }
        XCTAssertThrowsError(try PieceFile(scratch["no folder/file"])) { XCTAssertEqual(($0 as? XDMError)?.kind, .disk) }
        XCTAssertEqual(XDMError.disk(ENOSPC).message, "The disk is full.")
        guard FileManager.default.fileExists(atPath: "/dev/full") else { return }
        let full = try PieceFile(URL(fileURLWithPath: "/dev/full"))
        XCTAssertThrowsError(try full.write(Data("x".utf8))) { XCTAssertEqual($0.localizedDescription, "The disk is full.") }
    }
}

final class CryptoTests: XCTestCase {
    private func hex(_ s: String) -> Data {
        var data = Data(), rest = Substring(s)
        while !rest.isEmpty { data.append(UInt8(rest.prefix(2), radix: 16)!); rest = rest.dropFirst(2) }
        return data
    }

    func testAESAgainstNISTVectors() throws {
        // SP 800-38A F.2.2, CBC-AES128.Decrypt
        let cipher = hex("7649abac8119b246cee98e9b12e9197d5086cb9b507219ee95db113a917678b273bed6b8e3c1743b7116e69e222295163ff1caa1681fac09120eca307586e1a7")
        let plain = hex("6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710")
        let key = hex("2b7e151628aed2a6abf7158809cf4f3c"), iv = hex("000102030405060708090a0b0c0d0e0f")
        // However the data is cut up, the result has to be the same.
        for size in [1, 7, 16, 17, 40, 64] {
            let decryptor = try CBCDecryptor(key: key, iv: iv)
            var result = Data(), rest = cipher[...]
            while !rest.isEmpty { result += try decryptor.update(rest.prefix(size)); rest = rest.dropFirst(size) }
            result += try decryptor.finish()
            XCTAssertEqual(result, plain, "in pieces of \(size)")
        }
        let short = try CBCDecryptor(key: key, iv: iv)
        _ = try short.update(cipher.dropLast())
        XCTAssertThrowsError(try short.finish())
        XCTAssertThrowsError(try CBCDecryptor(key: Data(count: 5), iv: iv))
    }

    func testSHA256() throws {
        let scratch = Scratch()
        try Data("abc".utf8).write(to: scratch["f"])
        XCTAssertEqual(try Crypto.sha256(ofFile: scratch["f"]), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        try Data().write(to: scratch["e"])
        XCTAssertEqual(try Crypto.sha256(ofFile: scratch["e"]), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        try Data(repeating: 0x61, count: 1_000_000).write(to: scratch["m"])
        XCTAssertEqual(try Crypto.sha256(ofFile: scratch["m"]), "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }
}

/// Numbers from websites can be anything, and converting an impossible one the usual way ends the program.
final class AbsurdNumberTests: XCTestCase {
    private let page = URL(string: "https://a.example/list.m3u8")!

    func testConversion() {
        XCTAssertEqual([1.9, -3, .nan, .infinity, -.infinity, 1e300].map { Int64(limiting: $0) }, [1, -3, 0, 1_000_000_000_000_000, -1_000_000_000_000_000, 1_000_000_000_000_000])
        XCTAssertEqual(Int32(limiting: 1e12), .max)
        XCTAssertEqual(Format.duration(1e300), "")
        XCTAssertFalse(Format.clock(1e300).isEmpty)
        XCTAssertFalse(Format.speed(.infinity).isEmpty)
    }

    func testPlaylist() throws {
        let text = """
        #EXTM3U
        #EXT-X-TARGETDURATION:1e300
        #EXT-X-MEDIA-SEQUENCE:9223372036854775807
        #EXTINF:nan,
        #EXT-X-BYTERANGE:9223372036854775807@9223372036854775807
        a.ts
        #EXTINF:-1,A television channel
        b.ts
        #EXTINF:1e300,
        c.ts
        #EXTINF:4.5,
        d.ts
        """
        guard case .media(let media) = try M3U8.parse(text, url: page) else { return XCTFail("not a media playlist") }
        XCTAssertEqual(media.segments.map(\.duration), [0, 0, 0, 4.5])
        XCTAssertEqual(media.targetDuration, 6)
        XCTAssertNil(media.segments[0].range)
    }

    func testFormats() throws {
        let values: [String: Any] = ["format_id": "1", "url": "https://a.example/1.mp4", "ext": "mp4", "protocol": "https", "height": 1e300, "width": -1e300, "fps": 1e300,
                                     "tbr": 1e300, "vcodec": "avc1", "acodec": "mp4a", "language_preference": 1e300, "audio_channels": 1e300]
        for more in [[:], ["filesize": 1e300], ["filesize_approx": -1e300]] {
            let format = try XCTUnwrap(MediaFormat(values.merging(more) { $1 }, order: 0))
            XCTAssertFalse(FormatPicker(formats: [format], duration: 1e300).qualities().isEmpty)
        }
    }

    func testServersAndCookies() throws {
        func answer(_ headers: [String: String]) -> HTTPURLResponse { HTTPURLResponse(url: page, statusCode: 206, httpVersion: nil, headerFields: headers)! }
        XCTAssertNil(answer(["Content-Range": "bytes 0-9223372036854775807/10"]).contentRange)
        XCTAssertNil(answer(["Retry-After": "nan"]).retryAfter)
        XCTAssertEqual(answer(["Retry-After": "inf"]).retryAfter, 60)
        var jar = CookieJar([CookieRecord(name: "a", value: "1", domain: "a.example", expires: 1e300), CookieRecord(name: "b", value: "2", domain: "a.example", expires: .nan)])
        XCTAssertEqual(jar.netscapeFile().components(separatedBy: "\t2147483647\t").count, 3)
        jar.absorb(answer(["Set-Cookie": "own=1; Path=/"]))
        jar.absorb(answer(["Set-Cookie": "foreign=1; Domain=bank.example; Path=/"]))
        XCTAssertEqual(jar.header(for: URL(string: "https://a.example/")!)?.contains("own=1"), true)
        XCTAssertNil(jar.header(for: URL(string: "https://bank.example/")!), "no site may set cookies for another one")
    }
}

final class TextTests: XCTestCase {
    func testLinksInText() {
        func links(_ text: String) -> [String] { Links.find(in: text).map(\.absoluteString) }
        XCTAssertEqual(links("Look (https://a.example/x_(1).zip), then http://b.example/?q=1&r=2."), ["https://a.example/x_(1).zip", "http://b.example/?q=1&r=2"])
        XCTAssertEqual(links("www.youtube.com/watch?v=abc\nhttps://youtu.be/abc\thttps://youtu.be/abc"), ["https://www.youtube.com/watch?v=abc", "https://youtu.be/abc"])
        XCTAssertEqual(links("<a href=\"https://a.example/b\">"), ["https://a.example/b"])
        XCTAssertEqual(links("https://a.example/ünï cöde"), ["https://a.example/%C3%BCn%C3%AF"])
        XCTAssertEqual(links("https://a.example/100%25"), ["https://a.example/100%25"])
        XCTAssertEqual(links("nothing here: a.example, ftp://x.example, mail@www.example.com https://"), [])
    }

    func testSummaries() {
        var item = Item(url: URL(string: "https://www.a.example/file.zip")!, folder: URL(fileURLWithPath: "/tmp"))
        XCTAssertEqual(item.summary(), "Waiting")
        item.state = .downloading
        XCTAssertEqual(item.summary(), "Starting…")
        var a = Activity()
        (a.received, a.total, a.fraction, a.speed, a.secondsLeft, a.connections) = (12_300_000, 45_000_000, 0.2733, 5_200_000, 6.3, 8)
        XCTAssertEqual(item.summary(a), "12.3 MB of 45.0 MB · 27 % · 5.20 MB/s · 6s left · 8 connections")
        (a.speed, a.isEstimate) = (0, true)
        XCTAssertEqual(item.summary(a), "12.3 MB of about 45.0 MB · 27 % · Waiting for the server · 8 connections")
        item.state = .finishing
        a.finishing = 0.5
        XCTAssertEqual(item.summary(a), "Putting the video together · 50 %")
        (item.state, item.received, item.total) = (.paused, 12_300_000, 45_000_000)
        XCTAssertEqual(item.summary(), "Paused · 12.3 MB of 45.0 MB")
        (item.state, item.note) = (.completed, "Two parts were missing.")
        XCTAssertEqual(item.summary(), "45.0 MB · a.example · Two parts were missing.")
        (item.state, item.error) = (.failed, "The disk is full.")
        XCTAssertEqual(item.summary(), "The disk is full.")
        var live = Activity()
        (live.received, live.speed, live.recorded) = (12_000_000, 1_200_000, 201)
        (item.state, item.isLive) = (.downloading, true)
        XCTAssertEqual(item.summary(live), "Recording · 3:21 · 12.0 MB · 1.20 MB/s")
    }

    /// A tool must die of a broken pipe and of being told to stop, even though XDM itself ignores both.
    func testToolsDoNotInheritIgnoredSignals() async throws {
        let before = signal(SIGPIPE, SIG_IGN)
        defer { signal(SIGPIPE, before) }
        let result = try await Subprocess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "yes | head -n 1; kill -TERM $$; echo survived"])
        XCTAssertEqual(result.text, "y\n")
        XCTAssertEqual(result.errors, "")
        XCTAssertEqual(result.status, 128 + SIGTERM)
    }
}

final class PrintoutTests: XCTestCase {
    /// What a window shows after these pieces have arrived one after the other.
    private func shown(_ pieces: [Data]) -> String {
        var printout = Printout(), text = Array("".utf16)
        for piece in pieces {
            let (drop, new) = printout.add(piece)
            XCTAssertLessThanOrEqual(drop, text.count)
            text.removeLast(min(drop, text.count))
            text += Array(new.utf16)
        }
        return String(decoding: text, as: UTF16.self)
    }

    func testProgressReplacesItself() {
        let raw = "Start\n\u{1B}[0;33m  1 %\u{1B}[0m\r 50 % ünïcödé 🎬\r100 %\r\ndone\r\n\u{1B}]0;title\u{7}next\rlast"
        let expected = "Start\n100 %\ndone\nlast", bytes = Data(raw.utf8)
        XCTAssertEqual(shown([bytes]), expected)
        for size in 1...7 {
            XCTAssertEqual(shown(stride(from: 0, to: bytes.count, by: size).map { bytes[$0..<min($0 + size, bytes.count)] }), expected, "\(size) bytes at a time")
        }
    }

    func testWhatIsNoText() {
        XCTAssertEqual(shown([Data([0x61, 0xFF, 0x62, 0x00, 0x07, 0x0A])]), "a\u{FFFD}b\n")
        XCTAssertEqual(shown([Data([0xC3]), Data([0x28])]), "\u{FFFD}(")
        XCTAssertEqual(shown([Data("a\n\n".utf8), Data("\rb".utf8)]), "a\n\nb")
    }
}
