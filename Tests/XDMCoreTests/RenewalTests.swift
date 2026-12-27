import XCTest
@testable import XDMCore

/// Links that stop working half way, and the new ones that take their place.
final class RenewalTests: ManagerCase {
    private let data = sampleData(3_000_000)

    /// Starts a download that has got about a third of the way when its link expires.
    private func expired(as filename: String = "film.mkv", etag: String = "\"1\"") async throws -> UUID {
        let served = Locked(0), data = data
        server.route("/old") { request, response in
            guard let range = request.range else { return response.send(200, ["Content-Length": "\(data.count)"]) }
            let to = min(range.to ?? .max, range.from + 249_999, data.count - 1)
            guard served.with({ $0 += 1; return $0 }) <= 4 else { return response.send(403) }
            response.send(206, ["Content-Range": "bytes \(range.from)-\(to)/\(data.count)", "ETag": etag, "Content-Disposition": "attachment; filename=\"\(filename)\""], data.subdata(in: range.from..<to + 1))
        }
        var download = item("/old")
        download.page = server.url("/page")
        download.context = HTTPContext(headers: ["X-Key": "k"])
        await manager.update { $0.connections = 2 }
        await manager.add(download)
        let failed = try await result()
        XCTAssertEqual(failed.errorKind, .expired, failed.error ?? "")
        XCTAssertGreaterThan(failed.received, 500_000)
        XCTAssertEqual(failed.resumable, true)
        return failed.id
    }

    /// Whether only the rest was fetched, apart from a look at the beginning.
    private func gotTheRest(_ path: String) -> Bool { !server.seen(path).contains { $0.range.map { $0.from == 0 && $0.to != 1023 } ?? true } }

