import XCTest
@testable import XDMCore

final class QualityTests: XCTestCase {
    private func picker(_ name: String, _ preference: Preference = .compatible) throws -> FormatPicker {
        let json = try fixtureJSON(name)
        let formats = (json["formats"] as! [[String: Any]]).enumerated().compactMap { MediaFormat($1, order: $0) }.filter { $0.proto != "mhtml" }
        return FormatPicker(formats: formats, duration: json["duration"] as? Double, preference: preference)
    }

    func testYouTubeMenu() throws {
        let rows = try picker("youtube.json").qualities(), main = rows.filter { !$0.isAlternate && !$0.isTrack }
        XCTAssertEqual(main.map(\.label), ["2160p60", "1440p60", "1080p60", "720p60", "480p", "360p", "240p", "144p", "M4A", "Dolby Digital+", "Dolby Digital", "Opus", "MP3"])
        let best = main[0], full = main[2]
        XCTAssertEqual(best.container, "webm")
        XCTAssertEqual(best.codecs, "VP9 + Opus")
        XCTAssertEqual(full.id, "299+140")
        XCTAssertEqual(full.container, "mp4")
        XCTAssertEqual(full.codecs, "H.264 + AAC")
        XCTAssertFalse(full.isEstimate)
        XCTAssertGreaterThan(full.bytes!, 282_209_171)
        XCTAssertTrue(main.filter { $0.kind == .video && $0.height! <= 1080 }.allSatisfy { $0.container == "mp4" && $0.codecs.hasPrefix("H.264") })
        XCTAssertTrue(main.allSatisfy { !$0.isSilent && $0.bytes != nil })
        XCTAssertTrue(rows.contains { $0.isAlternate && $0.height == 2160 && $0.container == "mp4" && $0.codecs == "AV1 + AAC" })
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count)
        XCTAssertEqual(main.filter { $0.kind == .audio }.map(\.id), ["m4a:140", "m4a:328", "m4a:380", "sound:251", "mp3:251"], "every encoding as it is, and one that every player knows")
        XCTAssertEqual(main.filter { $0.kind == .audio }.map(\.container), ["m4a", "m4a", "m4a", "opus", "mp3"])
        let tracks = rows.filter(\.isTrack), sizes = rows.map { $0.bytes ?? 0 }
        XCTAssertFalse(tracks.isEmpty)
        XCTAssertTrue(tracks.allSatisfy { $0.id.hasPrefix("raw:") && !$0.isAlternate })
        XCTAssertTrue(sizes.allSatisfy { $0 >= 0 })
    }

    func testPreferringEfficientEncodings() throws {
        let rows = try picker("youtube.json", .efficient).qualities()
        XCTAssertEqual(rows[0].label, "2160p60")
        XCTAssertFalse(rows.first { $0.height == 1080 }!.codecs.hasPrefix("H.264"))
    }

    func testFacebookKeepsNamedFiles() throws {
        let rows = try picker("facebook.json").qualities().filter { !$0.isAlternate && !$0.isTrack }
        XCTAssertEqual(rows.map(\.label), ["720p", "540p", "360p", "HD", "SD", "M4A", "MP3"])
        XCTAssertEqual(rows.first { $0.label == "HD" }!.container, "mp4")
    }

    private func format(_ values: [String: Any], _ order: Int = 0) -> MediaFormat {
        MediaFormat(["format_id": "f\(order)", "url": "https://a/\(order)", "ext": "mp4", "protocol": "https"].merging(values) { $1 }, order: order)!
    }

    func testResolutionNames() {
        func name(_ w: Int?, _ h: Int, _ note: String? = nil) -> Int? {
            var v: [String: Any] = ["height": h]
            if let w { v["width"] = w }
            if let note { v["format_note"] = note }
            return format(v).tier
        }
        XCTAssertEqual(name(1920, 1080), 1080)
        XCTAssertEqual(name(1080, 1920), 1080, "portrait")
        XCTAssertEqual(name(1920, 800), 1080, "cinema format")
        XCTAssertEqual(name(360, 636), 360)
        XCTAssertEqual(name(472, 840), 480)
        XCTAssertEqual(name(640, 480), 480)
        XCTAssertEqual(name(854, 480), 480)
        XCTAssertEqual(name(1080, 1080), 1080)
        XCTAssertEqual(name(nil, 720), 720)
        XCTAssertEqual(name(1920, 960, "1080p60"), 1080)
        XCTAssertEqual(name(512, 288), 288)
    }

    func testChoosesTheOriginalLanguage() {
        let picker = FormatPicker(formats: [
            format(["vcodec": "none", "acodec": "mp4a.40.2", "language": "de", "language_preference": -1, "tbr": 256.0, "ext": "m4a"], 1),
            format(["vcodec": "none", "acodec": "opus", "language": "en", "language_preference": 10, "tbr": 130.0, "ext": "webm"], 2),
            format(["vcodec": "none", "acodec": "opus", "language": "en", "language_preference": 10, "tbr": 130.0, "ext": "webm", "format_note": "medium, DRC"], 3),
            format(["vcodec": "avc1.4d401f", "acodec": "none", "height": 720, "width": 1280], 4),
        ], duration: 100)
        XCTAssertEqual(picker.qualities().first?.id, "f4+f2")
        XCTAssertEqual(picker.qualities().first?.container, "mkv")
    }

    func testContainers() {
        func container(_ video: String, _ sound: String?, _ ext: String = "mp4") -> String? {
            let sounds = sound.map { [format(["vcodec": "none", "acodec": $0, "tbr": 100.0, "ext": "m4a"], 2)] } ?? []
            return FormatPicker(formats: [format(["vcodec": video, "acodec": "none", "height": 720, "width": 1280, "ext": ext, "protocol": "m3u8_native"], 1)] + sounds, duration: 5).qualities().first?.container
        }
        XCTAssertEqual(container("vp09.00.40.08", "mp4a.40.5"), "mp4", "Facebook")
        XCTAssertEqual(container("vp9", "opus", "webm"), "webm")
        XCTAssertEqual(container("vp9", nil, "webm"), "webm")
        XCTAssertEqual(container("vp09.00.40.08", nil), "mp4")
        XCTAssertEqual(container("av01.0.08M.08", "opus"), "webm")
        XCTAssertEqual(container("av01.0.08M.08", "mp4a.40.2"), "mp4")
        XCTAssertEqual(container("avc1.640028", "opus"), "mkv")
        XCTAssertEqual(container("vp8", "mp4a.40.2"), "mkv")
    }

    func testSilentVideoSaysSo() {
        let row = FormatPicker(formats: [format(["vcodec": "avc1", "acodec": "none", "height": 720, "width": 1280])], duration: 5).qualities()
        XCTAssertEqual(row.count, 1)
        XCTAssertTrue(row[0].isSilent)
    }

    /// PeerTube says nothing about what is inside its files.
    func testSoundWithoutDetailsIsNoVideo() {
        let formats = [format(["format_id": "Audio_only", "filesize": 3_876_842], 0), format(["format_id": "480p-1", "height": 480, "filesize": 23_049_214], 1),
                       format(["format_id": "1080p-1", "height": 1080, "filesize": 226_484_097], 2)]
        let rows = FormatPicker(formats: formats, duration: 238).qualities().filter { !$0.isTrack }
        XCTAssertEqual(rows.map(\.label), ["1080p", "480p", "M4A", "MP3"])
        XCTAssertEqual(rows.map(\.id), ["1080p-1", "480p-1", "m4a:Audio_only", "mp3:Audio_only"])
        XCTAssertEqual(rows[2].bytes, 3_876_842)
    }

    func testAudioFromAModestVideo() {
        let formats = [(240, 300.0), (480, 1000.0), (1080, 5000.0)].enumerated().map { format(["vcodec": "avc1", "acodec": "mp4a.40.2", "height": $1.0, "tbr": $1.1], $0) }
        let rows = FormatPicker(formats: formats, duration: 60).qualities()
        XCTAssertEqual(rows.first { $0.label == "M4A" }?.id, "m4a:f1")
        XCTAssertEqual(rows.first { $0.label == "MP3" }?.id, "mp3:f1")
    }

    func testSelecting() throws {
        let rows = try picker("youtube.json").qualities()
        func pick(_ want: Want) -> String? { FormatPicker.select(want, from: rows)?.label }
        XCTAssertEqual(pick(Want()), "2160p60")
        XCTAssertEqual(pick(Want(height: 1080)), "1080p60")
        XCTAssertEqual(pick(Want(height: 1000)), "720p60")
        XCTAssertEqual(pick(Want(height: 100)), "144p")
        XCTAssertEqual(pick(Want(.mp3)), "MP3")
        XCTAssertEqual(pick(Want(.m4a)), "M4A")
        XCTAssertEqual(pick(Want(height: 720, id: rows.first { $0.label == "360p" }!.id)), "360p", "an exact choice wins")
        XCTAssertEqual(pick(Want(height: 720, id: "gone")), "720p60")
        XCTAssertNil(FormatPicker.select(Want(), from: []))
    }

    func testTitles() {
        XCTAssertEqual(YTDLP.title(["title": "9.9K views · 339 reactions | A title | Some Page"], about: nil), "A title | Some Page")
        XCTAssertEqual(YTDLP.title(["title": "Video by someone"], about: "First line\nsecond"), "someone - First line")
        XCTAssertEqual(YTDLP.title(["title": "Video by someone"], about: nil), "Video by someone")
        XCTAssertEqual(YTDLP.title(["title": "Video by the lake"], about: "x"), "Video by the lake")
        XCTAssertNil(YTDLP.title(["title": " "], about: nil))
    }

    func testReadsMP4Header() throws {
        let header = try XCTUnwrap(MP4Header(try Data(contentsOf: fixture("media/clip.mp4")).prefix(8000)))
        XCTAssertEqual(header.width, 160)
        XCTAssertEqual(header.height, 90)
        XCTAssertEqual(header.codecs, ["avc1", "mp4a"])
        XCTAssertEqual(header.duration!, 6, accuracy: 0.1)
        XCTAssertNil(MP4Header(Data("not an mp4 at all".utf8)))
        XCTAssertNil(MP4Header(try Data(contentsOf: fixture("media/clip.mp4")).prefix(300)), "cut off")
    }
}

