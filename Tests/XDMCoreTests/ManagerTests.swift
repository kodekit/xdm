import XCTest
@testable import XDMCore

/// The FFmpeg that scripts/build-ffmpeg.sh made, wherever the build folder is.
func useBuiltFFmpeg() {
    let built = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../vendor/ffmpeg/ffmpeg").standardizedFileURL
    if FileManager.default.isExecutableFile(atPath: built.path) { setenv("XDM_FFMPEG", built.path, 1) }
}

/// When the test clip turns white and when it beeps. Both happen exactly three seconds in.
func flashAndBeep(_ file: URL) async throws -> (flash: Double, beep: Double) {
    let result = try await Subprocess.run(try Tools.requireFFmpeg(), [
        "-hide_banner", "-nostdin", "-i", file.path, "-map", "0:v:0", "-map", "0:a:0",
        "-vf", "blackdetect=d=0.1:pic_th=0.9:pix_th=0.2", "-af", "silencedetect=n=-30dB:d=0.1", "-f", "null", "-"])
    func time(after mark: String) -> Double? {
        result.errors.range(of: mark).flatMap { Double(result.errors[$0.upperBound...].drop { $0 == " " }.prefix { $0.isNumber || $0 == "." }) }
    }
    return (try XCTUnwrap(time(after: "black_end:"), result.errors), try XCTUnwrap(time(after: "silence_end:"), result.errors))
}

final class ManagerTests: XCTestCase {
    private var server: TestServer!
    private var scratch: Scratch!
    private var fake: FakeYTDLP!
    private var manager: DownloadManager!

    override func setUp() async throws {
        Watchdog.start(for: name)
        (server, scratch) = (TestServer(), Scratch())
        fake = FakeYTDLP(scratch)
        useBuiltFFmpeg()
        manager = newManager()
    }
    override func tearDown() async throws {
        await manager.shutDown()
        Watchdog.stop()
    }

