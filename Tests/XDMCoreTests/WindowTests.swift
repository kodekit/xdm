import XCTest
@testable import XDMCore

/// The background program and the window, as two ends of a pair of sockets.
final class WindowTests: ManagerCase {
    /// What a window would have seen.
    private final class Seen: @unchecked Sendable {
        let mirror = Locked(Mirror()), other = Locked<[News]>([]), hasEnded = Locked(false)
        var items: [Item] { mirror.current.snapshot.items }
    }
    private var host: WindowHost!
    private var client: WindowClient!
    private let seen = Seen(), hostEnded = Locked(false), quit = Locked(false)

    private func pair() -> (Int32, Int32) {
        var ends: [Int32] = [0, 0]
        #if os(Linux)
        XCTAssertEqual(socketpair(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0, &ends), 0)
        #else
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &ends), 0)
        #endif
        return (ends[0], ends[1])
    }

    private func open() {
        let (one, other) = pair(), seen = seen, hostEnded = hostEnded, quit = quit
        host = WindowHost(one, manager, onQuit: { quit.with { $0 = true } }, onEnd: { hostEnded.with { $0 = true } })
        client = WindowClient(other)
        client.start { news in
            if !seen.mirror.with({ $0.apply(news) }) { seen.other.with { $0.append(news) } }
        } onEnd: { seen.hasEnded.with { $0 = true } }
        manager.observe { [weak host] _ in host?.changed() }
        host.start()
    }
    override func tearDown() async throws {
        host?.hangUp()
        try await super.tearDown()
    }

    private func until(_ what: String, _ body: () async throws -> Bool) async throws {
        for _ in 0..<500 { if try await body() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        XCTFail("not in time: \(what)")
    }

    func testTheListArrivesAndStaysCurrent() async throws {
        let data = sampleData(400_000)
        server.file("/a", data)
        for n in 0..<120 { await manager.add(Item(url: server.url("/old\(n)"), folder: downloads), start: false) }
        var secret = Item(url: server.url("/a"), folder: downloads, context: HTTPContext(headers: ["Cookie": "secret"]))
        secret.token = "secret"
        await manager.add(secret, start: false)
        open()
        try await until("the list") { seen.items.count == 121 }
        XCTAssertEqual(seen.items.map(\.id), manager.snapshot.items.map(\.id))
        XCTAssertEqual(seen.items[0].context, HTTPContext(), "the window has no use for sign-ins")
        XCTAssertNil(seen.items[0].token)
        try await until("the settings") { seen.other.current.contains { if case .settings(let s) = $0 { return s.folder == downloads }; return false } }

        client.send(.resume([secret.id]))
        try await until("the download") { seen.items[0].state == .completed }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(seen.items[0].file)), data)
        client.send(.remove(seen.items[1...].map(\.id)))
        try await until("one is left") { seen.items.map(\.id) == [secret.id] }
        client.send(.clearFinished)
        try await until("nothing is left") { seen.items.isEmpty }
    }

    func testOrders() async throws {
        server.file("/a.bin", sampleData(1000))
        open()
        let item = Item(url: server.url("/a.bin"), folder: downloads)
        client.send(.add([item], start: false))
        client.send(.edit(item.id, name: "../better: name.bin", folder: scratch["elsewhere"]))
        try await until("the new name") { seen.items.first?.name != nil }
        XCTAssertEqual(seen.items[0].name, "-better- name.bin")
        client.send(.settings({ var s = Settings(); s.maximumActive = 7; s.folder = downloads; return s }()))
        try await until("the setting") { await manager.settings.maximumActive == 7 }
        client.send(.resume([item.id]))
        try await until("the download") { seen.items.first?.state == .completed }
        XCTAssertEqual(seen.items[0].file?.path, scratch["elsewhere/-better- name.bin"].path)
        client.send(.edit(item.id, name: "too late", folder: nil))
        client.send(.restart([item.id]))
        try await until("once more") { server.seen("/a.bin").count > 1 && seen.items[0].state == .completed }
        XCTAssertEqual(seen.items[0].file?.lastPathComponent, "-better- name (1).bin")
        client.send(.quit)
        try await until("the end") { quit.current }
    }

    func testQuestions() async throws {
        server.file("/a.bin", sampleData(1000))
        open()
        guard case .found(.file(let info)) = try await client.ask(.look(Lookup(url: server.url("/a.bin")), options: "")) else { return XCTFail() }
        XCTAssertEqual(info.total, 1000)
        let refused = await problem { try await self.client.ask(.look(Lookup(url: URL(string: "ftp://x")!), options: "")) }
        XCTAssertNotNil(refused)
        let id = await manager.add(Item(url: server.url("/gone.bin"), folder: downloads), start: false)
        let sources = try await client.ask(.sources(id)), renewed = try await client.ask(.renew(id, server.url("/a.bin"), isConfirmed: false))
        XCTAssertEqual(sources, .sources([server.url("/gone.bin")]))
        XCTAssertEqual(renewed, .renewed(.same))
        try await until("the download") { seen.items.first?.state == .completed }
        XCTAssertEqual(seen.items[0].url, server.url("/a.bin"))
    }

    func testQuestionsCanBeGivenUp() async throws {
        fake.answer("echo $$ >> \"$D/running\"; exec sleep 30")
        open()
        let link = URL(string: "https://www.youtube.com/watch?v=x")!
        let asking = Task { [client = client!] in try await client.ask(.look(Lookup(url: link), options: "")) }
        try await until("yt-dlp") { fake.running.count == 1 }
        asking.cancel()
        let start = Date()
        do { _ = try await asking.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1)

        // The background program ends in the middle of another one.
        let left = Task { [client = client!] in try await client.ask(.look(Lookup(url: link), options: "--other")) }
        try await until("yt-dlp again") { fake.running.count == 2 }
        host.hangUp()
        do { _ = try await left.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
        try await until("both ends know") { seen.hasEnded.current && hostEnded.current }
        do { _ = try await client.ask(.sources(UUID())); XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    /// Downloads go on whatever the window does, and nothing piles up for it.
    func testAWindowThatDoesNotRead() async throws {
        let (one, other) = pair(), manager = manager!
        let host = WindowHost(one, manager, onEnd: { [hostEnded] in hostEnded.with { $0 = true } })
        manager.observe { [weak host] _ in host?.changed() }
        host.start()
        for n in 0..<800 { await manager.add(Item(url: server.url("/file-with-a-rather-long-name-\(n)"), folder: downloads), start: false) }
        XCTAssertEqual(manager.snapshot.items.count, 800)
        var mirror = Mirror(), frames = 0
        while mirror.snapshot.items.count < 800, let data = Frame.read(from: other) {
            _ = mirror.apply(try JSONDecoder().decode(News.self, from: data))
            frames += 1
        }
        XCTAssertEqual(mirror.snapshot.items.map(\.id), manager.snapshot.items.map(\.id))
        XCTAssertLessThan(frames, 800)
        close(other)
        try await until("the end") { hostEnded.current }
    }

    // MARK: Changes along the way

    func testNewNameAndFolderWhileItRuns() async throws {
        let data = sampleData(300_000)
        server.file("/a.bin", data, .init(rate: 250_000))
        let id = await manager.add(Item(url: server.url("/a.bin"), folder: downloads))
        try await until("a part") { manager.snapshot.activities[id]?.received ?? 0 > 0 }
        await manager.edit(id, name: "  ", folder: nil)
        XCTAssertNil(manager.snapshot.items[0].name)
        await manager.edit(id, name: "new.bin", folder: scratch["other"])
        let done = try await result()
        XCTAssertEqual(done.file?.path, scratch["other/new.bin"].path)
        XCTAssertEqual(try Data(contentsOf: done.file!), data)
        XCTAssertEqual(server.seen("/a.bin").filter { ($0.headers["range"] ?? "bytes=0-").hasPrefix("bytes=0-") }.count, 1, "it did not start again")
        XCTAssertEqual(leftovers(), [])
    }

    func testSources() async throws {
        let format: [String: Any] = ["ext": "mp4", "protocol": "https", "height": 720]
        fake.answer(json: ["title": "Film", "duration": 6, "formats": [
            format.merging(["format_id": "v", "url": server.url("/v").absoluteString, "vcodec": "avc1", "acodec": "none"]) { $1 },
            format.merging(["format_id": "a", "url": server.url("/a").absoluteString, "vcodec": "none", "acodec": "mp4a", "ext": "m4a"]) { $1 }]])
        for path in ["/v", "/a"] { server.route(path) { $1.send(503, "text/plain", "later") } }
        let id = await manager.add(Item(url: URL(string: "https://video.example/1")!, source: .media(Want()), folder: downloads))
        try await until("the addresses") { await manager.sources(of: id).count == 2 }
        let sources = await manager.sources(of: id)
        XCTAssertEqual(Set(sources), [server.url("/v"), server.url("/a")])
    }
}
