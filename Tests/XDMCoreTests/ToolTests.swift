import XCTest
@testable import XDMCore

/// What each tool prints, as the real ones do, and what XDM makes of it.
final class ReaderTests: XCTestCase {
    private var scratch: Scratch!
    private var server: TestServer!

    override func setUp() {
        Watchdog.start(for: name)
        (scratch, server) = (Scratch(), TestServer())
    }
    override func tearDown() { Watchdog.stop() }

    private func look(_ tool: Tool, _ link: String, _ options: Prober.Options = .init(), jar: CookieJar = CookieJar()) async throws -> MediaInfo {
        try await Prober(folder: scratch["lookups"]).media(Lookup(url: URL(string: link)!, context: HTTPContext(jar: jar), tool: tool), options: options, fresh: true).info
    }

    // MARK: gallery-dl

    func testGallery() async throws {
        let gallery = FakeTool(scratch, .gallery), page = "https://bsky.app/profile/x/post/1"
        gallery.answer(text: """
            [2, {"category": "bluesky", "author": {"handle": "bsky.app"}, "text": "Hello world\\nand more"}]
            [3, "http://127.0.0.1:1/a?name=orig", {"filename": "IMG 1/2", "extension": "jpg", "width": 1200, "height": 800, "filesize": 5000, "_http_headers": {"X-Key": "x"}}]
            [3, "text:A caption", {"filename": "", "extension": "txt"}]
            [3, "ytdl:https://video.example/1", {"filename": "clip", "extension": ""}]
            [6, "https://bsky.app/other", {}]
            """)
        let details = try await Prober(folder: scratch["lookups"]).media(Lookup(url: URL(string: page)!, tool: .gallery)), rows = details.info.qualities
        XCTAssertEqual(details.info.title, "bsky.app - Hello world")
        XCTAssertEqual(rows.map(\.label), ["All 2 files", "Picture 1", "Video 2"])
        XCTAssertEqual(rows.map(\.name), [nil, "IMG 1-2", "clip"])
        XCTAssertEqual(rows[1].codecs, "1200 × 800")
        XCTAssertEqual(rows[1].bytes, 5000)
        XCTAssertEqual(details.context(for: details.formats[0]).headers, ["Referer": "https://bsky.app/", "X-Key": "x"])
        XCTAssertEqual(details.formats[1].transport, .other, "gallery-dl hands this one to yt-dlp")
        XCTAssertTrue(gallery.calls[0].hasPrefix("--config-ignore --resolve-json"), gallery.calls[0])
        XCTAssertFalse(gallery.calls[0].contains("--config "))

        // The user's own settings.
        try Paths.writePrivate(Data("{}".utf8), to: GalleryDL.config)
        _ = try await look(.gallery, page)
        XCTAssertTrue(gallery.calls[1].contains("--config " + GalleryDL.config.path), gallery.calls[1])
    }