final class ToolTests: XCTestCase {
    func testSplitsOptionsLikeAShell() {
        XCTAssertEqual(Command.split(#"--write-subs  --sub-langs "en.*,de" -o 'a b' c\ d "" "#), ["--write-subs", "--sub-langs", "en.*,de", "-o", "a b", "c d", ""])
        XCTAssertEqual(Command.split(""), [])
        XCTAssertEqual(Command.split("-f mp4 \\\n  -o x \\\n"), ["-f", "mp4", "-o", "x"], "copied from a page, over several lines")
    }

    func testExplainsErrors() {
        func kind(_ text: String) -> XDMError.Kind { YTDLP.error(from: "WARNING: x\nERROR: " + text).kind }
        XCTAssertEqual(kind("[youtube] abc: Sign in to confirm you’re not a bot. Use --cookies-from-browser or --cookies"), .needsLogin)
        XCTAssertEqual(kind("[Instagram] abc: Requested content is not available, rate-limit reached or login required. Use --cookies"), .needsLogin)
        XCTAssertEqual(kind("[youtube] abc: Private video. Sign in if you've been granted access to this video"), .needsLogin)
        XCTAssertEqual(kind("[generic] Unsupported URL: https://example.com"), .unsupported)
        XCTAssertEqual(kind("[x] This video is DRM protected"), .drm)
        XCTAssertEqual(kind("[youtube] abc: Unable to download webpage: <urlopen error timed out>"), .network)
        let gone = YTDLP.error(from: "ERROR: [youtube] abc: Video unavailable. This video has been removed by the uploader; please report this issue on https://github.com/x")
        XCTAssertEqual(gone.message, "Video unavailable. This video has been removed by the uploader")
        XCTAssertEqual(YTDLP.error(from: "Traceback\nImportError: x").kind, .extractor)
    }

    func testSubprocess() async throws {
        let sh = URL(fileURLWithPath: "/bin/sh")
        let both = try await Subprocess.run(sh, ["-c", "i=0; while [ $i -lt 20000 ]; do echo out$i; echo err$i >&2; i=$((i+1)); done; exit 3"])
        XCTAssertEqual(both.status, 3)
        XCTAssertTrue(both.text.hasSuffix("out19999\n"))
        XCTAssertTrue(both.errors.hasSuffix("err19999\n"))
        let lines = Locked<[String]>([])
        _ = try await Subprocess.run(sh, ["-c", "printf 'a\\nb\\nlast'"]) { line in lines.with { $0.append(line) } }
        XCTAssertEqual(lines.current, ["a", "b", "last"])
        do { _ = try await Subprocess.run(URL(fileURLWithPath: "/nonexistent"), []); XCTFail("should not start") } catch { XCTAssertEqual((error as? XDMError)?.kind, .missingTool) }
    }

    func testCancellingEndsTheWholeFamily() async throws {
        let scratch = Scratch(), mark = scratch["alive"]
        let task = Task { try await Subprocess.run(URL(fileURLWithPath: "/bin/sh"), ["-c", "(while true; do date > '\(mark.path)'; sleep 0.1; done) & wait"]) }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(FileManager.default.fileExists(atPath: mark.path))
        task.cancel()
        do { _ = try await task.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        try await Task.sleep(nanoseconds: 300_000_000)
        try? FileManager.default.removeItem(at: mark)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: mark.path), "the child of the child is still running")
    }
}

final class ProberTests: XCTestCase {
    private var server: TestServer!
    private var scratch: Scratch!
    private var fake: FakeTool!
    private var prober: Prober!
    override func setUp() {
        Watchdog.start(for: name)
        (server, scratch) = (TestServer(), Scratch())
        fake = FakeTool(scratch)
        prober = Prober(folder: scratch["lookups"])
    }
    override func tearDown() { Watchdog.stop() }

