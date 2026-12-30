import XCTest
@testable import XDMCore

/// Downloads in which one of the other tools has a part, and formats that stay exactly as they are.
final class ToolDownloadTests: ManagerCase {
    private let page = URL(string: "https://bsky.app/profile/x/post/1")!

    // MARK: Galleries

    private func gallery() -> FakeTool {
        let gallery = FakeTool(scratch, .gallery)
        for n in 1...3 { server.file("/p\(n)", sampleData(1000 * n, seed: UInt64(n))) }
        gallery.save(#"[2, {"category": "bluesky", "author": {"handle": "bsky.app"}, "text": "Hello"}]"# + "\n" + (1...3).map { n in
            "[3, \"\(server.url("/p\(n)"))\", {\"filename\": \"IMG \(n)\", \"extension\": \"jpg\", \"_http_headers\": {\"X-Key\": \"k\"}}]\n"
        }.joined())
        gallery.answer(#"""
        case "$*" in
        *--resolve-json*) cat "$D/text" ;;
        *) d="$out/bluesky/bsky.app"; mkdir -p "$d"
           for n in 1 2; do printf "%${n}00s" > "$d/$n.jpg"; echo "$d/$n.jpg"; done
           echo "[download][error] Failed to download 3.jpg" >&2; exit 4 ;;
        esac
        """#)
        return gallery
    }

    private func item(_ want: Want, _ tool: Tool, options: String? = nil) -> Item {
        var item = Item(url: page, source: .media(want), folder: downloads)
        (item.tool, item.options) = (tool, options)
        return item
    }

    func testWholeGallery() async throws {
        let gallery = gallery()
        await manager.add(item(Want(.all), .gallery))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertEqual(done.file?.standardizedFileURL.path, downloads.appendingPathComponent("bsky.app - Hello").path)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: done.file!.path).sorted(), ["1.jpg", "2.jpg"], "without the folders above it")
        XCTAssertEqual(done.total, 300, "of all files together")
        XCTAssertEqual(done.note, "1 file could not be downloaded.")
        XCTAssertEqual(done.category, .pictures)
        XCTAssertFalse(done.isConvertible)
        XCTAssertFalse(gallery.calls[1].contains("--range"))
        await manager.remove([done.id], deletingFiles: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: done.file!.path))
    }

    /// XDM fetches single files by itself, the way the site wants to be asked.
    func testOnePicture() async throws {
        let gallery = gallery()
        await manager.add(item(Want(.file, id: "2"), .gallery))
        let done = try await result()
        XCTAssertEqual(done.file?.lastPathComponent, "IMG 2.jpg", done.error ?? "")
        XCTAssertEqual(try Data(contentsOf: done.file!), sampleData(2000, seed: 2))
        XCTAssertEqual(server.seen("/p2").last?.headers["x-key"], "k")
        XCTAssertEqual(server.seen("/p2").last?.headers["referer"], "https://bsky.app/")
        XCTAssertEqual(gallery.calls.count, 1)
        XCTAssertEqual(done.quality?.label, "Picture 2")
    }

    // MARK: Originals

    private func original(_ id: String, _ formats: some Sequence<[String: Any]>) async throws -> Item {
        fake.answer(json: ["title": "Song", "duration": 6, "formats": Array(formats)])
        await manager.add(Item(url: URL(string: "https://video.example/\(id.hash)")!, source: .media(Want(id.hasPrefix("raw:v") ? .video : .audio, id: id)), folder: downloads))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        await manager.clearFinished()
        return done
    }

    func testNothingIsConvertedUnasked() async throws {
        let mp3 = scratch["song.mp3"], made = try await Subprocess.run(Helpers.requireFFmpeg(), ["-v", "error", "-nostdin", "-i", fixture("media/audio.m4a").path, "-c:a", "libmp3lame", mp3.path])
        XCTAssertEqual(made.status, 0, made.errors)
        var files = ["v": try Data(contentsOf: fixture("media/video.mp4")), "aac": try Data(contentsOf: fixture("media/audio.m4a")), "opus": try Data(contentsOf: fixture("media/sound.webm"))]
        files["mp3"] = try Data(contentsOf: mp3)
        for (name, data) in files { server.file("/" + name, data) }
        let formats = [("v", "mp4", "avc1.4d400b", "none"), ("aac", "m4a", "none", "mp4a.40.2"), ("opus", "webm", "none", "opus"), ("mp3", "mp3", "none", "mp3")].map { id, ext, video, sound -> [String: Any] in
            ["format_id": id, "ext": ext, "protocol": "https", "url": server.url("/" + id).absoluteString, "vcodec": video, "acodec": sound, "height": id == "v" ? 90 : NSNull()]
        }
        // Exactly what the server has, byte by byte.
        for (id, name) in [("raw:v", "Song.mp4"), ("raw:aac", "Song.m4a"), ("raw:opus", "Song.webm"), ("sound:mp3", "Song.mp3")] {
            let done = try await original(id, formats)
            XCTAssertEqual(done.file?.lastPathComponent, name)
            XCTAssertEqual(try Data(contentsOf: done.file!), files[String(id.split(separator: ":")[1])], id)
        }
        // The same sound in a file that players open.
        for (id, name, codec) in [("sound:opus", "Song.opus", "Opus"), ("m4a:aac", "Song (1).m4a", "AAC"), ("mp3:opus", "Song (1).mp3", "MP3")] {
            let done = try await original(id, formats.dropLast()), contents = try await manager.prober.toolbox.contents(of: done.file!)
            XCTAssertEqual(done.file?.lastPathComponent, name)
            XCTAssertEqual(contents.codecs, codec)
            XCTAssertEqual(contents.seconds!, 6, accuracy: 0.1)
        }
    }

    // MARK: Options

    /// With options the tool they are for does the whole job.
    func testOptionsForAnotherTool() async throws {
        let gallery = gallery()
        await manager.update { $0.options = [.gallery: "--write-metadata", .ytdlp: "--not-for-gallery-dl"] }
        await manager.add(item(Want(.file, id: "2"), .gallery, options: "--no-mtime"))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        XCTAssertEqual(done.tool, .gallery)
        XCTAssertTrue(gallery.calls[0].hasSuffix("--write-metadata --no-mtime \(page)"), gallery.calls[0])
        XCTAssertTrue(gallery.calls[1].contains("--range 2 --write-metadata --no-mtime "), gallery.calls[1])
        XCTAssertEqual(fake.calls, [], "yt-dlp has nothing to do with it")
    }

    func testSettingsForEachTool() throws {
        var settings = Settings()
        settings.options = [.gallery: "--range 1-5", .ytdlp: "-4"]
        try settings.save()
        XCTAssertEqual(Settings.load(), settings)
        XCTAssertTrue(try String(contentsOf: Paths.settings, encoding: .utf8).contains(#""gallery-dl" : "--range 1-5""#), "somebody may want to edit this by hand")
        XCTAssertEqual(settings.probing(.gallery, "--no-skip 'a b'").arguments, [.gallery: ["--range", "1-5", "--no-skip", "a b"], .ytdlp: ["-4"]])
        XCTAssertEqual(settings.probing(nil, "-6").arguments[.ytdlp], ["-4", "-6"], "nobody named means yt-dlp")
    }

    /// Version 2 had more tools and settings. Neither its list nor its settings may be lost.
    func testReadsWhatVersion2Left() throws {
        let old = Data(#"{"usesCategoryFolders": true, "connections": 4, "options": {"lux": "-x", "you-get": "-l", "gallery-dl": "--range 1-5"}}"#.utf8)
        let settings = try JSONDecoder().decode(Settings.self, from: old)
        XCTAssertEqual(settings.connections, 4)
        XCTAssertEqual(settings.options, [.gallery: "--range 1-5"])
        var item = Item(url: page, source: .media(Want()), folder: downloads)
        item.tool = .gallery
        let now = String(decoding: try JSONEncoder().encode([item]), as: UTF8.self)
        for (name, tool) in [("lux", Tool.ytdlp), ("you-get", .ytdlp), ("gallery-dl", .gallery)] {
            let then = now.replacingOccurrences(of: "\"tool\":\"gallery-dl\"", with: "\"tool\":\"\(name)\"")
            XCTAssertEqual(try JSONDecoder().decode([Item].self, from: Data(then.utf8)).first?.tool, tool)
        }
        XCTAssertThrowsError(try JSONDecoder().decode([Tool].self, from: Data(#"["rm"]"#.utf8)))
    }
}