    private func finished(_ content: Data) async throws {
        try await wait { $0.count == 1 && $0[0].state == .completed || $0[0].state == .failed }
        let done = manager.snapshot.items[0]
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(done.file, done.error ?? "")), content)
        XCTAssertEqual(leftovers(), [])
    }

    func testGoesOnWithANewLink() async throws {
        let id = try await expired(), new = server.url("/new?signature=2")
        server.file("/new", data, .init(headers: ["ETag": "\"1\""]))
        let renewal = try await manager.renew(id, with: new)
        XCTAssertEqual(renewal, .same)
        try await finished(data)
        XCTAssertEqual(manager.snapshot.items[0].url, new)
        XCTAssertTrue(gotTheRest("/new"), "what is here must not be fetched again")
        XCTAssertEqual(server.seen("/new").last?.headers["x-key"], "k")
    }

    /// Another copy of the file, or a changed one. Only the user can know.
    func testAsksAboutAnotherVersion() async throws {
        let id = try await expired(), before = manager.snapshot.items
        server.file("/mirror", data, .init(headers: ["ETag": "\"other\""]))
        let renewal = try await manager.renew(id, with: server.url("/mirror"))
        XCTAssertEqual(renewal, .version)
        XCTAssertEqual(manager.snapshot.items, before)
        let confirmed = try await manager.renew(id, with: server.url("/mirror"), isConfirmed: true)
        XCTAssertEqual(confirmed, .version)
        try await finished(data)
        XCTAssertTrue(gotTheRest("/mirror"), "the user said that it is the same")
    }

    func testAsksAboutAnotherFile() async throws {
        let id = try await expired(), before = manager.snapshot.items, other = sampleData(2_000_000, seed: 9)
        server.file("/other", other, .init(headers: ["Content-Disposition": "attachment; filename=\"other.zip\""]))
        let renewal = try await manager.renew(id, with: server.url("/other"))
        XCTAssertEqual(renewal, .other(name: "other.zip", bytes: 2_000_000))
        XCTAssertEqual(manager.snapshot.items, before)
        _ = try await manager.renew(id, with: server.url("/other"), isConfirmed: true)
        try await finished(other)
        XCTAssertEqual(manager.snapshot.items[0].file?.lastPathComponent, "other.zip")
    }

    func testLinksThatLeadNowhere() async throws {
        let id = try await expired(), before = manager.snapshot.items
        server.route("/login") { $1.send(200, "text/html", "<html>Please sign in") }
        server.route("/gone") { $1.send(404) }
        let page = await problem { _ = try await self.manager.renew(id, with: self.server.url("/login"), isConfirmed: true) }
        XCTAssertEqual(page?.message, "This link leads to a web page, not to a file.")
        let gone = await problem { _ = try await self.manager.renew(id, with: self.server.url("/gone"), isConfirmed: true) }
        XCTAssertEqual(gone?.kind, .http)
        let file = await problem { _ = try await self.manager.renew(id, with: URL(fileURLWithPath: "/etc/passwd"), isConfirmed: true) }
        XCTAssertEqual(file?.kind, .unsupported)
        XCTAssertEqual(manager.snapshot.items, before)
        let nobody = await problem { _ = try await self.manager.renew(UUID(), with: self.server.url("/new")) }
        XCTAssertEqual(nobody?.kind, .invalid)
    }

    func testChangesTheLinkOfARunningDownload() async throws {
        server.file("/slow", data, .init(headers: ["ETag": "\"1\""], rate: 100_000))
        server.file("/fast", data, .init(headers: ["ETag": "\"1\""]))
        let id = await manager.add(item("/slow"))
        while (manager.snapshot.activities[id]?.received ?? 0) < 300_000 { try await Task.sleep(nanoseconds: 20_000_000) }
        let renewal = try await manager.renew(id, with: server.url("/fast"))
        XCTAssertEqual(renewal, .same)
        try await finished(data)
        XCTAssertTrue(gotTheRest("/fast"))
    }

    /// For pages and streams there is nothing to compare before the parts are there.
    func testNewPageForAVideo() async throws {
        let clip = try Data(contentsOf: fixture("media/clip.mp4"))
        server.file("/v", clip)
        fake.save(FakeTool.lines(["title": "T", "formats": [["format_id": "1", "url": server.url("/v").absoluteString, "ext": "mp4", "protocol": "https"]]]))
        fake.answer("case \"$*\" in */old) echo 'ERROR: [x] a: Video unavailable' >&2; exit 1;; *) cat \"$D/text\";; esac")
        let id = await manager.add(Item(url: URL(string: "https://video.example/old")!, source: .media(Want()), folder: downloads))
        let failed = try await result()
        XCTAssertEqual(failed.state, .failed)
        let renewal = try await manager.renew(id, with: URL(string: "https://video.example/new")!)
        XCTAssertEqual(renewal, .same)
        try await finished(clip)
        let late = await problem { _ = try await self.manager.renew(id, with: self.server.url("/v")) }
        XCTAssertEqual(late?.kind, .invalid, "it is finished")
    }

    // MARK: From the browser

    private func handOver(_ path: String, page: String? = "/page") async -> BridgeReply {
        var add = BridgeRequest(.add, url: server.url(path))
        (add.size, add.page) = (Int64(data.count), page.map(server.url))
        return await manager.answer(add)
    }

    /// The user clicks the same file on its page again.
    func testBrowserBringsANewLink() async throws {
        let id = try await expired()
        server.file("/new", data, .init(headers: ["ETag": "\"1\"", "Content-Disposition": "attachment; filename=\"film.mkv\""]))
        let reply = await handOver("/new")
        XCTAssertEqual(reply.item, id, reply.error?.message ?? "")
        try await finished(data)
        XCTAssertTrue(gotTheRest("/new"))
        // Once it is finished, the next click is a new download.
        let again = await handOver("/new")
        XCTAssertNotEqual(again.item, id)
        XCTAssertEqual(manager.snapshot.items.count, 2)
    }

    func testOtherFilesFromTheBrowserAreNew() async throws {
        let id = try await expired()
        let headers = ["ETag": "\"1\"", "Content-Disposition": "attachment; filename=\"film.mkv\""]
        server.file("/version", data, .init(headers: headers.merging(["ETag": "\"2\""]) { $1 }))
        server.file("/name", data, .init(headers: headers.merging(["Content-Disposition": "attachment; filename=\"b.mkv\""]) { $1 }))
        for path in ["/version", "/name"] {
            let reply = await handOver(path)
            XCTAssertNotNil(reply.item, reply.error?.message ?? "")
            XCTAssertNotEqual(reply.item, id, path)
        }
        XCTAssertEqual(manager.snapshot.items.count, 3)
        // Unless the user said that the next one is for this download, and it comes from the same site.
        await manager.awaitLink(for: id)
        let reply = await handOver("/name", page: "/another-page")
        XCTAssertEqual(reply.item, id)
        try await wait { $0.allSatisfy { $0.state == .completed } }
        XCTAssertEqual(manager.snapshot.items.count, 3)
    }

    func testBrowserAsksForAnUnfinishedVideoAgain() async throws {
        fake.answer("echo 'ERROR: [x] a: Video unavailable' >&2; exit 1")
        server.route("/watch") { $1.send(200, "text/html", "<html>") }
        var add = BridgeRequest(.add, url: server.url("/watch"))
        add.want = Want(height: 720)
        let first = await manager.answer(add)
        _ = try await result()
        let second = await manager.answer(add)
        XCTAssertNotNil(first.item, first.error?.message ?? "")
        XCTAssertEqual(first.item, second.item)
        XCTAssertNil(first.isResumed)
        XCTAssertEqual(second.isResumed, true)
        _ = try await result()
        add.want = Want(.mp3)
        let sound = await manager.answer(add)
        XCTAssertNotEqual(sound.item, first.item, "somebody may want both")
        try await wait { $0.count == 2 && $0.allSatisfy { $0.state == .failed } }
    }
}