    func testRecognisesFiles() async throws {
        server.file("/get", sampleData(5000), .init(headers: ["Content-Disposition": "attachment; filename=\"report.pdf\""]))
        guard case .file(let info) = try await prober.look(Lookup(url: server.url("/get"))) else { return XCTFail("a file") }
        XCTAssertEqual(info.filename, "report.pdf")
        XCTAssertEqual(info.total, 5000)
        XCTAssertTrue(info.resumable)
        let missing = await problem { _ = try await self.prober.look(Lookup(url: self.server.url("/none.zip"))) }
        XCTAssertEqual(missing?.kind, .http)
        XCTAssertEqual(fake.calls, [])
    }

    func testWebPagesGoToYTDLP() async throws {
        server.route("/page") { $1.send(200, "text/html", "<html>") }
        fake.answer("echo 'ERROR: [generic] Unsupported URL: x' >&2; exit 1")
        let none = await problem { _ = try await self.prober.look(Lookup(url: self.server.url("/page"))) }
        XCTAssertEqual(none?.kind, .unsupported)
        fake.answer(json: try fixtureJSON("youtube.json", host: "127.0.0.1:1"))
        guard case .media(let info) = try await prober.look(Lookup(url: server.url("/page"))) else { return XCTFail("media") }
        XCTAssertEqual(info.qualities.first?.label, "2160p60")
        _ = try await prober.look(Lookup(url: server.url("/page")))
        XCTAssertEqual(fake.calls.count, 2, "a second look is answered from memory")
        XCTAssertTrue(fake.calls[0].hasSuffix("-- http://127.0.0.1:\(server.port)/page"))
        XCTAssertFalse(fake.calls[0].contains("--cookies"))
    }