    private var downloads: URL { scratch["downloads"] }
    private func newManager(_ change: (inout Settings) -> Void = { _ in }) -> DownloadManager {
        var settings = Settings()
        settings.folder = downloads
        change(&settings)
        return DownloadManager(settings: settings, store: Paths.store, prober: Prober(folder: scratch["lookups"]))
    }
    private func item(_ path: String, _ want: Want? = nil) -> Item {
        Item(url: server.url(path), source: want.map { .media($0) } ?? .file, folder: downloads)
    }
    private func wait(_ condition: @escaping ([Item]) -> Bool) async throws {
        while !condition(manager.snapshot.items) { try await Task.sleep(nanoseconds: 20_000_000) }
    }
    /// Waits for the only download in the list to end one way or the other.
    private func result() async throws -> Item {
        try await wait { $0.count == 1 && [.completed, .failed].contains($0[0].state) }
        return manager.snapshot.items[0]
    }
    private func serve(_ folder: String, at path: String, _ serving: TestServer.Serving = .init()) throws {
        let base = fixture("media/" + folder)
        for file in try FileManager.default.subpathsOfDirectory(atPath: base.path) {
            guard let data = try? Data(contentsOf: base.appendingPathComponent(file)) else { continue }
            server.file("\(path)/\(file)", data, serving)
        }
    }
    private func leftovers() -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: Paths.parts.path)) ?? [] }

    // MARK: Files

    func testDownloadsAFile() async throws {
        let data = sampleData(3_000_000)
        server.file("/get", data, .init(headers: ["Content-Disposition": "attachment; filename=\"Report 1.zip\""]))
        var download = item("/get")
        download.context = HTTPContext(headers: ["Referer": "https://a.example/"], jar: CookieJar([CookieRecord(name: "s", value: "secret", domain: "127.0.0.1")]))
        await manager.add(download)
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertEqual(done.file, downloads.appendingPathComponent("Report 1.zip"))
        XCTAssertEqual(try Data(contentsOf: done.file!), data)
        XCTAssertEqual(done.total, 3_000_000)
        XCTAssertEqual(done.category, .archives)
        XCTAssertEqual(server.seen("/get").first?.headers["cookie"], "s=secret")
        XCTAssertEqual(leftovers(), [])
        await manager.shutDown()
        XCTAssertFalse(try String(contentsOf: Paths.store, encoding: .utf8).contains("secret"), "cookies must not outlive the download")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: Paths.store.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(newManager().snapshot.items.map(\.id), [done.id])
    }

    func testSameNameTwice() async throws {
        server.file("/a.txt", Data("one".utf8))
        for _ in 0..<3 { await manager.add(item("/a.txt")) }
        try await wait { $0.allSatisfy { $0.state == .completed } }
        XCTAssertEqual(Set(manager.snapshot.items.map { $0.file!.lastPathComponent }), ["a.txt", "a (1).txt", "a (2).txt"])
    }

    func testQueue() async throws {
        await manager.update { $0.maximumActive = 2 }
        for n in 0..<4 {
            server.file("/f\(n)", sampleData(200_000), .init(rate: 100_000))
            await manager.add(item("/f\(n)"))
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let states = manager.snapshot.items.map(\.state)
        XCTAssertEqual(states, [.queued, .queued, .downloading, .downloading], "oldest first")
        await manager.update { $0.maximumActive = 4 }
        try await wait { $0.allSatisfy { $0.state == .completed } }
    }

    func testPauseSurvivesARestart() async throws {
        let data = sampleData(4_000_000)
        server.file("/big", data, .init(headers: ["ETag": "\"1\""], rate: 400_000))
        let id = await manager.add(item("/big"))
        while (manager.snapshot.activities[id]?.received ?? 0) < 1_000_000 { try await Task.sleep(nanoseconds: 20_000_000) }
        await manager.shutDown()
        XCTAssertEqual(leftovers().count, 1)
        let sent = server.count("/big")
        manager = newManager()
        XCTAssertEqual(manager.snapshot.items.map(\.state), [.paused])
        XCTAssertGreaterThan(manager.snapshot.items[0].received, 900_000)
        server.file("/big", data, .init(headers: ["ETag": "\"1\""]))
        await manager.resume([id])
        let done = try await result()
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(done.file, done.error ?? "")), data)
        let asked = server.seen("/big").dropFirst(sent).compactMap(\.range).map { ($0.to ?? 3_999_999) - $0.from + 1 }.reduce(0, +)
        XCTAssertLessThan(asked, 4_000_000, "what was there must not be fetched again")
    }

    func testRemovingCleansUp() async throws {
        server.file("/big", sampleData(4_000_000), .init(rate: 400_000))
        let id = await manager.add(item("/big"))
        while leftovers().isEmpty { try await Task.sleep(nanoseconds: 20_000_000) }
        await manager.remove([id])
        XCTAssertEqual(manager.snapshot.items, [])
        XCTAssertEqual(leftovers(), [])
        XCTAssertTrue(manager.snapshot.activities.isEmpty)
    }

    func testStrayPartsAreCleared() async throws {
        let known = item("/a"), files = FileManager.default
        await manager.tidying?.value // this one knows of none of the following
        await manager.add(known, start: false)
        await manager.shutDown()
        for (name, days) in [(known.id.uuidString, 30.0), ("old", 8), ("new", 1)] {
            let folder = Paths.parts.appendingPathComponent(name)
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("part"))
            try files.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: folder.path)
        }
        manager = newManager()
        await manager.tidying?.value
        XCTAssertEqual(Set(leftovers()), [known.id.uuidString, "new"])
    }

    func testFailuresExplainThemselves() async throws {
        server.route("/login") { $1.send(200, "text/html", "<html>Please sign in</html>") }
        await manager.add(item("/login"))
        let failed = try await result()
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.errorKind, .unsupported)
        XCTAssertTrue(failed.error!.contains("web page"), failed.error!)
    }

    /// To the app, a folder that macOS keeps from it looks like a locked one.
    func testFolderThatMacOSRefuses() async throws {
        func lock(_ on: Bool) async throws -> Bool {
            #if os(macOS)
            let (tool, option) = ("/usr/bin/chflags", on ? "uchg" : "nouchg")
            #else
            let (tool, option) = ("/usr/bin/chattr", on ? "+i" : "-i")
            #endif
            return try await Subprocess.run(URL(fileURLWithPath: tool), [option, downloads.path]).status == 0
        }
        let data = sampleData(300_000)
        server.file("/get.zip", data)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        guard try await lock(true) else { throw XCTSkip("folders cannot be locked here") }
        await manager.add(item("/get.zip"))
        let refused = try await result(), requests = server.count("/get.zip"), unlocked = try await lock(false)
        XCTAssertTrue(unlocked)
        XCTAssertEqual(refused.state, .failed)
        XCTAssertTrue(refused.error!.contains("System Settings → Privacy & Security"), refused.error!)
        await manager.resume([refused.id])
        try await wait { $0[0].state != .failed }
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(done.file)), data)
        XCTAssertEqual(server.count("/get.zip"), requests, "it was already here")
    }

    func testDamagedListIsKept() throws {
        try Paths.writePrivate(Data("[{broken".utf8), to: Paths.store)
        XCTAssertEqual(newManager().snapshot.items, [])
        let files = try FileManager.default.contentsOfDirectory(atPath: Paths.home.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("downloads.json.damaged") }, "\(files)")
    }

    func testSettingsTolerateOtherVersions() throws {
        try Paths.writePrivate(Data(#"{"connections":99,"preference":"unheard of","ytdlpOptions":"--x","new":1}"#.utf8), to: Paths.settings)
        let s = Settings.load()
        XCTAssertEqual(s.connections, 32)
        XCTAssertEqual(s.preference, .compatible)
        XCTAssertEqual(s.ytdlpOptions, "--x")
        XCTAssertEqual(s.maximumActive, 4)
    }

    // MARK: Media

    /// A page whose picture and sound are separate files, the way YouTube serves everything above 360p.
    private func servePage(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> URL {
        try serve("", at: "/m")
        var json: [String: Any] = ["title": "A clip: 100% real / \"quoted\"", "webpage_url": "https://video.example/1", "duration": 6, "uploader": "Someone", "formats": [
            ["format_id": "140", "ext": "m4a", "protocol": "https", "url": server.url("/m/audio.m4a").absoluteString, "vcodec": "none", "acodec": "mp4a.40.2", "tbr": 24],
            ["format_id": "160", "ext": "mp4", "protocol": "https", "url": server.url("/m/video.mp4").absoluteString, "vcodec": "avc1.4d400b", "acodec": "none", "width": 160, "height": 90, "tbr": 10]]]
        change(&json)
        fake.answer(json: json)
        return URL(string: "https://video.example/1")!
    }

    func testJoinsPictureAndSound() async throws {
        await manager.add(Item(url: try servePage(), source: .media(Want()), folder: downloads))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertEqual(done.file?.lastPathComponent, "A clip- 100% real - \"quoted\".mp4")
        XCTAssertEqual(done.quality?.id, "160+140")
        XCTAssertNil(done.note)
        let (flash, beep) = try await flashAndBeep(done.file!)
        XCTAssertEqual(flash, 3, accuracy: 0.05)
        XCTAssertEqual(beep, 3, accuracy: 0.05)
        XCTAssertEqual(leftovers(), [])
    }

    /// Facebook serves such pairs. Without a decoder for VP9, FFmpeg writes an MP4 that nothing can play, and calls it a success.
    func testJoinsVP9IntoMP4() async throws {
        let page = try servePage { json in
            var formats = json["formats"] as! [[String: Any]]
            formats[1].merge(["url": self.server.url("/m/clip.webm").absoluteString, "vcodec": "vp09.00.10.08"]) { $1 }
            json["formats"] = formats
        }
        await manager.add(Item(url: page, source: .media(Want()), folder: downloads))
        let done = try await result()
        XCTAssertEqual(done.file?.pathExtension, "mp4", done.error ?? "")
        let log = try await Subprocess.run(Tools.requireFFmpeg(), ["-hide_banner", "-nostdin", "-i", done.file!.path]).errors
        XCTAssertTrue(log.contains("Video: vp9") && log.contains("vp09") && log.contains("yuv420p") && log.contains("Audio: aac"), log)
        XCTAssertNotNil(try Data(contentsOf: done.file!).range(of: Data("vpcC".utf8)), "players need this description")
        XCTAssertEqual(done.note, "VP9 plays in VLC, IINA and Chrome, but not in QuickTime Player.")
        let (flash, beep) = try await flashAndBeep(done.file!)
        XCTAssertEqual(flash, 3, accuracy: 0.05)
        XCTAssertEqual(beep, 3, accuracy: 0.05)
    }

    func testExtractsSound() async throws {
        let page = try servePage()
        await manager.add(Item(url: page, source: .media(Want(.mp3)), folder: downloads))
        let mp3 = try await result()
        XCTAssertEqual(mp3.file?.pathExtension, "mp3", mp3.error ?? "")
        XCTAssertEqual(mp3.category, .music)
        XCTAssertEqual(server.count("/m/video.mp4"), 1, "only its size is asked for")
        await manager.clearFinished()
        await manager.add(Item(url: page, source: .media(Want(.m4a)), folder: downloads))
        let m4a = try await result()
        XCTAssertEqual(m4a.file?.pathExtension, "m4a", m4a.error ?? "")
        for file in [mp3.file!, m4a.file!] {
            let log = try await Subprocess.run(Tools.requireFFmpeg(), ["-hide_banner", "-nostdin", "-i", file.path, "-af", "silencedetect=n=-30dB:d=0.1", "-f", "null", "-"]).errors
            XCTAssertTrue(log.contains("title           : A clip"), log)
            XCTAssertTrue(log.contains("silence_end: 3.0"), log)
            XCTAssertTrue(log.contains("Duration: 00:00:06"), log)
        }
    }

    /// Addresses given out by video sites stop working after a while. The download must go on with new ones.
    func testRenewsExpiredLinks() async throws {
        let video = try Data(contentsOf: fixture("media/video.mp4")), audio = try Data(contentsOf: fixture("media/audio.m4a"))
        server.route("/old") { $1.send(403) }
        server.file("/new", video)
        server.file("/sound", audio)
        let formats = { (path: String) in """
            {"title":"T","webpage_url":"https://video.example/2","duration":6,"formats":[
            {"format_id":"140","ext":"m4a","protocol":"https","url":"\(self.server.url("/sound"))","vcodec":"none","acodec":"mp4a.40.2","filesize":\(audio.count)},
            {"format_id":"160","ext":"mp4","protocol":"https","url":"\(self.server.url(path))","vcodec":"avc1.4d400b","acodec":"none","height":90,"filesize":\(video.count)}]}
            """ }
        fake.answer("if [ $(wc -l < \"$D/calls\") = 1 ]; then cat <<'E'\n\(formats("/old"))\nE\nelse cat <<'E'\n\(formats("/new"))\nE\nfi")
        await manager.add(Item(url: URL(string: "https://video.example/2")!, source: .media(Want()), folder: downloads))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertEqual(fake.calls.count, 2)
        XCTAssertGreaterThanOrEqual(server.count("/old"), 1)
    }

    /// What XDM has no engine for is left to yt-dlp.
    func testFallsBackToYTDLP() async throws {
        fake.answer(#"""
        case "$*" in *--dump-single-json*)
          echo '{"title":"Odd","webpage_url":"https://video.example/3","duration":6,"formats":[{"format_id":"w","ext":"mp4","protocol":"websocket_frag","url":"ws://127.0.0.1:1/x","height":720}]}' ;;
        *) out=; previous=; for a in "$@"; do [ "$previous" = --paths ] && out="${a#home:}"; previous="$a"; done
          printf 'XDM\00150 XDM\001100 XDM\001NA XDM\001NA XDM\001NA\n'
          sleep 1
          echo video > "$out/Odd.mp4"; printf 'XDM\001file %s\n' "$out/Odd.mp4" ;;
        esac
        """#)
        await manager.add(Item(url: URL(string: "https://video.example/3")!, source: .media(Want()), folder: downloads))
        while (manager.snapshot.activities.first?.value.fraction ?? 0) != 0.5 { try await Task.sleep(nanoseconds: 20_000_000) }
        let done = try await result()
        XCTAssertEqual(done.file?.lastPathComponent, "Odd.mp4", done.error ?? "")
        XCTAssertTrue(fake.calls[1].contains("--load-info-json"))
        XCTAssertTrue(fake.calls[1].contains("--format w"))
    }

    func testOptionsReachYTDLP() async throws {
        fake.answer(#"""
        case "$*" in *--dump-single-json*) cat "$D/json" ;;
        *) out=; previous=; for a in "$@"; do [ "$previous" = --paths ] && out="${a#home:}"; previous="$a"; done
          echo video > "$out/x.mp4"; printf 'XDM\001file %s\n' "$out/x.mp4" ;;
        esac
        """#)
        try JSONSerialization.data(withJSONObject: fixtureJSON("youtube.json")).write(to: fake.folder.appendingPathComponent("json"))
        var download = Item(url: URL(string: "https://video.example/4")!, source: .media(Want(height: 1080)), folder: downloads)
        download.ytdlpOptions = "--write-subs --sub-langs 'en, de'"
        await manager.add(download)
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertTrue(fake.calls[1].contains("--format 299+140"), fake.calls[1])
        XCTAssertTrue(fake.calls[1].contains("--write-subs --sub-langs en, de"), fake.calls[1])
    }

    func testOptionsApplyToTheLookupToo() async throws {
        server.file("/v.mp4", try Data(contentsOf: fixture("media/clip.mp4")))
        fake.answer("""
        case "$*" in
        *dump-single-json*) case "$*" in *"--video-password open sesame"*) echo 'Some other output'; cat "$D/json";; *) echo 'ERROR: [x] 1: This video is protected by a password' >&2; exit 1;; esac;;
        esac
        """)
        try JSONSerialization.data(withJSONObject: ["title": "Locked", "formats": [["format_id": "1", "url": server.url("/v.mp4").absoluteString, "ext": "mp4", "protocol": "https"]]])
            .write(to: fake.folder.appendingPathComponent("json"))
        do { _ = try await manager.look(server.url("/watch")); XCTFail("needs the password") } catch {}
        server.route("/watch") { $1.send(200, "text/html", "<html>") }
        guard case .media(let info) = try await manager.look(server.url("/watch"), ytdlpOptions: "--video-password 'open sesame'") else { return XCTFail("a video") }
        XCTAssertEqual(info.title, "Locked")
        XCTAssertTrue(fake.calls.last!.contains("--video-password open sesame --simulate -- "), "nothing may be downloaded while looking")
    }

    /// Looking a page up can take a minute. Pausing, removing and quitting must not wait for that.
    func testNobodyWaitsForALookup() async throws {
        fake.answer("echo $$ >> \"$D/running\"; exec sleep 8")
        func add(_ name: String) async throws -> UUID {
            let before = fake.calls.count, id = await manager.add(Item(url: URL(string: "https://www.youtube.com/watch?v=" + name)!, source: .media(Want()), folder: downloads))
            while fake.running.count <= before { try await Task.sleep(nanoseconds: 20_000_000) }
            return id
        }
        let one = try await add("one"), two = try await add("two"), start = Date()
        await manager.pause([one])
        await manager.remove([one, two])
        XCTAssertEqual(manager.snapshot.items, [])
        _ = try await add("three")
        await manager.shutDown()
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
        XCTAssertEqual(manager.snapshot.items.map(\.state), [.paused])
        for process in fake.running { while kill(process, 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) } }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5, "yt-dlp has to end as well")
    }

    func testChoiceForLinksNobodyLookedAt() async throws {
        server.file("/v.mp4", try Data(contentsOf: fixture("media/clip.mp4")))
        server.route("/watch") { $1.send(200, "text/html", "<html>") }
        fake.answer(json: ["title": "Song", "duration": 6, "formats": [["format_id": "1", "url": server.url("/v.mp4").absoluteString, "ext": "mp4", "protocol": "https", "height": 90, "vcodec": "avc1", "acodec": "mp4a.40.2"]]])
        await manager.add(Item(url: server.url("/watch"), source: .link(Want(.mp3)), folder: downloads))
        let done = try await result()
        XCTAssertEqual(done.file?.lastPathComponent, "Song.mp3", done.error ?? "")
        XCTAssertEqual(done.source, .media(Want(.mp3)))
    }

    func testPlaylistBecomesOneDownloadEach() async throws {
        fake.answer(#"""
        case "$*" in
        */list) echo '{"_type":"playlist","title":"My list","entries":[{"title":"One","url":"https://video.example/a"},{"title":"Two","url":"https://video.example/b"}]}' ;;
        *) echo 'ERROR: [x] a: Video unavailable' >&2; exit 1 ;;
        esac
        """#)
        await manager.add(Item(url: URL(string: "https://video.example/list")!, source: .media(Want(.mp3)), folder: downloads))
        try await wait { $0.count == 2 && $0.allSatisfy { $0.state == .failed } }
        let items = manager.snapshot.items
        XCTAssertEqual(items.map(\.title), ["One", "Two"])
        XCTAssertEqual(items.map(\.error), ["Video unavailable", "Video unavailable"])
        XCTAssertEqual(items[0].folder.lastPathComponent, "My list")
        XCTAssertEqual(items[0].source, .media(Want(.mp3)))
    }

    /// Instagram gives every video of a post the same title, however long it is.
    func testVideosOfOnePostKeepTheirOrder() async throws {
        server.file("/v.mp4", try Data(contentsOf: fixture("media/clip.mp4")))
        for title in ["Swipe left to see more.", String(repeating: "🎉", count: 90)] {
            let video: [String: Any] = ["title": title, "formats": [["format_id": "1", "url": server.url("/v.mp4").absoluteString, "ext": "mp4", "protocol": "https", "height": 90, "vcodec": "avc1", "acodec": "mp4a.40.2"]]]
            fake.answer(json: ["_type": "playlist", "title": "Post", "entries": [video, video, video]])
            await manager.add(Item(url: URL(string: "https://video.example/p/\(title.count)")!, source: .media(Want()), folder: downloads))
            try await wait { $0.count == 3 && $0.allSatisfy { $0.state == .completed } }
            let names = manager.snapshot.items.map { $0.file!.lastPathComponent }
            XCTAssertTrue(zip(names, 1...3).allSatisfy { $0.hasSuffix(" \($1).mp4") }, "\(names)")
            if title.hasPrefix("Swipe") { XCTAssertEqual(names[1], "Swipe left to see more 2.mp4") }
            await manager.clearFinished()
        }
    }

    func testListThatListsItselfEnds() async throws {
        fake.answer(#"echo '{"_type":"playlist","title":"Loop","entries":[{"url":"https://video.example/a"},{"url":"https://video.example/b"}]}'"#)
        await manager.add(Item(url: URL(string: "https://video.example/list")!, source: .media(Want()), folder: downloads))
        try await wait { $0.count == 8 && $0.allSatisfy { $0.state == .failed } }
    }

    // MARK: Streams

    private func stream(_ path: String, _ want: Want = Want()) async throws -> Item {
        await manager.add(item(path, want))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        return done
    }

    private func checkSync(_ file: URL?, line: UInt = #line) async throws {
        let (flash, beep) = try await flashAndBeep(try XCTUnwrap(file, line: line))
        XCTAssertEqual(flash - beep, 0, accuracy: 0.06, "picture and sound are apart", line: line)
        XCTAssertEqual(flash, 3, accuracy: 0.1, line: line)
    }

    func testTransportStream() async throws {
        try serve("ts", at: "/ts")
        let done = try await stream("/ts/index.m3u8")
        XCTAssertEqual(done.file?.pathExtension, "mp4")
        try await checkSync(done.file)
    }

    func testEncryptedStream() async throws {
        try serve("aes", at: "/aes")
        try await checkSync(try await stream("/aes/index.m3u8").file)
    }

    func testSeparateSoundInFragments() async throws {
        try serve("fmp4", at: "/fmp4")
        try await checkSync(try await stream("/fmp4/master.m3u8").file)
    }

    /// Sound in transport stream pieces carries its own clock, which starts anywhere.
    func testSeparateSoundInTransportStream() async throws {
        for (n, kind) in [("v", ["-map", "0:v"]), ("a", ["-map", "0:a"])] {
            let folder = scratch["split-" + n]
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var list = "#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:3\n"
            for i in 0..<3 {
                let made = try await Subprocess.run(Tools.requireFFmpeg(), ["-v", "error", "-nostdin", "-copyts", "-i", fixture("media/ts/\(i).ts").path] + kind + ["-c", "copy", "-muxdelay", "0", "-muxpreload", "0", "-f", "mpegts", folder.appendingPathComponent("\(i).ts").path])
                XCTAssertEqual(made.status, 0, made.errors)
                server.file("/split/\(n)/\(i).ts", try Data(contentsOf: folder.appendingPathComponent("\(i).ts")))
                list += "#EXTINF:2.0,\n\(i).ts\n"
            }
            server.file("/split/\(n)/i.m3u8", Data((list + "#EXT-X-ENDLIST\n").utf8))
        }
        server.file("/split/master.m3u8", Data("""
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="s",NAME="English",DEFAULT=YES,URI="a/i.m3u8"
        #EXT-X-STREAM-INF:BANDWIDTH=9000,RESOLUTION=160x90,CODECS="avc1.4d400b,mp4a.40.2",AUDIO="s"
        v/i.m3u8

        """.utf8))
        try await checkSync(try await stream("/split/master.m3u8").file)
    }

    func testSoundFromAStream() async throws {
        try serve("fmp4", at: "/fmp4")
        let done = try await stream("/fmp4/master.m3u8", Want(.mp3))
        XCTAssertEqual(done.file?.pathExtension, "mp3")
        XCTAssertEqual(server.seen("/fmp4/picture/1.m4s").count, 0, "the picture is not needed")
    }

    /// One file, addressed piece by piece.
    func testByteRanges() async throws {
        let base = fixture("media/fmp4/picture"), files = ["init_1.mp4", "0.m4s", "1.m4s", "2.m4s"].map { try! Data(contentsOf: base.appendingPathComponent($0)) }
        var list = "#EXTM3U\n#EXT-X-VERSION:7\n#EXT-X-TARGETDURATION:2\n#EXT-X-MAP:URI=\"one.mp4\",BYTERANGE=\"\(files[0].count)@0\"\n"
        for (n, f) in files.dropFirst().enumerated() { list += "#EXTINF:2.0,\n#EXT-X-BYTERANGE:\(f.count)\(n == 0 ? "@\(files[0].count)" : "")\none.mp4\n" }
        let whole = files.reduce(Data(), +)
        server.file("/one.mp4", whole)
        server.file("/r.m3u8", Data((list + "#EXT-X-ENDLIST\n").utf8))
        let done = try await stream("/r.m3u8")
        // The same again from a server that ignores ranges and always sends everything.
        await manager.clearFinished()
        server.file("/one.mp4", whole, .init(ranges: false))
        let again = try await stream("/r.m3u8")
        XCTAssertEqual(try Crypto.sha256(ofFile: done.file!), try Crypto.sha256(ofFile: again.file!))
        let log = try await Subprocess.run(Tools.requireFFmpeg(), ["-hide_banner", "-nostdin", "-i", done.file!.path, "-vf", "blackdetect=d=0.1:pic_th=0.9:pix_th=0.2", "-f", "null", "-"]).errors
        XCTAssertTrue(log.contains("black_end:3 "), log)
        XCTAssertTrue(log.contains("Duration: 00:00:06.00"), log)
    }

    /// The clock starts over in the middle, as it does around advertisements.
    func testDiscontinuity() async throws {
        try serve("ts", at: "/ts")
        server.file("/ts/twice.m3u8", Data(("#EXTM3U\n#EXT-X-TARGETDURATION:2\n" + (0..<3).map { "#EXTINF:2.0,\n\($0).ts\n" }.joined()
            + "#EXT-X-DISCONTINUITY\n" + (0..<3).map { "#EXTINF:2.0,\n\($0).ts\n" }.joined() + "#EXT-X-ENDLIST\n").utf8))
        let done = try await stream("/ts/twice.m3u8")
        try await checkSync(done.file)
        let log = try await Subprocess.run(Tools.requireFFmpeg(), ["-hide_banner", "-nostdin", "-i", done.file!.path]).errors
        XCTAssertTrue(log.contains("Duration: 00:00:12"), log)
        XCTAssertNil(done.note)
    }

    /// Pausing a broadcast ends the recording and keeps it.
    func testRecordsABroadcast() async throws {
        try serve("ts", at: "/live")
        let start = Date()
        server.route("/live/index.m3u8") { _, r in
            let n = min(3, 1 + Int(Date().timeIntervalSince(start)))
            r.send(200, "application/vnd.apple.mpegurl", "#EXTM3U\n#EXT-X-TARGETDURATION:1\n" + (0..<n).map { "#EXTINF:2.0,\n\($0).ts\n" }.joined())
        }
        let id = await manager.add(item("/live/index.m3u8", Want()))
        while (manager.snapshot.activities[id]?.recorded ?? 0) < 6 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertTrue(manager.snapshot.items[0].isLive)
        XCTAssertNil(manager.snapshot.activities[id]?.fraction)
        await manager.pause([id])
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        try await checkSync(done.file)
    }
}
