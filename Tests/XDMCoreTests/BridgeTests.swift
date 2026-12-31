import XCTest
@testable import XDMCore

final class BridgeTests: XCTestCase {
    private var web: TestServer!
    private var scratch: Scratch!
    private var fake: FakeTool!
    private var manager: DownloadManager!
    private var bridge: BridgeServer!

    override func setUp() async throws {
        Watchdog.start(for: name)
        (web, scratch) = (TestServer(), Scratch())
        fake = FakeTool(scratch)
        useBuiltFFmpeg()
        var settings = Settings()
        settings.folder = scratch["downloads"]
        let manager = DownloadManager(settings: settings, store: Paths.store, prober: Prober(folder: scratch["lookups"]))
        self.manager = manager
        bridge = BridgeServer { await manager.answer($0, $1) }
        try bridge.start()
    }
    override func tearDown() async throws {
        bridge.stop()
        await manager.shutDown()
        Watchdog.stop()
    }

    private func ask(_ request: BridgeRequest) throws -> BridgeReply { try XCTUnwrap(BridgeClient()).send(request) }
    private func finished() async throws -> Item {
        while manager.snapshot.items.isEmpty || manager.snapshot.items.contains(where: { $0.state != .completed && $0.state != .failed }) { try await Task.sleep(nanoseconds: 20_000_000) }
        return manager.snapshot.items[0]
    }

    func testHello() throws {
        let reply = try ask(BridgeRequest(.hello, id: 7))
        XCTAssertEqual(reply.id, 7)
        XCTAssertTrue(reply.ok)
        XCTAssertNotNil(reply.version)
    }

