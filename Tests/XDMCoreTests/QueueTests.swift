import XCTest
@testable import XDMCore

final class ScheduleTests: XCTestCase {
    private var calendar: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Berlin")!; return c }()
    /// 2026-12-30 is a Wednesday, the 4th day of the week.
    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date { calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))! }

    func testHours() {
        XCTAssertTrue(Schedule().isOpen(at: at(30, 12), in: calendar), "off means always")
        let day = Schedule(isOn: true, start: 9 * 60, stop: 17 * 60 + 30)
        XCTAssertEqual([(8, 59), (9, 0), (17, 29), (17, 30)].map { day.isOpen(at: at(30, $0.0, $0.1), in: calendar) }, [false, true, true, false])
        let night = Schedule(isOn: true, start: 23 * 60, stop: 7 * 60, days: [4])
        XCTAssertEqual([at(30, 6), at(30, 22, 59), at(30, 23), at(31, 6, 59), at(31, 7), at(31, 23)].map { night.isOpen(at: $0, in: calendar) }, [false, false, true, true, false, false])
        XCTAssertTrue(Schedule(isOn: true, start: 0, stop: 0).isOpen(at: at(30, 13), in: calendar), "the same time twice is a whole day")
        XCTAssertFalse(Schedule(isOn: true, days: []).isOpen(at: at(30, 23), in: calendar))
    }

    func testOpening() {
        let night = Schedule(isOn: true, start: 23 * 60, stop: 7 * 60, days: [4, 7])
        XCTAssertEqual(night.opening(after: at(30, 12), in: calendar), at(30, 23))
        XCTAssertEqual(night.opening(after: at(30, 23), in: calendar), calendar.date(from: DateComponents(year: 2027, month: 1, day: 2, hour: 23)))
        XCTAssertEqual(Schedule(isOn: true, start: 600, stop: 660, days: [4]).opening(after: at(30, 10), in: calendar), calendar.date(from: DateComponents(year: 2027, month: 1, day: 6, hour: 10)))
        XCTAssertNil(Schedule(isOn: true, days: []).opening(after: at(30, 12), in: calendar))
    }
}

final class QueueTests: ManagerCase {
    private let clock = Locked(Date())
    /// Hours around the middle of today or tomorrow, so that the test can step in and out of them.
    private let hours = Schedule(isOn: true, start: 12 * 60, stop: 13 * 60)
    private var noon: Date { Calendar.current.date(bySettingHour: 12, minute: 30, second: 0, of: Date())! }
    private var evening: Date { Calendar.current.date(bySettingHour: 20, minute: 0, second: 0, of: Date())! }

    private func restart(_ queues: [DownloadQueue], active: Int = 4) async {
        await manager.shutDown()
        var settings = Settings()
        (settings.folder, settings.queues, settings.maximumActive) = (downloads, queues, active)
        manager = DownloadManager(settings: settings, store: Paths.store, prober: Prober(folder: scratch["lookups"]), now: { [clock] in clock.current })
    }
    private func state(_ id: UUID) -> Item.State? { manager.snapshot.items.first { $0.id == id }?.state }

    func testAQueueWithHours() async throws {
        clock.with { $0 = evening }
        var main = DownloadQueue.main
        main.schedule = hours
        await restart([main])
        let data = sampleData(300_000)
        server.file("/a.bin", data, .init(rate: 150_000))
        server.file("/b.bin", sampleData(1000))
        let a = await manager.add(item("/a.bin"))
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state(a), .queued)
        XCTAssertEqual(server.count("/a.bin"), 0)

        let b = await manager.add(item("/b.bin"))
        await manager.resume([b])
        try await wait { $0.first { $0.id == b }?.state == .completed } // by hand it starts at any time

        clock.with { $0 = noon }
        await manager.keepHours()
        try await wait { $0.first { $0.id == a }?.state == .downloading }
        while manager.snapshot.activities[a]?.received ?? 0 == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        clock.with { $0 = evening }
        await manager.keepHours()
        XCTAssertEqual(state(a), .queued)