    func testReadsHLSMaster() async throws {
        for name in ["master.m3u8", "picture/index.m3u8", "sound/index.m3u8"] {
            server.file("/hls/" + name, try Data(contentsOf: fixture("media/fmp4/" + name)))
        }
        guard case .media(let info) = try await prober.look(Lookup(url: server.url("/hls/master.m3u8"), title: "A film")) else { return XCTFail("media") }
        XCTAssertEqual(info.title, "A film")
        XCTAssertEqual(info.duration!, 6, accuracy: 0.1)
        XCTAssertFalse(info.isLive)
        XCTAssertEqual(info.qualities.map(\.id), ["v0+a0", "m4a:a0", "mp3:a0", "raw:v0", "raw:a0"])
        XCTAssertEqual(info.qualities[0].codecs, "H.264 + AAC")
        XCTAssertNotNil(info.qualities[0].bytes)
        XCTAssertTrue(info.qualities[0].isEstimate)
        server.route("/drm.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://k\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n#EXTINF:1,\na.ts\n#EXT-X-ENDLIST") }
        let refused = await problem { _ = try await self.prober.look(Lookup(url: self.server.url("/drm.m3u8"))) }
        XCTAssertEqual(refused?.kind, .drm)
        server.route("/live.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXTINF:1,\na.ts\n") }
        guard case .media(let live) = try await prober.look(Lookup(url: server.url("/live.m3u8"))) else { return XCTFail("media") }
        XCTAssertTrue(live.isLive)
    }

    /// Files that only call themselves "HD" get their real resolution, size and codecs from the media server.
    func testAsksTheServerWhatTheSiteLeftOut() async throws {
        let clip = try Data(contentsOf: fixture("media/clip.mp4"))
        server.file("/hd", clip)
        fake.answer(json: ["title": "T", "webpage_url": "https://facebook.com/x", "webpage_url_domain": "facebook.com",
                           "formats": [["format_id": "hd", "ext": "mp4", "protocol": "http", "url": server.url("/hd").absoluteString]]])
        guard case .media(let info) = try await prober.look(Lookup(url: URL(string: "https://facebook.com/x")!)) else { return XCTFail("media") }
        XCTAssertEqual(info.qualities[0].bytes, Int64(clip.count))
        XCTAssertFalse(info.qualities[0].isEstimate)
        XCTAssertEqual(info.qualities[0].height, 90)
        XCTAssertEqual(info.qualities[0].codecs, "H.264 + AAC")
        XCTAssertEqual(info.duration!, 6, accuracy: 0.1)
    }

    func testHandsOverTheSessionOnlyWhenAsked() async throws {
        fake.answer("""
        if [ -z "$session" ]; then echo "ERROR: [Instagram] x: login required" >&2; exit 1; fi
        cat "$D/private"
        """)
        fake.save(FakeTool.lines(["title": "Private", "webpage_url": "https://instagram.com/p/x", "formats": [["format_id": "1", "ext": "mp4", "protocol": "https", "url": "http://127.0.0.1:1/x", "height": 720]]]), as: "private")
        let jar = CookieJar([CookieRecord(name: "sessionid", value: "s3cret", domain: ".instagram.com", secure: true)])
        let lookup = Lookup(url: URL(string: "https://www.instagram.com/p/x/")!, context: HTTPContext(headers: ["User-Agent": "Real Browser"], jar: jar))
        let found = try await prober.media(lookup)
        XCTAssertEqual(found.session, jar)
        XCTAssertEqual(fake.calls.count, 2)
        XCTAssertFalse(fake.calls[0].contains("--cookies"))
        XCTAssertTrue(fake.calls[1].contains("--user-agent Real Browser"))
        XCTAssertTrue(fake.sessions.contains(".instagram.com\tTRUE\t/\tTRUE\t2147483647\tsessionid\ts3cret"))
        XCTAssertTrue(fake.sessions.hasPrefix("-rw-------"), "only the user may read it")
        let left = try FileManager.default.contentsOfDirectory(atPath: Paths.cache.path).filter { $0.hasPrefix("session") }
        XCTAssertEqual(left, [], "the session must not stay on disk")

        // The next video on the site goes straight to the session.
        _ = try await prober.media(Lookup(url: URL(string: "https://www.instagram.com/p/y/")!, context: lookup.context))
        XCTAssertEqual(fake.calls.count, 3)

        var options = Prober.Options()
        options.usesSession = false
        let refused = await problem { _ = try await Prober(folder: self.scratch["l2"]).media(lookup, options: options) }
        XCTAssertEqual(refused?.kind, .needsLogin)
    }

    func testPlaylists() async throws {
        fake.answer(json: ["_type": "playlist", "title": "My list", "webpage_url": "https://youtube.com/playlist?list=1", "entries": [
            ["title": "One", "url": "https://youtube.com/watch?v=1", "duration": 61],
            ["title": "Two", "url": "https://youtube.com/watch?v=2"]]])
        guard case .media(let list) = try await prober.look(Lookup(url: URL(string: "https://youtube.com/playlist?list=1")!)) else { return XCTFail("media") }
        XCTAssertEqual(list.entries.map(\.title), ["One", "Two"])
        XCTAssertEqual(list.entries[1].url.absoluteString, "https://youtube.com/watch?v=2")
        XCTAssertNil(list.entries[0].index)

        let formats: [[String: Any]] = [["format_id": "1", "ext": "mp4", "protocol": "https", "url": "http://127.0.0.1:1/x", "height": 720]]
        fake.answer(json: ["_type": "playlist", "title": "Post", "entries": [["title": "A", "formats": formats], ["title": "B", "formats": formats]]])
        let post = URL(string: "https://instagram.com/p/z/")!
        guard case .media(let carousel) = try await prober.look(Lookup(url: post)) else { return XCTFail("media") }
        XCTAssertEqual(carousel.entries.map(\.index), [1, 2])
        XCTAssertEqual(carousel.entries.map(\.url), [post, post])

        fake.answer(json: ["_type": "playlist", "title": "Post", "entries": [["title": "Only", "formats": formats]]])
        guard case .media(let single) = try await prober.look(Lookup(url: URL(string: "https://instagram.com/p/one/")!)) else { return XCTFail("media") }
        XCTAssertEqual(single.title, "Only")
        XCTAssertEqual(single.entries, [])
        XCTAssertEqual(single.qualities.count, 3)
    }
}
