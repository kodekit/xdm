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

    // MARK: Lux

    func testLux() async throws {
        let lux = FakeTool(scratch, .lux), page = "https://www.bilibili.com/video/BV1"
        // Pictures and one sound for all of them, as on Bilibili, and an old version in two parts.
        lux.answer(text: """
            [
            	{
            		"url": "\(page)",
            		"site": "哔哩哔哩 bilibili.com",
            		"title": " 折月亮 第1集 ",
            		"type": "video",
            		"streams": {
            			"80-7": {"id": "80-7", "quality": "高清 1080P avc1.640032", "parts": [
            				{"url": "http://127.0.0.1:1/80.m4s", "size": 9000, "ext": "mp4"}, {"url": "http://127.0.0.1:1/a.m4s", "size": 1000, "ext": "mp4"}], "size": 10000, "ext": "mp4", "NeedMux": true},
            			"64-12": {"id": "64-12", "quality": "高清 720P hev1.1.6.L120.90", "parts": [
            				{"url": "http://127.0.0.1:1/64.m4s", "size": 4000, "ext": "mp4"}, {"url": "http://127.0.0.1:1/a.m4s", "size": 1000, "ext": "mp4"}], "size": 5000, "ext": "mp4", "NeedMux": true},
            			"flv360": {"id": "flv360", "quality": "流畅 360P", "parts": [
            				{"url": "http://127.0.0.1:1/1.flv", "size": 700, "ext": "flv"}, {"url": "http://127.0.0.1:1/2.flv", "size": 800, "ext": "flv"}], "size": 1500, "ext": "flv", "NeedMux": false}
            		},
            		"caption": null,
            		"err": null
            	}
            ]
            """)
        let info = try await look(.lux, page)
        XCTAssertEqual(info.title, "折月亮 第1集")
        XCTAssertEqual(info.site, "bilibili.com")
        let rows = info.qualities.filter { !$0.isTrack }
        XCTAssertEqual(rows.map(\.label), ["1080p", "720p", "M4A", "MP3"], "what the tool itself would have to join comes last")
        XCTAssertEqual(rows.map(\.codecs), ["H.264 + AAC", "HEVC + AAC", "AAC", "MP3"])
        XCTAssertEqual(rows[0].bytes, 10_000)
        XCTAssertEqual(rows[0].id, "80-7+80-7~sound")
        XCTAssertEqual(lux.calls, ["-j " + page])

        lux.answer(text: "[{\"site\":\"X\",\"title\":\"t\",\"type\":\"video\",\"streams\":{\"flv360\":{\"quality\":\"360P\",\"parts\":[{\"url\":\"http://127.0.0.1:1/1.flv\",\"size\":7,\"ext\":\"flv\"},{\"url\":\"http://127.0.0.1:1/2.flv\",\"size\":8,\"ext\":\"flv\"}],\"size\":15,\"ext\":\"flv\"}}}]")
        let parts = try await look(.lux, page)
        XCTAssertEqual(parts.qualities.first?.label, "360p", "if there is nothing else, Lux does it")
        XCTAssertEqual(parts.qualities.first?.bytes, 15)
    }

    func testLuxPictures() async throws {
        let lux = FakeTool(scratch, .lux)
        lux.answer(text: "[{\"site\":\"Instagram instagram.com\",\"title\":\"Instagram x\",\"type\":\"image\",\"streams\":{\"default\":{\"quality\":\"\",\"parts\":[{\"url\":\"http://127.0.0.1:1/1.jpg\",\"size\":10,\"ext\":\"jpg\"},{\"url\":\"http://127.0.0.1:1/2.mp4\",\"size\":20,\"ext\":\"mp4\"}],\"size\":30}}}]")
        let info = try await look(.lux, "https://www.instagram.com/p/x/")
        XCTAssertEqual(info.qualities.map(\.label), ["All 2 files", "Picture 1", "Video 2"])
        XCTAssertEqual(info.qualities.map(\.kind), [.all, .file, .file])
        XCTAssertEqual(info.qualities.map(\.bytes), [30, 10, 20])
    }

    func testLuxProblems() async throws {
        let lux = FakeTool(scratch, .lux), page = "https://www.iq.com/play/x"
        func answer(_ text: String, _ status: Int = 0) async -> XDMError? {
            lux.save(text)
            lux.answer("cat \"$D/text\"; exit \(status)")
            return await problem { _ = try await self.look(.lux, page) }
        }
        let none = await answer("[{\"site\":\"Facebook facebook.com\",\"title\":\"x\",\"type\":\"video\",\"streams\":{}}]")
        XCTAssertEqual(none?.message, "Lux found nothing to download on this page.")
        let unknown = await answer("[{\"site\":\"Universal\",\"title\":\"x\",\"type\":\"text/html\",\"streams\":{\"default\":{\"parts\":[{\"url\":\"\(page)\",\"size\":10,\"ext\":\"html\"}]}}}]")
        XCTAssertEqual(unknown?.message, "Lux does not know this site.")
        func trace(_ message: String) -> String { "Downloading \(page) error:\n\(message)\ngithub.com/iawia002/lux/request.Request\n\t/home/x/request.go:116\nruntime.main\n\t/usr/local/go/proc.go:302\n" }
        let api = await answer(trace("http://cache.video.qiyi.com/vps?tvid=54744&vid=abe2&secret=1 request error: HTTP 404"), 1)
        XCTAssertEqual(api?.message, "Lux could not read this page. (cache.video.qiyi.com request error: HTTP 404)", "that is no reason to believe that the video is gone")
        let gone = await answer(trace("\(page) request error: HTTP 404"), 1)
        XCTAssertEqual(gone?.message, "iq.com has nothing at this address any more.")
        let login = await answer(trace("can't play this video: VIP only"), 1)
        XCTAssertEqual(login?.kind, .needsLogin)
        let unreachable = await answer(trace("Get \"\(page)\": dial tcp: lookup www.iq.com: no such host"), 1)
        XCTAssertEqual(unreachable?.kind, .network)
    }

    /// Lux would send every cookie to every server, so it only gets those for the page, as one line.
    func testLuxGetsOnlyTheCookiesOfThePage() async throws {
        let lux = FakeTool(scratch, .lux)
        lux.save("[{\"site\":\"x\",\"title\":\"x\",\"type\":\"video\",\"streams\":{\"1\":{\"quality\":\"720P\",\"parts\":[{\"url\":\"http://127.0.0.1:1/1.mp4\",\"size\":7,\"ext\":\"mp4\"}],\"size\":7,\"ext\":\"mp4\"}}}]", as: "page")
        lux.answer("[ -n \"$session\" ] && cat \"$D/page\" || { printf 'Downloading x error:\\nHTTP 403\\n'; exit 1; }")
        let jar = CookieJar([CookieRecord(name: "SESSDATA", value: "s3cret", domain: ".bilibili.com"), CookieRecord(name: "other", value: "o", domain: ".example.com")])
        _ = try await look(.lux, "https://www.bilibili.com/video/x", jar: jar)
        XCTAssertEqual(lux.calls.count, 2, "only after the site refused")
        XCTAssertTrue(lux.calls[1].hasPrefix("-c "))
        XCTAssertEqual(lux.sessions, "-rw-------\nSESSDATA=s3cret")
    }

    // MARK: you-get

    func testYouGet() async throws {
        let youget = FakeTool(scratch, .youget), page = "https://v.example.cn/1"
        youget.answer(text: """
            [DEBUG] get_location: \(page)
            {
                "url": "\(page)",
                "title": "A film",
                "site": "Bilibili",
                "streams": {
                    "dash-flv": {
                        "container": "mp4",
                        "quality": "高清 1080P avc1.640032",
                        "src": [
                            [
                                "http://127.0.0.1:1/80.m4s"
                            ],
                            [
                                "http://127.0.0.1:1/a.m4s"
                            ]
                        ],
                        "size": 12345
                    },
                    "flv480": {
                        "container": "flv",
                        "video_profile": "480P",
                        "src": [
                            "http://127.0.0.1:1/480.flv"
                        ],
                        "size": Infinity
                    }
                },
                "extra": {
                    "referer": "https://v.example.cn/",
                    "ua": "Agent"
                }
            }
            """)
        let prober = Prober(folder: scratch["lookups"]), details = try await prober.media(Lookup(url: URL(string: page)!, tool: .youget))
        XCTAssertEqual(details.info.title, "A film")
        let rows = details.info.qualities.filter { !$0.isTrack }
        XCTAssertEqual(rows.map(\.label), ["1080p", "480p", "M4A", "MP3"])
        XCTAssertEqual(rows[0].codecs, "H.264 + AAC")
        XCTAssertEqual(rows[1].container, "flv")
        let format = details.formats.first { $0.id == "flv480" }!
        XCTAssertEqual(details.context(for: format).headers, ["Referer": "https://v.example.cn/", "User-Agent": "Agent"])
        XCTAssertNil(format.size)
    }

    func testYouGetProblems() async throws {
        let youget = FakeTool(scratch, .youget), page = "https://www.iq.com/play/x"
        youget.answer(text: "{\n    \"url\": null,\n    \"title\": \"x\",\n    \"site\": \"iq.com\",\n    \"streams\": {\n        \"__default__\": {\n            \"container\": null,\n            \"size\": null,\n            \"src\": [\n                \"\(page)\"\n            ]\n        }\n    }\n}")
        let itself = await problem { _ = try await self.look(.youget, page) }
        XCTAssertEqual(itself?.message, "you-get found nothing to download on this page.", "the page itself is no video")
        youget.save("[DEBUG] get\nTraceback (most recent call last):\n  File \"x.py\", line 33, in download\n    for item in post['items']:\nKeyError: 'items'\n")
        youget.answer("cat \"$D/text\" >&2; exit 1")
        let changed = await problem { _ = try await self.look(.youget, page) }
        XCTAssertEqual(changed?.kind, .unsupported)
        youget.save("\u{1b}[31murllib.error.HTTPError: HTTP Error 403: Forbidden\u{1b}[0m\n")
        let refused = await problem { _ = try await self.look(.youget, page) }
        XCTAssertEqual(refused?.kind, .needsLogin)
        XCTAssertTrue(refused!.message.contains("(HTTPError: HTTP Error 403: Forbidden)"), refused!.message)
    }

    func testYouGetPictures() async throws {
        let youget = FakeTool(scratch, .youget)
        func object(_ link: String, _ ext: String) -> String { "{\n    \"title\": \"Post\",\n    \"streams\": {\n        \"__default__\": {\n            \"container\": \"\(ext)\",\n            \"size\": 5,\n            \"src\": [\n                \"\(link)\"\n            ]\n        }\n    }\n}\n" }
        youget.answer(text: object("http://127.0.0.1:1/1.jpg", "jpg") + object("http://127.0.0.1:1/2.mp4", "mp4"))
        let info = try await look(.youget, "https://www.instagram.com/p/x/")
        XCTAssertEqual(info.qualities.map(\.label), ["All 2 files", "Picture 1", "Video 2"])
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

    func testNumbersInNames() {
        XCTAssertEqual(ToolStream.height(in: "高清 1080P60"), 1080)
        XCTAssertEqual(ToolStream.height(in: "1920x1080 mp4"), 1080)
        XCTAssertEqual(ToolStream.height(in: "超清 4K"), 2160)
        XCTAssertEqual(ToolStream.height(in: "720p video/mp4; codecs=\"avc1.64001F, mp4a.40.2\""), 720)
        XCTAssertNil(ToolStream.height(in: "original 12345"))
        XCTAssertEqual(ToolStream.codecs(in: "video/mp4; codecs=\"av01.0.05M.08, opus\"").map(\.family), [.av1, .opus])
    }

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
        XCTAssertEqual(try SignIns.arguments(for: .lux, ["https://www.instagram.com/p/1/"]).arguments, [])
        for (site, value) in [("instagram.com", "a"), ("youtube.com", "b")] { try SignIns.save(.init(site: site, cookies: [CookieRecord(name: "s", value: value, domain: "." + site)])) }
        for (tool, option) in [(Tool.ytdlp, "--cookies"), (.gallery, "--cookies"), (.youget, "-c")] {
            let (arguments, file) = try SignIns.arguments(for: tool, ["x"])
            XCTAssertEqual(arguments, [option, file!.path])
            let text = try String(contentsOf: file!, encoding: .utf8)
            XCTAssertTrue(text.contains("instagram.com") && text.contains("youtube.com"))
            XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file!.path)[.posixPermissions] as? Int, 0o600)
        }
        let lux = try SignIns.arguments(for: .lux, ["-i", "https://www.instagram.com/p/1/"])
        XCTAssertEqual(try String(contentsOf: lux.file!, encoding: .utf8), "s=a")
        XCTAssertEqual(try SignIns.arguments(for: .lux, ["https://example.com/"]).arguments, [])
    }

    /// The window for commands shows everything at once, also what comes without a new line.
    func testLiveOutput() async throws {
        let tool = FakeTool(scratch, .youget), seen = Locked<[(String, Date)]>([])
        tool.answer("printf 'a'; sleep 0.3; printf 'b\\r' >&2; sleep 0.3; pwd; exit 3")
        let command = try await Toolbox(home: scratch["tools"]).command(for: .youget)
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
