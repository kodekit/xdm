import XCTest
@testable import XDMCore

/// A stand-in for yt-dlp whose answer each test decides.
final class FakeYTDLP {
    let folder: URL
    init(_ scratch: Scratch) {
        folder = scratch["fake"]
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let script = """
        #!/bin/sh
        D='\(folder.path)'
        echo "$@" >> "$D/calls"
        previous=; session=
        for a in "$@"; do [ "$previous" = --cookies ] && session="$a"; previous="$a"; done
        if [ -n "$session" ]; then ls -l "$session" | cut -c1-10 >> "$D/sessions"; cat "$session" >> "$D/sessions"; fi
        . "$D/answer"
        """
        try! Data(script.utf8).write(to: folder.appendingPathComponent("yt-dlp"))
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent("yt-dlp").path)
        setenv("XDM_YTDLP", folder.appendingPathComponent("yt-dlp").path, 1)
        setenv("XDM_HOME", scratch["home"].path, 1)
    }
    /// Shell code. `$session` is the cookie file, if one was given.
    func answer(_ code: String) { try! Data(code.utf8).write(to: folder.appendingPathComponent("answer")) }
    func answer(json: Any) {
        try! JSONSerialization.data(withJSONObject: json).write(to: folder.appendingPathComponent("json"))
        answer("cat \"$D/json\"")
    }
    private func read(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    var calls: [String] { read("calls").split(separator: "\n").map(String.init) }
    var sessions: String { read("sessions") }
    var running: [pid_t] { read("running").split(separator: "\n").compactMap { pid_t($0) } }
}

func fixture(_ name: String) -> URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures").appendingPathComponent(name) }

func fixtureJSON(_ name: String, host: String = "example.com") throws -> [String: Any] {
    let text = try String(contentsOf: fixture(name), encoding: .utf8).replacingOccurrences(of: "http://HOST/", with: "http://\(host)/")
    return try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
}

final class QualityTests: XCTestCase {
    private func picker(_ name: String, _ preference: Preference = .compatible) throws -> FormatPicker {
        let json = try fixtureJSON(name)
        let formats = (json["formats"] as! [[String: Any]]).enumerated().compactMap { MediaFormat($1, order: $0) }.filter { $0.proto != "mhtml" }
        return FormatPicker(formats: formats, duration: json["duration"] as? Double, preference: preference)
    }

    func testYouTubeMenu() throws {
        let rows = try picker("youtube.json").qualities(), main = rows.filter { !$0.isAlternate }
        XCTAssertEqual(main.map(\.label), ["2160p60", "1440p60", "1080p60", "720p60", "480p", "360p", "240p", "144p", "M4A", "MP3"])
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
        XCTAssertEqual(main[8].id, "m4a:140")
        XCTAssertEqual(main[9].id, "mp3:251")
    }

    func testPreferringEfficientEncodings() throws {
        let rows = try picker("youtube.json", .efficient).qualities()
        XCTAssertEqual(rows[0].label, "2160p60")
        XCTAssertFalse(rows.first { $0.height == 1080 }!.codecs.hasPrefix("H.264"))
    }