        await restart([main])
        XCTAssertEqual(state(a), .queued, "it still waits after a restart")
        clock.with { $0 = noon }
        await manager.keepHours()
        try await wait { $0.first { $0.id == a }?.state == .completed }
        XCTAssertEqual(try Data(contentsOf: XCTUnwrap(manager.snapshot.items.first { $0.id == a }?.file)), data)
        let log = Journal.read(a)
        for word in ["Added", "Started", "The hours of its queue are over", "Finished"] { XCTAssertTrue(log.contains(word), log) }
        XCTAssertFalse(log.contains("127.0.0.1"))
        await manager.clearFinished()
        XCTAssertEqual(Journal.read(a), "")
    }

    func testStoppingInTheMiddleOfHours() async throws {
        clock.with { $0 = noon }
        var main = DownloadQueue.main
        main.schedule = hours
        await restart([main])
        server.file("/a.bin", sampleData(300_000), .init(rate: 100_000))
        let a = await manager.add(item("/a.bin"))
        try await wait { $0[0].state == .downloading }
        await manager.pause([a])
        await manager.keepHours()
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(state(a), .paused, "a pause is for the user to end")
        await manager.resume([a])
        try await wait { $0[0].state == .downloading }
        await manager.shutDown()
        XCTAssertEqual(state(a), .queued)
    }

    func testLimitAndOrder() async throws {
        let second = DownloadQueue(name: "Slow", maximumActive: 1)
        await restart([.main, second])
        for n in 0..<4 { server.file("/\(n).bin", sampleData(60_000), .init(rate: 150_000)) }
        var ids: [UUID] = []
        for n in 0..<4 {
            var new = item("/\(n).bin")
            if n < 3 { new.queue = second.id }
            ids.append(await manager.add(new, start: n == 0))
        }
        await manager.prefer([ids[2]])
        await manager.resume(Array(ids[1...]))
        try await wait { $0[0].state == .completed || $0[0].state == .downloading }
        XCTAssertEqual([ids[1], ids[2]].map(state), [.queued, .queued], "one at a time in this queue, whatever the others do")
        try await wait { items in items.allSatisfy { $0.state == .completed } }
        let ends = manager.snapshot.items.reversed().map(\.finished!)
        XCTAssertLessThan(ends[2], ends[1], "the preferred one came first")
        await manager.assign([ids[0]], to: DownloadQueue.main.id)
        await manager.classify([ids[0]], as: .music)
        let first = try XCTUnwrap(manager.snapshot.items.last)
        XCTAssertNil(first.queue)
        XCTAssertEqual(first.category, .music)
        await manager.classify([ids[0]], as: nil)
        XCTAssertEqual(manager.snapshot.items.last?.category, .other)
    }

    func testAQueueThatIsGone() async throws {
        await restart([.main])
        server.file("/a.bin", sampleData(1000))
        var new = item("/a.bin")
        new.queue = UUID()
        await manager.add(new)
        let done = try await result()
        XCTAssertEqual(done.state, .completed)
        XCTAssertEqual(Settings().queue(of: done), .main)
    }

    func testSettingsKeepTheMainQueue() throws {
        let other = DownloadQueue(name: "Night", maximumActive: 2, schedule: hours)
        var settings = Settings()
        settings.queues = [other]
        let read = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(read.queues, [.main, other])
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)).queues, [.main])
    }

    func testStatistics() async throws {
        let now = noon
        func done(_ name: String, _ bytes: Int64, _ daysAgo: Double) -> Item {
            var item = Item(url: server.url("/" + name), folder: downloads)
            (item.state, item.total, item.finished) = (.completed, bytes, now.addingTimeInterval(-daysAgo * 86_400))
            return item
        }
        var failed = item("/x")
        failed.state = .failed
        let sums = Statistics([done("a.mp4", 10, 0), done("b.mp4", 20, 3), done("c.zip", 30, 40), failed], now: now)
        XCTAssertEqual([sums.today, sums.week, sums.all], [.init(count: 1, bytes: 10), .init(count: 2, bytes: 30), .init(count: 3, bytes: 60)])
        XCTAssertEqual(sums.kinds, [.video: .init(count: 2, bytes: 30), .archives: .init(count: 1, bytes: 30)])
        XCTAssertEqual(sums.failed, 1)
    }

    // MARK: Many links

    func testNumberedLinks() {
        XCTAssertEqual(Links.expand("https://x.org/a[08-11].jpg"), "https://x.org/a08.jpg\nhttps://x.org/a09.jpg\nhttps://x.org/a10.jpg\nhttps://x.org/a11.jpg")
        XCTAssertEqual(Links.expand("https://x.org/[1-2][a-b]"), "https://x.org/1a\nhttps://x.org/1b\nhttps://x.org/2a\nhttps://x.org/2b")
        for same in ["https://[::1]/a", "https://x.org/[5-1]", "https://x.org/[1-5000]", "https://x.org/[1-99][1-99]", "see [1-3]", ""] { XCTAssertEqual(Links.expand(same), same) }
        XCTAssertEqual(Links.expand("one\nhttps://x.org/[1-2]\n"), "one\nhttps://x.org/1\nhttps://x.org/2\n")
        XCTAssertEqual(Links.find(in: Links.expand("https://x.org/p[1-3]")).count, 3)
    }

    func testTheFilesOfAPage() async throws {
        let page = """
            <html><head><base href="/sub/"><link rel=stylesheet href="style.css"></head><body>
            <a href="one.zip">1</a> <a class=x HREF='two.pdf?a=1&amp;b=2#top'>2</a> <a href=three.7z>3</a> <a href="one.zip">again</a>
            <a href="https://other.example/a%20b.mp4">4</a> <img src="//cdn.example/p.JPG"> <a data-href="no.zip" href="page.html">5</a>
            <a href="/release/v1.25">6</a> <a href="mailto:a@b.zip">7</a> <a href="javascript:x.zip">8</a> <a href="">9</a> <a href="with space.iso">10</a></body></html>
            """
        server.route("/page") { $1.send(200, "text/html", page) }
        let links = try await Grabber.links(on: server.url("/page"))
        XCTAssertEqual(links.map(\.url.absoluteString), [server.url("/sub/one.zip").absoluteString, server.url("/sub/two.pdf?a=1&b=2").absoluteString, server.url("/sub/three.7z").absoluteString,
                                                         "https://other.example/a%20b.mp4", "http://cdn.example/p.JPG", server.url("/sub/with%20space.iso").absoluteString])
        XCTAssertEqual(links.map(\.kind), [.archives, .documents, .archives, .video, .pictures, .programs])
        XCTAssertEqual(links[3].name, "a b.mp4")
        server.file("/file.zip", sampleData(5000))
        let one = try await Grabber.links(on: server.url("/file.zip"))
        XCTAssertEqual(one.map(\.name), ["file.zip"])
        server.route("/gone") { $1.send(404, "text/plain", "no") }
        let refused = await problem { _ = try await Grabber.links(on: self.server.url("/gone")) }
        XCTAssertNotNil(refused)
    }
}