    func testEndlessGallery() async throws {
        let gallery = FakeTool(scratch, .gallery)
        gallery.answer("echo $$ > \"$D/running\"; i=0; while true; do i=$((i+1)); echo \"[3, \\\"http://127.0.0.1:1/$i.jpg\\\", {\\\"extension\\\": \\\"jpg\\\"}]\"; done")
        let info = try await look(.gallery, "https://pictures.example/all")
        XCTAssertEqual(info.qualities.count, 201)
        XCTAssertEqual(info.qualities[0].label, "Everything")
        XCTAssertEqual(info.qualities[0].codecs, "200+ files")
        for process in gallery.running { while kill(process, 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) } }
    }

    func testGalleryProblems() async throws {
        let gallery = FakeTool(scratch, .gallery), page = "https://www.instagram.com/p/x/"
        gallery.answer("echo \"[gallery-dl][error] Unsupported URL '\(page)'\" >&2; exit 64")
        let unknown = await problem { _ = try await self.look(.gallery, page) }
        XCTAssertEqual(unknown?.message, "gallery-dl does not know this site.")
        gallery.answer(text: "[-1, {\"error\": \"HttpError\", \"message\": \"'401 Unauthorized' for 'https://www.instagram.com/api/v1/media/1/info/'\"}]")
        let refused = await problem { _ = try await self.look(.gallery, page) }
        XCTAssertEqual(refused?.kind, .needsLogin)
        XCTAssertTrue(refused!.message.contains("Settings → Sign-ins"), refused!.message)
        for hidden in ["UnboundLocalError\", \"message\": \"cannot access local variable 'page' where it is not associated with a value", "AbortExtraction\", \"message\": \"You've been blocked by network security."] {
            gallery.answer(text: "[-1, {\"error\": \"\(hidden)\"}]")
            let turnedAway = await problem { _ = try await self.look(.gallery, page) }
            XCTAssertEqual(turnedAway?.kind, .needsLogin, "so that the browser's sign-in gets a try")
        }
        // A site that gets too many requests is not asked for minutes while someone waits for the list.
        gallery.answer("echo \"[gallery-dl][error] HttpError: '429 Too Many Requests' for 'https://x.example/'\" >&2; exit 4")
        let throttled = await problem { _ = try await self.look(.gallery, page) }
        XCTAssertTrue(throttled!.message.contains("limiting requests"), throttled!.message)
        XCTAssertTrue(gallery.calls.last!.contains("retries=1 -o sleep-429=3"), gallery.calls.last!)
        // What was found before the trouble is offered, but not as "all".
        gallery.answer("echo '[3, \"http://127.0.0.1:1/1.jpg\", {\"extension\": \"jpg\"}]'; echo '[3, \"http://127.0.0.1:1/2.jpg\", {\"extension\": \"jpg\"}]'; echo '[-1, {\"error\": \"HttpError\", \"message\": \"429 Too Many Requests\"}]'; exit 4")
        let some = try await look(.gallery, page + "?more")
        XCTAssertEqual(some.qualities.map(\.label), ["Everything", "Picture 1", "Picture 2"])
        // With a sign-in it is tried once more.
        gallery.save("[3, \"http://127.0.0.1:1/1.jpg\", {\"extension\": \"jpg\"}]", as: "picture")
        gallery.answer("if [ -n \"$session\" ]; then cat \"$D/picture\"; else echo '[-1, {\"error\": \"AuthRequired\", \"message\": \"login\"}]'; fi")
        let info = try await look(.gallery, page, jar: CookieJar([CookieRecord(name: "sessionid", value: "s", domain: ".instagram.com")]))
        XCTAssertEqual(info.qualities.map(\.label), ["Picture 1"])
    }

    // MARK: Details

    /// yt-dlp writes one line for each video of a list, which can be thousands long.
    func testLongPlaylist() async throws {
        let ytdlp = FakeTool(scratch)
        ytdlp.answer("i=0; while [ $i -lt 3000 ]; do i=$((i+1)); printf 'XDM\\001{\"info\":{\"title\":\"Song %s\",\"url\":\"https://v.example/%s\",\"playlist_title\":\"Hits\"},\"about\":null,\"picture\":null,\"formats\":null}\\n' $i $i; done")
        let info = try await look(.ytdlp, "https://v.example/list")
        XCTAssertEqual(info.title, "Hits")
        XCTAssertEqual(info.entries.count, 3000)
        XCTAssertEqual(info.entries.last?.title, "Song 3000")
        XCTAssertEqual(info.qualities, [])
    }
}

final class SignInTests: XCTestCase {
    private var scratch: Scratch!
    override func setUp() {
        Watchdog.start(for: name)
        scratch = Scratch()
        setenv("XDM_HOME", scratch["home"].path, 1)
    }
    override func tearDown() { Watchdog.stop() }