    func testFacebookKeepsNamedFiles() throws {
        let rows = try picker("facebook.json").qualities().filter { !$0.isAlternate }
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
        let rows = FormatPicker(formats: formats, duration: 238).qualities()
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
        XCTAssertEqual(Prober.title(["title": "9.9K views · 339 reactions | A title | Some Page"]), "A title | Some Page")
        XCTAssertEqual(Prober.title(["title": "Video by someone", "description": "First line\nsecond"]), "someone - First line")
        XCTAssertEqual(Prober.title(["title": "Video by someone"]), "Video by someone")
        XCTAssertEqual(Prober.title(["title": "Video by the lake", "description": "x"]), "Video by the lake")
        XCTAssertNil(Prober.title(["title": " "]))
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

final class YTDLPTests: XCTestCase {
    func testSplitsOptionsLikeAShell() {
        XCTAssertEqual(YTDLP.split(#"--write-subs  --sub-langs "en.*,de" -o 'a b' c\ d "" "#), ["--write-subs", "--sub-langs", "en.*,de", "-o", "a b", "c d", ""])
        XCTAssertEqual(YTDLP.split(""), [])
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

    func testFindsChecksum() {
        let hash = String(repeating: "ab", count: 32)
        XCTAssertEqual(YTDLPInstaller.hash(of: "yt-dlp_macos.zip", in: "\(String(repeating: "0", count: 64))  yt-dlp_macos\n\(hash)  yt-dlp_macos.zip\n"), hash)
        XCTAssertNil(YTDLPInstaller.hash(of: "yt-dlp_macos.zip", in: "<html>Unicorn!</html>"))
        XCTAssertNil(YTDLPInstaller.hash(of: "yt-dlp_macos.zip", in: "short  yt-dlp_macos.zip"))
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
    private var fake: FakeYTDLP!
    private var prober: Prober!
    override func setUp() {
        Watchdog.start(for: name)
        (server, scratch) = (TestServer(), Scratch())
        fake = FakeYTDLP(scratch)
        prober = Prober(folder: scratch["lookups"])
    }
    override func tearDown() { Watchdog.stop() }

    private func error(_ body: () async throws -> Void) async -> XDMError? {
        do { try await body(); return nil } catch { return error as? XDMError }
    }

    func testRecognisesFiles() async throws {
        server.file("/get", sampleData(5000), .init(headers: ["Content-Disposition": "attachment; filename=\"report.pdf\""]))
        guard case .file(let info) = try await prober.look(Lookup(url: server.url("/get"))) else { return XCTFail("a file") }
        XCTAssertEqual(info.filename, "report.pdf")
        XCTAssertEqual(info.total, 5000)
        XCTAssertTrue(info.resumable)
        let missing = await error { _ = try await self.prober.look(Lookup(url: self.server.url("/none.zip"))) }
        XCTAssertEqual(missing?.kind, .http)
        XCTAssertEqual(fake.calls, [])
    }

    func testWebPagesGoToYTDLP() async throws {
        server.route("/page") { $1.send(200, "text/html", "<html>") }
        fake.answer("echo 'ERROR: [generic] Unsupported URL: x' >&2; exit 1")
        let none = await error { _ = try await self.prober.look(Lookup(url: self.server.url("/page"))) }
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
        XCTAssertEqual(info.qualities.map(\.id), ["v0+a0", "m4a:a0", "mp3:a0"])
        XCTAssertEqual(info.qualities[0].codecs, "H.264 + AAC")
        XCTAssertNotNil(info.qualities[0].bytes)
        XCTAssertTrue(info.qualities[0].isEstimate)
        server.route("/drm.m3u8") { $1.send(200, "x", "#EXTM3U\n#EXT-X-KEY:METHOD=SAMPLE-AES,URI=\"skd://k\",KEYFORMAT=\"com.apple.streamingkeydelivery\"\n#EXTINF:1,\na.ts\n#EXT-X-ENDLIST") }
        let refused = await error { _ = try await self.prober.look(Lookup(url: self.server.url("/drm.m3u8"))) }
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
        echo '{"title":"Private","webpage_url":"https://instagram.com/p/x","formats":[{"format_id":"1","ext":"mp4","protocol":"https","url":"http://127.0.0.1:1/x","height":720}]}'
        """)
        let jar = CookieJar([CookieRecord(name: "sessionid", value: "s3cret", domain: ".instagram.com", secure: true)])
        let lookup = Lookup(url: URL(string: "https://www.instagram.com/p/x/")!, context: HTTPContext(headers: ["User-Agent": "Real Browser"], jar: jar))
        let found = try await prober.media(lookup)
        XCTAssertTrue(found.usedSession)
        XCTAssertEqual(fake.calls.count, 2)
        XCTAssertFalse(fake.calls[0].contains("--cookies"))
        XCTAssertTrue(fake.calls[1].contains("--user-agent Real Browser"))
        XCTAssertTrue(fake.sessions.contains(".instagram.com\tTRUE\t/\tTRUE\t0\tsessionid\ts3cret"))
        XCTAssertTrue(fake.sessions.hasPrefix("-rw-------"), "only the user may read it")
        let left = try FileManager.default.contentsOfDirectory(atPath: Paths.cache.path).filter { $0.hasPrefix("session") }
        XCTAssertEqual(left, [], "the session must not stay on disk")

        // The next video on the site goes straight to the session.
        _ = try await prober.media(Lookup(url: URL(string: "https://www.instagram.com/p/y/")!, context: lookup.context))
        XCTAssertEqual(fake.calls.count, 3)

        var options = Prober.Options()
        options.usesSession = false
        let refused = await error { _ = try await Prober(folder: self.scratch["l2"]).media(lookup, options: options) }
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

    /// Puts a stand-in for yt-dlp's release on the server and returns its checksum. `needs` is the size its library must have for it to start.
    private func release(_ version: String, needs size: Int = 0) async throws -> String {
        let make = scratch["release"], zip = scratch["r.zip"], library = make.appendingPathComponent("_internal/library")
        try? FileManager.default.removeItem(at: make)
        try? FileManager.default.removeItem(at: zip)
        try FileManager.default.createDirectory(at: library.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/ls"), to: library) // on a Mac it has code for two kinds of processor
        let script = "#!/bin/sh\n[ $(wc -c < \"$(dirname \"$0\")/_internal/library\") -ge \(size) ] || exit 1\necho \(version)\n"
        try Data(script.utf8).write(to: make.appendingPathComponent("yt-dlp_macos"))
        #if os(macOS)
        let made = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-c", "-k", make.path, zip.path])
        #else
        let made = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/python3"), ["-c", "import shutil,sys; shutil.make_archive(sys.argv[1], 'zip', sys.argv[2])", scratch["r"].path, make.path])
        #endif
        XCTAssertEqual(made.status, 0, made.errors)
        server.file("/r/yt-dlp_macos.zip", try Data(contentsOf: zip))
        let sum = try Crypto.sha256(ofFile: zip)
        server.route("/r/SHA2-256SUMS") { $1.send(200, "text/plain", sum + "  yt-dlp_macos.zip\n") }
        return sum
    }
    private func size(_ file: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0 }

    func testInstaller() async throws {
        unsetenv("XDM_YTDLP")
        setenv("XDM_YTDLP_RELEASES", server.url("/r").absoluteString, 1)
        defer { unsetenv("XDM_YTDLP_RELEASES") }
        _ = try await release("1.0")
        let installer = YTDLPInstaller(home: scratch["tools"])
        let one = try await installer.executable()
        XCTAssertEqual(installer.version, "1.0")
        #if os(macOS)
        let library = size(one.deletingLastPathComponent().appendingPathComponent("_internal/library"))
        XCTAssertGreaterThan(library, 0)
        XCTAssertLessThan(library, size(URL(fileURLWithPath: "/bin/ls")), "only code for this processor is kept")
        #endif
        let again = try await installer.executable()
        XCTAssertEqual(again, one)
        XCTAssertEqual(server.count("/r/yt-dlp_macos.zip"), 1)
        let soon = try await installer.update()
        XCTAssertFalse(soon, "checked a moment ago")

        // A release whose archive does not match its checksum must never replace a working version.
        _ = try await release("2.0-tampered")
        server.route("/r/SHA2-256SUMS") { $1.send(200, "text/plain", String(repeating: "a", count: 64) + "  yt-dlp_macos.zip\n") }
        let refused = await error { try await installer.update(force: true) }
        XCTAssertEqual(refused?.kind, .missingTool)
        XCTAssertEqual(installer.version, "1.0")

        // This one only runs untouched.
        _ = try await release("2.0", needs: size(URL(fileURLWithPath: "/bin/ls")))
        let updated = try await installer.update(force: true)
        XCTAssertTrue(updated)
        XCTAssertEqual(installer.version, "2.0")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: one.path), "a download may still be using the old one")
        _ = try await installer.update(force: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: one.path))
    }

    func testNobodyWaitsForAnInstallation() async throws {
        unsetenv("XDM_YTDLP")
        setenv("XDM_YTDLP_RELEASES", server.url("/r").absoluteString, 1)
        defer { unsetenv("XDM_YTDLP_RELEASES") }
        _ = try await release("1.0")
        let archive = try Data(contentsOf: scratch["r.zip"]), path = "/r/yt-dlp_macos.zip"
        server.file(path, archive, .init(rate: archive.count)) // takes a second
        let installer = YTDLPInstaller(home: scratch["tools"]), one = Task { try await installer.executable() }, two = Task { try await installer.executable() }
        while server.count(path) == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let start = Date()
        one.cancel()
        do { _ = try await one.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        let program = try await two.value
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: program.path), "the other one still gets it")

        let new = YTDLPInstaller(home: scratch["other"]), three = Task { try await new.executable() }, before = server.count(path)
        while server.count(path) == before { try await Task.sleep(nanoseconds: 10_000_000) }
        await new.stop()
        do { _ = try await three.value; XCTFail("stopped") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: scratch["other"].path), ["lock"], "nothing half finished stays")
    }

    func testTwoProcessesInstallOnlyOnce() async throws {
        unsetenv("XDM_YTDLP")
        setenv("XDM_YTDLP_RELEASES", server.url("/r").absoluteString, 1)
        defer { unsetenv("XDM_YTDLP_RELEASES") }
        _ = try await release("1.0")
        let home = scratch["tools"]
        let paths = try await withThrowingTaskGroup(of: URL.self) { group in
            for _ in 0..<4 { group.addTask { try await YTDLPInstaller(home: home).executable() } }
            return try await group.reduce(into: Set<URL>()) { $0.insert($1) }
        }
        XCTAssertEqual(paths.count, 1)
        XCTAssertEqual(server.count("/r/yt-dlp_macos.zip"), 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path).filter { $0.hasPrefix("staging") }, [])
    }
}