    func testOnlyOneAppListens() throws {
        XCTAssertThrowsError(try BridgeServer { _, _ in BridgeReply() }.start()) { XCTAssertTrue($0.localizedDescription.contains("already running")) }
        bridge.stop()
        XCTAssertNil(try BridgeClient())
        try Data().write(to: Paths.socket) // what a crash leaves behind
        try bridge.start()
        XCTAssertTrue(try ask(BridgeRequest(.hello)).ok)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: Paths.socket.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: Paths.home.path)[.posixPermissions] as? Int, 0o700)
    }

    func testNonsenseIsAnsweredNotFatal() throws {
        let fd = try XCTUnwrap(Frame.connect(to: Paths.socket))
        defer { close(fd) }
        for text in ["{", "[]", #"{"id":3,"type":"exec","command":"rm"}"#, #"{"id":4,"type":"look"}"#, #"{"id":5,"type":"look","url":"file:///etc/passwd"}"#] {
            Frame.write(Data(text.utf8), to: fd)
            let reply = try JSONDecoder().decode(BridgeReply.self, from: XCTUnwrap(Frame.read(from: fd)))
            XCTAssertFalse(reply.ok)
            XCTAssertFalse(reply.error!.message.isEmpty)
        }
        // A length no message has.
        var huge = UInt32.max
        _ = withUnsafeBytes(of: &huge) { send(fd, $0.baseAddress!, 4, 0) }
        XCTAssertNil(Frame.read(from: fd), "the connection is closed")
        XCTAssertTrue(try ask(BridgeRequest(.hello)).ok, "others are not affected")
    }

    func testLookThenAdd() async throws {
        let clip = try Data(contentsOf: fixture("media/clip.mp4"))
        web.file("/v", clip)
        web.route("/watch") { $1.send(200, "text/html", "<html>") }
        fake.answer(json: ["title": "Holiday", "webpage_url": web.url("/watch").absoluteString, "duration": 6, "formats": [
            ["format_id": "hd", "ext": "mp4", "protocol": "https", "url": web.url("/v").absoluteString, "vcodec": "avc1", "acodec": "mp4a.40.2", "height": 720, "filesize": clip.count],
            ["format_id": "sd", "ext": "mp4", "protocol": "https", "url": web.url("/v").absoluteString, "vcodec": "avc1", "acodec": "mp4a.40.2", "height": 360, "filesize": clip.count]]])
        var look = BridgeRequest(.look, id: 1, url: web.url("/watch"))
        look.cookies = [CookieRecord(name: "a", value: "b", domain: "127.0.0.1")]
        let found = try ask(look), media = try XCTUnwrap(found.media)
        XCTAssertEqual(media.qualities.prefix(2).map(\.label), ["720p", "360p"])

        var add = BridgeRequest(.add, id: 2, url: look.url)
        add.token = media.token
        add.want = Want(id: "sd")
        XCTAssertNotNil(try ask(add).item)
        let item = try await finished()
        XCTAssertEqual(item.state, .completed, item.error ?? "")
        XCTAssertEqual(item.quality?.id, "sd")
        XCTAssertEqual(item.file?.lastPathComponent, "Holiday.mp4")
        XCTAssertEqual(fake.calls.count, 1, "the lookup is not repeated")
        XCTAssertFalse(fake.calls[0].contains("--cookies"), "nobody asked for a sign-in")
    }

    func testTakesOverADownload() async throws {
        let data = sampleData(300_000)
        web.file("/real", data)
        web.route("/once") { r, a in r.number == 1 ? a.send(200, [:], data) : a.send(200, "text/html", "<html>Already used") }
        var add = BridgeRequest(.add, url: web.url("/real"))
        add.size = 300_000
        add.name = "../../Ünï: x.zip"
        XCTAssertTrue(try ask(add).ok)
        let item = try await finished()
        XCTAssertEqual(item.file?.lastPathComponent, "-..-Ünï- x.zip")
        XCTAssertEqual(item.file?.deletingLastPathComponent().path, scratch["downloads"].path)

        // The wrong size, a link that worked only once, and one the browser was redirected from.
        add.size = 299_999
        XCTAssertFalse(try ask(add).ok)
        _ = try Data(contentsOf: web.url("/once"))
        add = BridgeRequest(.add, url: web.url("/once"))
        add.size = 300_000
        XCTAssertFalse(try ask(add).ok)
        add.alternative = web.url("/real")
        XCTAssertTrue(try ask(add).ok)
    }

    // MARK: Sign-ins

    func testKeepsTheSignInOfTheBrowser() throws {
        let page = URL(string: "https://www.instagram.com/reel/1/")!
        func cookie(_ name: String, _ value: String, _ domain: String = ".instagram.com") -> CookieRecord { CookieRecord(name: name, value: value, domain: domain) }
        func signIn(_ kind: BridgeRequest.Kind = .signIn, _ change: (inout BridgeRequest) -> Void = { _ in }) throws -> BridgeReply {
            var request = BridgeRequest(kind, url: page)
            change(&request)
            return try ask(request)
        }
        XCTAssertEqual(try signIn().signIn, .init(site: "instagram.com", isSaved: false, isAlways: false))
        XCTAssertEqual(try signIn { $0.cookies = [cookie("a", "1", "example.com")] }.error?.kind, "needsLogin")
        XCTAssertEqual(try signIn { $0.cookies = [] }.error?.message, "This browser has no sign-in for instagram.com.")
        let saved = try signIn { request in
            request.cookies = [cookie("sessionid", "1"), cookie("rur", "x"), cookie("other", "1", "example.com")]
            (request.headers, request.always) = (["User-Agent": "Chrome"], true)
        }
        XCTAssertEqual(saved.signIn, .init(site: "instagram.com", isSaved: true, isAlways: true))
        XCTAssertEqual(SignIns.all.map(\.userAgent), ["Chrome"])
        XCTAssertEqual(SignIns.all[0].cookies.map(\.name), ["sessionid", "rur"])

        // Newer cookies come along with every request.
        var look = BridgeRequest(.look, url: page)
        look.cookies = [cookie("rur", "y"), cookie("csrf", "z", "www.instagram.com"), cookie("other", "2", "example.com")]
        fake.answer("echo 'ERROR: Unsupported URL: x' >&2; exit 1")
        XCTAssertFalse(try ask(look).ok)
        XCTAssertEqual(Set(SignIns.all[0].cookies.map { "\($0.name)=\($0.value)" }), ["sessionid=1", "rur=y", "csrf=z"])
        XCTAssertTrue(SignIns.all[0].isAlways)
        // What the user typed in is left alone.
        try SignIns.save(.init(site: "instagram.com", cookies: [cookie("sessionid", "mine")]))
        _ = try ask(look)
        XCTAssertEqual(SignIns.all[0].cookies.map(\.value), ["mine"])

        XCTAssertEqual(try signIn(.signOut).signIn, .init(site: "instagram.com", isSaved: false, isAlways: false))
        XCTAssertEqual(SignIns.all, [])
    }

    // MARK: Looking ahead

    func testLooksAheadWithoutTheSignIn() async throws {
        let page = URL(string: "https://www.instagram.com/reel/1/")!
        fake.save(FakeTool.lines(["title": "Reel", "duration": 5, "formats": [["format_id": "1", "ext": "mp4", "protocol": "https", "url": "http://127.0.0.1:1/x", "height": 720]]]))
        fake.answer("sleep 0.4; [ -n \"$session\" ] && cat \"$D/text\" || { echo 'ERROR: [Instagram] 1: login required' >&2; exit 1; }")
        var ahead = BridgeRequest(.look, id: 1, url: page)
        (ahead.quiet, ahead.cookies) = (true, [CookieRecord(name: "sessionid", value: "1", domain: ".instagram.com")])
        XCTAssertEqual(try ask(ahead).error?.kind, "needsLogin")
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertEqual(fake.sessions, "", "nobody has asked for anything yet")
        // The click comes while XDM is still looking ahead.
        let again = Task.detached { [self, ahead] in try ask(ahead) }
        try await Task.sleep(nanoseconds: 100_000_000)
        var click = ahead
        click.quiet = nil
        let found = try ask(click), missed = try await again.value
        XCTAssertFalse(missed.ok)
        XCTAssertEqual(found.media?.title, "Reel")
        XCTAssertEqual(fake.calls.count, 4, "twice in vain, then without and with the sign-in")
        // From now on the site is known to need it.
        ahead.url = URL(string: "https://www.instagram.com/reel/2/")!
        XCTAssertEqual(try ask(ahead).media?.title, "Reel")
        XCTAssertEqual(fake.calls.count, 5)
        click.url = ahead.url
        XCTAssertEqual(try ask(click).media?.title, "Reel")
        XCTAssertEqual(fake.calls.count, 5, "the click finds the answer ready")
    }

    func testLooksAheadWithTheSignInForThePageThatIsOpen() throws {
        fake.save(FakeTool.lines(["title": "Reel", "duration": 5, "formats": [["format_id": "1", "ext": "mp4", "protocol": "https", "url": "http://127.0.0.1:1/x", "height": 720]]]))
        fake.answer("[ -n \"$session\" ] && cat \"$D/text\" || { echo 'ERROR: [Instagram] 1: login required' >&2; exit 1; }")
        var ahead = BridgeRequest(.look, id: 1, url: URL(string: "https://www.instagram.com/reel/1/")!)
        (ahead.quiet, ahead.opened, ahead.cookies) = (true, true, [CookieRecord(name: "sessionid", value: "1", domain: ".instagram.com")])
        XCTAssertEqual(try ask(ahead).media?.title, "Reel")
        (ahead.quiet, ahead.opened) = (nil, nil)
        XCTAssertEqual(try ask(ahead).media?.title, "Reel")
        XCTAssertEqual(fake.calls.count, 2, "without and with the sign-in; the click finds the answer ready")
    }

    func testInstallsNothingAhead() async throws {
        web.route("/play") { $1.send(200, "text/html", "<html>") }
        var ahead = BridgeRequest(.look, url: web.url("/play"))
        ahead.quiet = true
        ahead.tool = .gallery
        let before = ProcessInfo.processInfo.environment["XDM_GALLERYDL"]
        unsetenv("XDM_GALLERYDL")
        defer { before.map { _ = setenv("XDM_GALLERYDL", $0, 1) } }
        XCTAssertEqual(try ask(ahead).error, .init(kind: "missingTool", message: "gallery-dl is not installed yet."))
        ahead.tool = nil
        fake.answer("echo 'ERROR: Unsupported URL: http://x/' >&2; exit 1")
        XCTAssertEqual(try ask(ahead).error?.kind, "unsupported")
        XCTAssertEqual(fake.calls.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: Paths.tools.path))
    }

    /// Links sent without further details find out for themselves what they are.
    func testAnyLink() async throws {
        web.file("/x.zip", sampleData(1000))
        XCTAssertTrue(try ask(BridgeRequest(.add, url: web.url("/x.zip"))).ok)
        let file = try await finished()
        XCTAssertEqual(file.state, .completed)
        XCTAssertEqual(file.source, .file)
        await manager.clearFinished()
        web.route("/page") { $1.send(200, "text/html", "<html>") }
        fake.answer("echo 'ERROR: Unsupported URL: x' >&2; exit 1")
        XCTAssertTrue(try ask(BridgeRequest(.add, url: web.url("/page"))).ok)
        let page = try await finished()
        XCTAssertEqual(page.state, .failed)
        XCTAssertEqual(page.source, .link(Want()), "trying again starts from scratch")
        let status = try XCTUnwrap(ask(BridgeRequest(.status)).status)
        XCTAssertEqual(status.active, 0)
        XCTAssertEqual(status.recent.map(\.state), [.failed])
    }

    /// A playlist assembled inside the page, passed along as a `data:` link.
    func testInlinePlaylist() async throws {
        let list = "#EXTM3U\n#EXT-X-TARGETDURATION:2\n#EXTINF:2,\n\(web.url("/0.ts"))\n#EXTINF:2,\n\(web.url("/1.ts"))\n#EXT-X-ENDLIST\n"
        for n in 0...1 { web.file("/\(n).ts", try Data(contentsOf: fixture("media/ts/\(n).ts"))) }
        let url = URL(string: "data:application/vnd.apple.mpegurl;base64," + Data(list.utf8).base64EncodedString())!
        var look = BridgeRequest(.look, url: url)
        look.title = "Lesson 1"
        look.page = URL(string: "https://school.example/1")
        let media = try XCTUnwrap(ask(look).media)
        XCTAssertEqual(media.title, "Lesson 1")
        XCTAssertEqual(media.site, "school.example")
        var add = look
        (add.type, add.token, add.want) = (.add, media.token, Want(id: media.qualities[0].id))
        XCTAssertTrue(try ask(add).ok)
        let item = try await finished()
        XCTAssertEqual(item.state, .completed, item.error ?? "")
        XCTAssertEqual(item.url.absoluteString, "https://school.example/1", "the playlist itself is not kept")
    }

    /// The program Chrome starts, end to end, including waiting for an app that is just starting.
    func testHostProgram() async throws {
        let program = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("xdm-host")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: program.path), "not built")
        bridge.stop()
        let process = Process(), input = Pipe(), output = Pipe()
        process.executableURL = program
        process.environment = ["XDM_HOME": Paths.home.path]
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        func frame(_ text: String) -> Data { withUnsafeBytes(of: UInt32(text.utf8.count).littleEndian) { Data($0) } + Data(text.utf8) }
        func reply() -> BridgeReply? {
            let head = output.fileHandleForReading.readData(ofLength: 4)
            guard head.count == 4 else { return nil }
            let length = head.withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
            return try? JSONDecoder().decode(BridgeReply.self, from: output.fileHandleForReading.readData(ofLength: length))
        }
        // Looking ahead does not start the app.
        input.fileHandleForWriting.write(frame(#"{"id":7,"type":"look","title":"x \"id\":9, \"quiet\":false","quiet":true}"#))
        let refusal = try XCTUnwrap(reply())
        XCTAssertEqual(refusal.id, 7)
        XCTAssertEqual(refusal.error, .init(kind: "unavailable", message: "XDM is not running."))
        input.fileHandleForWriting.write(frame(#"{"id":1,"type":"hello","title":"\"quiet\":true"}"#))
        try await Task.sleep(nanoseconds: 500_000_000)
        try bridge.start()
        XCTAssertEqual(reply()?.id, 1)
        // Larger than any buffer on the way.
        input.fileHandleForWriting.write(frame(#"{"id":2,"type":"hello","title":""# + String(repeating: "x", count: 1_000_000) + "\"}"))
        XCTAssertEqual(reply()?.id, 2)
        // It must not outlive the browser.
        try input.fileHandleForWriting.close()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
    }

    func testRegistersWithInstalledBrowsersOnly() throws {
        let base = scratch["Library"], chrome = Browsers.known[0], host = URL(fileURLWithPath: "/Applications/XDM.app/Contents/MacOS/xdm-host")
        try FileManager.default.createDirectory(at: base.appendingPathComponent(chrome.folder), withIntermediateDirectories: true)
        XCTAssertEqual(Browsers.register(host: host, in: base), [chrome.name])
        let file = base.appendingPathComponent(chrome.folder + "/NativeMessagingHosts/com.kodekit.xdm.json")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        XCTAssertEqual(json["path"] as? String, "/Applications/XDM.app/Contents/MacOS/xdm-host")
        XCTAssertEqual(json["allowed_origins"] as? [String], ["chrome-extension://calnkgodbbfhkomkpfcnbaoconciehdb/"])
        let other = Browsers.known[1]
        XCTAssertFalse(FileManager.default.fileExists(atPath: base.appendingPathComponent(other.folder).path))
        XCTAssertEqual(Browsers.register(host: host, installed: [other.name], in: base), [chrome.name, other.name], "installed, but never started")
        Browsers.unregister(in: base)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testSignInHeadersStayHome() throws {
        var request = BridgeRequest(.look, url: URL(string: "https://a.example/list.m3u8"))
        request.headers = ["Authorization": "Bearer x", "Cookie": "s=1", "Referer": "https://p.example/", "Range": "bytes=0-"]
        let context = try request.lookup().context
        let home = context.request(for: URL(string: "https://a.example/1.ts")!), away = context.request(for: URL(string: "https://cdn.example/1.ts")!)
        XCTAssertEqual(home.value(forHTTPHeaderField: "Authorization"), "Bearer x")
        XCTAssertEqual(home.value(forHTTPHeaderField: "Cookie"), "s=1")
        XCTAssertNil(home.value(forHTTPHeaderField: "Range"))
        XCTAssertNil(away.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(away.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(away.value(forHTTPHeaderField: "Referer"), "https://p.example/")
    }

    func testKeepsTheExtensionCurrent() throws {
        let source = scratch["app/Extension"], target = scratch["copy"]
        func write(_ text: String, _ name: String) throws {
            try FileManager.default.createDirectory(at: source.appendingPathComponent(name).deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: source.appendingPathComponent(name))
        }
        XCTAssertFalse(try Browsers.copyExtension(from: source, to: target), "nothing to copy")
        try write("{1}", "manifest.json")
        try write("a", "icons/16.png")
        try write("old", "old.js")
        XCTAssertTrue(try Browsers.copyExtension(from: source, to: target))
        XCTAssertFalse(try Browsers.copyExtension(from: source, to: target), "already current")
        try write("{2}", "manifest.json")
        try FileManager.default.removeItem(at: source.appendingPathComponent("old.js"))
        XCTAssertTrue(try Browsers.copyExtension(from: source, to: target))
        XCTAssertEqual(FileManager.default.subpaths(atPath: target.path)?.sorted(), ["icons", "icons/16.png", "manifest.json"])
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("manifest.json"), encoding: .utf8), "{2}")
    }
}