    func testKeepsOneForEachSite() throws {
        XCTAssertEqual(SignIns.all, [])
        try SignIns.save(.init(site: "instagram.com", cookies: [CookieRecord(name: "sessionid", value: "1", domain: ".instagram.com")], userAgent: "Agent"))
        try SignIns.save(.init(site: "youtube.com", isAlways: true))
        try SignIns.save(.init(site: "music.youtube.com"))
        try SignIns.save(.init(site: "instagram.com", cookies: [CookieRecord(name: "sessionid", value: "2", domain: ".instagram.com")]))
        XCTAssertEqual(SignIns.all.map(\.site), ["instagram.com", "music.youtube.com", "youtube.com"])
        func entry(_ link: String) -> String? { SignIns.entry(for: URL(string: link)!)?.site }
        XCTAssertEqual(SignIns.entry(for: URL(string: "https://www.instagram.com/p/1/")!)?.cookies.map(\.value), ["2"])
        XCTAssertEqual(entry("https://m.youtube.com/watch"), "youtube.com")
        XCTAssertEqual(entry("https://music.youtube.com/"), "music.youtube.com")
        XCTAssertNil(entry("https://notinstagram.com/"))
        XCTAssertNil(entry("https://instagram.com.evil.example/"))
        try SignIns.remove("instagram.com")
        XCTAssertNil(entry("https://instagram.com/"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: scratch["home/sign-ins.json"].path)[.posixPermissions] as? Int, 0o600)
    }

    func testNamesSites() {
        XCTAssertEqual(SignIns.site(of: "www.instagram.com"), "instagram.com")
        XCTAssertEqual(SignIns.site(of: "News.BBC.co.uk"), "bbc.co.uk")
        XCTAssertEqual(SignIns.site(of: "a.b.example.de"), "example.de")
        XCTAssertEqual(SignIns.site(of: "127.0.0.1"), "127.0.0.1")
        XCTAssertEqual(SignIns.site(of: "localhost"), "localhost")
    }

    func testReadsWhatBrowsersExport() {
        func names(_ text: String) -> [String] { SignIns.cookies(in: text, for: "instagram.com").map { "\($0.name)=\($0.value)@\($0.domain)\($0.hostOnly ? "!" : "")" } }
        XCTAssertEqual(names("# Netscape HTTP Cookie File\n#HttpOnly_.instagram.com\tTRUE\t/\tTRUE\t1999999999\tsessionid\ts%3A1\n.example.com\tTRUE\t/\tFALSE\t0\tother\tx\nwww.instagram.com\tFALSE\t/\tFALSE\t0\tcsrf\ty"),
                       ["sessionid=s%3A1@instagram.com", "csrf=y@www.instagram.com!"])
        XCTAssertEqual(names(#"[{"name":"sessionid","value":"1","domain":".instagram.com","path":"/","secure":true,"httpOnly":true,"hostOnly":false,"expirationDate":1999999999.5},{"name":"x","value":"2","domain":".example.com"}]"#), ["sessionid=1@instagram.com"])
        XCTAssertEqual(names("Cookie: sessionid=1; csrftoken=a=b"), ["sessionid=1@instagram.com", "csrftoken=a=b@instagram.com"])
        XCTAssertEqual(names("sessionid=1"), ["sessionid=1@instagram.com"])
        XCTAssertEqual(names("<html>"), [])
        XCTAssertEqual(names(""), [])
    }

    func testSignInsForTypedCommands() throws {
        XCTAssertEqual(try SignIns.arguments().arguments, [])
        for (site, value) in [("instagram.com", "a"), ("youtube.com", "b")] { try SignIns.save(.init(site: site, cookies: [CookieRecord(name: "s", value: value, domain: "." + site)])) }
        let (arguments, file) = try SignIns.arguments()
        XCTAssertEqual(arguments, ["--cookies", file!.path])
        let text = try String(contentsOf: file!, encoding: .utf8)
        XCTAssertTrue(text.contains("instagram.com") && text.contains("youtube.com"))
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file!.path)[.posixPermissions] as? Int, 0o600)
    }

    /// YouTube is out of reach without a JavaScript engine. In version 2 only the button handed one over, not a typed command.
    func testTypedCommandsGetTheJavaScriptEngine() async throws {
        let engine = scratch["xdm-js"]
        try Data("#!/bin/sh\n".utf8).write(to: engine)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: engine.path)
        setenv("XDM_JS", engine.path, 1)
        defer { unsetenv("XDM_JS") }
        let ytdlp = FakeTool(scratch), gallery = FakeTool(scratch, .gallery), link = "https://www.youtube.com/watch?v=x"
        for tool in [ytdlp, gallery] { tool.answer("") }
        for tool in Tool.allCases { _ = try await Toolbox(home: scratch["tools"]).command(for: tool).run(["-F", link], in: scratch.url) { _ in } }
        XCTAssertEqual(ytdlp.calls, ["--no-js-runtimes --js-runtimes quickjs:\(engine.path) -F \(link)"])
        XCTAssertEqual(gallery.calls, ["-F \(link)"])
        ytdlp.answer(json: ["title": "x", "formats": [["format_id": "1", "ext": "mp4", "protocol": "https", "url": "http://127.0.0.1:1/x", "height": 720]]])
        _ = try await Prober(folder: scratch["lookups"]).media(Lookup(url: URL(string: link)!))
        XCTAssertEqual(ytdlp.calls.last!.components(separatedBy: "--js-runtimes").count, 2, "the button's way still has it, once")
    }

    /// The window for commands shows everything at once, also what comes without a new line.
    func testLiveOutput() async throws {
        let tool = FakeTool(scratch, .gallery), seen = Locked<[(String, Date)]>([])
        tool.answer("printf 'a'; sleep 0.3; printf 'b\\r' >&2; sleep 0.3; pwd; exit 3")
        let command = try await Toolbox(home: scratch["tools"]).command(for: .gallery)
        let status = try await command.run(["x y", "z"], in: scratch["tools"].deletingLastPathComponent()) { data in seen.with { $0.append((String(decoding: data, as: UTF8.self), Date())) } }
        XCTAssertEqual(status, 3)
        XCTAssertEqual(tool.calls, ["x y z"])
        XCTAssertEqual(seen.current.map(\.0).prefix(2), ["a", "b\r"])
        XCTAssertGreaterThan(seen.current[1].1.timeIntervalSince(seen.current[0].1), 0.2)
        XCTAssertTrue(seen.current.last!.0.hasSuffix(scratch["tools"].deletingLastPathComponent().lastPathComponent + "\n"))
    }

    /// A saved sign-in is used when a site insists, or always if the user wants that.
    func testSavedSignInIsUsed() async throws {
        let ytdlp = FakeTool(scratch), page = URL(string: "https://www.instagram.com/p/x/")!
        ytdlp.save(FakeTool.lines(["title": "Private", "formats": [["format_id": "1", "ext": "mp4", "protocol": "https", "url": "http://127.0.0.1:1/x", "height": 720]]]))
        ytdlp.answer("[ -n \"$session\" ] && cat \"$D/text\" || { echo 'ERROR: [Instagram] x: login required' >&2; exit 1; }")
        let refused = await problem { _ = try await Prober(folder: self.scratch["l1"]).media(Lookup(url: page)) }
        XCTAssertEqual(refused?.kind, .needsLogin)
        var entry = SignIns.Entry(site: "instagram.com", cookies: [CookieRecord(name: "sessionid", value: "saved", domain: ".instagram.com")], userAgent: "Real Browser")
        try SignIns.save(entry)
        var before = ytdlp.calls.count
        let details = try await Prober(folder: scratch["l2"]).media(Lookup(url: page))
        XCTAssertEqual(details.info.title, "Private")
        XCTAssertEqual(ytdlp.calls.count, before + 2)
        XCTAssertTrue(ytdlp.calls.last!.contains("--user-agent Real Browser"), ytdlp.calls.last!)
        XCTAssertTrue(ytdlp.sessions.contains("sessionid\tsaved"))
        // The same cookies fetch the video.
        XCTAssertEqual(details.context(for: details.formats[0]).jar.cookies.map(\.value), ["saved"])

        entry.isAlways = true
        try SignIns.save(entry)
        before = ytdlp.calls.count
        _ = try await Prober(folder: scratch["l3"]).media(Lookup(url: page))
        XCTAssertEqual(ytdlp.calls.count, before + 1, "straight away")
    }
}
