import XCTest
@testable import XDMCore

/// Stand-ins for every place the tools come from.
final class FakeSources {
    let server = TestServer()
    private let scratch: Scratch
    private(set) var sources: Toolbox.Sources

    init(_ scratch: Scratch) async throws {
        self.scratch = scratch
        try FileManager.default.createDirectory(at: scratch["pypi"], withIntermediateDirectories: true)
        // A Python that only knows how to install things and to run them.
        let python = try await Self.pack(["python/bin/python3.13": """
            #!/bin/sh
            shift 4 # -I -u -X utf8
            index='\(scratch["pypi"].path)'
            case "$1" in
            --version) echo 'Python 3.13.18' ;;
            -c) shift 2; folder=$(echo "$1" | head -1); module=$2; shift 3
              echo "$module $*" >> "$index/runs"
              . "$folder/$module/__main__.py" ;;
            -m) shift 6 # -m pip --isolated --disable-pip-version-check --no-input --retries
              shift 3 # 2 --timeout 20
              echo "$*" >> "$index/pip"
              if [ "$1" = index ]; then
                if [ "$4" = --pre ]; then v=$(cat "$index/$3.nightly"); else v=$(cat "$index/$3") || { echo "ERROR: No matching distribution found for $3" >&2; exit 1; }; fi
                printf '%s (%s)\\nAvailable versions: %s\\n' "$3" "$v" "$v"
              else
                for last in "$@"; do [ "$before" = --target ] && target="$last"; before="$last"; done
                name=${last%%==*}; name=${name%%\\[*}; module=$(echo "$name" | tr - _); v=${last##*==}
                echo 'Progress 1000000 of 5000000'
                [ -e "$index/slow" ] && sleep 1
                mkdir -p "$target/$module"
                echo "[ '$v' = 3.0 ] && { echo 'dyld: library not loaded' >&2; exit 1; }; echo $v" > "$target/$module/__main__.py"
              fi ;;
            esac
            """, "python/lib/python3.13/os.py": "", "python/lib/python3.13/idlelib/idle.py": "", "python/include/python3.13/Python.h": "", "python/lib/libtcl9.0.dylib": ""], in: scratch)
        sources = Toolbox.Sources(python: server.url("/python.tar.gz"), pythonHash: try Crypto.sha256(ofFile: python))
        server.file("/python.tar.gz", try Data(contentsOf: python))
        sources.ffmpeg = server.url("/ffmpeg/latest/ffmpeg.zip")
        sources.ffmpegTeam = nil
    }

    var toolbox: Toolbox { Toolbox(home: scratch["tools"], sources: sources) }

    func publish(_ package: String, _ version: String) throws { try Data(version.utf8).write(to: scratch["pypi/" + package]) }
    private func read(_ name: String) -> [String] { ((try? String(contentsOf: scratch["pypi/" + name], encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var pip: [String] { read("pip") }
    var runs: [String] { read("runs") }

    func publishFFmpeg(_ version: String, hash: String? = nil) async throws {
        let folder = scratch["ffmpeg-\(version)"], zip = scratch["ffmpeg-\(version).zip"]
        try Self.write("#!/bin/sh\necho 'ffmpeg version \(version)-https://example.com Copyright (c) 2000-2026 the FFmpeg developers'\n", to: folder.appendingPathComponent("ffmpeg"))
        let made = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-qj", zip.path, folder.appendingPathComponent("ffmpeg").path])
        XCTAssertEqual(made.status, 0, made.errors)
        let path = "/ffmpeg/17_\(version)/ffmpeg.zip", sum = try hash ?? Crypto.sha256(ofFile: zip)
        server.route("/ffmpeg/latest/ffmpeg.zip") { $1.send(307, ["Location": path]) }
        server.file(path, try Data(contentsOf: zip))
        server.route(path + ".sha256") { $1.send(200, "text/plain", sum + "  ffmpeg.zip\n") }
    }

    private static func write(_ text: String, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    private static func pack(_ files: [String: String], in scratch: Scratch) async throws -> URL {
        let folder = scratch["pack-\(UUID().uuidString)"], archive = folder.appendingPathExtension("tar.gz")
        for (name, text) in files { try write(text, to: folder.appendingPathComponent(name)) }
        let made = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-czf", archive.path, "-C", folder.path, "."])
        XCTAssertEqual(made.status, 0, made.errors)
        return archive
    }
}

final class ToolboxTests: XCTestCase {
    private var scratch: Scratch!
    private var fake: FakeSources!

    override func setUp() async throws {
        Watchdog.start(for: name)
        scratch = Scratch()
        for tool in Tool.allCases { unsetenv("XDM_" + tool.rawValue.uppercased().filter(\.isLetter)) }
        fake = try await FakeSources(scratch)
    }
    override func tearDown() { Watchdog.stop() }

    private func contents(_ path: String) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: scratch[path].path)) ?? []).sorted() }

    func testInstallsAndUpdates() async throws {
        try fake.publish("yt-dlp", "1.0")
        let toolbox = fake.toolbox
        XCTAssertNil(toolbox.version(of: .ytdlp))
        let command = try await toolbox.command(for: .ytdlp), answer = try await command.run(["--print", "x"])
        XCTAssertEqual(answer.text, "1.0\n")
        XCTAssertTrue(fake.runs.last!.hasPrefix("yt_dlp ") && fake.runs.last!.hasSuffix(" --print x"), "with an engine for JavaScript in between, if there is one")
        XCTAssertTrue(fake.pip.last!.hasSuffix("yt-dlp[default,curl-cffi]==1.0"), "with everything it needs to look like a browser")
        XCTAssertEqual(toolbox.version(of: .ytdlp), "1.0")
        XCTAssertEqual(toolbox.version(of: .python), "3.13.18")
        XCTAssertGreaterThan(toolbox.size(of: .ytdlp) ?? 0, 0)
        let python = "tools/python/" + String(fake.sources.pythonHash.prefix(40))
        XCTAssertEqual(contents(python), ["bin", "lib"])
        XCTAssertEqual(contents(python + "/lib"), ["python3.13"])
        XCTAssertEqual(contents(python + "/lib/python3.13"), ["os.py"], "nobody needs the rest")

        // Another tool shares the Python.
        try fake.publish("gallery-dl", "1.5")
        try await toolbox.install(.gallery)
        XCTAssertEqual(fake.server.count("/python.tar.gz"), 1)

        let calls = fake.pip.count, soon = try await toolbox.update(.ytdlp)
        XCTAssertFalse(soon, "checked a moment ago")
        XCTAssertEqual(fake.pip.count, calls)
        let same = try await toolbox.update(.ytdlp, force: true)
        XCTAssertFalse(same)

        try fake.publish("yt-dlp", "2.0")
        let isNew = try await toolbox.update(.ytdlp, force: true)
        XCTAssertTrue(isNew)
        XCTAssertEqual(toolbox.version(of: .ytdlp), "2.0")
        XCTAssertEqual(contents("tools/yt-dlp"), ["1.0", "2.0", "installed.json", "lock"], "a download may still be using the old one")
        _ = try await toolbox.update(.ytdlp, force: true)
        XCTAssertEqual(contents("tools/yt-dlp"), ["2.0", "installed.json", "lock"])

        // This one does not start.
        try fake.publish("yt-dlp", "3.0")
        let refused = await problem { try await toolbox.update(.ytdlp, force: true) }
        XCTAssertEqual(refused?.kind, .missingTool)
        XCTAssertTrue(refused!.message.contains("library not loaded"), refused!.message)
        XCTAssertEqual(toolbox.version(of: .ytdlp), "2.0")
        XCTAssertEqual(contents("tools/yt-dlp"), ["2.0", "installed.json", "lock"], "nothing half finished stays")

        try fake.publish("yt-dlp.nightly", "3.1.dev0")
        _ = try await toolbox.update(.ytdlp, .nightly, force: true)
        XCTAssertEqual(toolbox.version(of: .ytdlp), "3.1")

        try await toolbox.remove(.ytdlp)
        XCTAssertNil(toolbox.version(of: .ytdlp))
        XCTAssertNotNil(toolbox.version(of: .python), "gallery-dl still needs it")
        try await toolbox.remove(.gallery)
        XCTAssertNil(toolbox.version(of: .python))
        XCTAssertEqual(contents("tools/python"), ["lock"])
    }

    func testSaysWhatIsWrong() async throws {
        let toolbox = fake.toolbox, missing = await problem { try await toolbox.install(.gallery) }
        XCTAssertEqual(missing?.message, "gallery-dl could not be installed. pypi.org could not provide it: No matching distribution found for gallery-dl")
        let unreachable = await problem { try await toolbox.install(.ffmpeg) }
        XCTAssertTrue(unreachable!.message.hasPrefix("FFmpeg could not be installed."), unreachable!.message)
    }

    /// An archive that does not match its checksum must never replace a working version.
    func testTamperedReleases() async throws {
        let toolbox = fake.toolbox
        try await fake.publishFFmpeg("9.1")
        try await toolbox.install(.ffmpeg)
        XCTAssertEqual(toolbox.version(of: .ffmpeg), "9.1")
        XCTAssertNil(toolbox.version(of: .python), "not needed for this one")
        for hash in [String(repeating: "a", count: 64), "<html>"] {
            try await fake.publishFFmpeg("9.2", hash: hash)
            let refused = await problem { try await toolbox.update(.ffmpeg, force: true) }
            XCTAssertEqual(refused?.kind, .missingTool)
            XCTAssertEqual(toolbox.version(of: .ffmpeg), "9.1")
        }
        try await fake.publishFFmpeg("9.2")
        try await toolbox.update(.ffmpeg, force: true)
        XCTAssertEqual(toolbox.version(of: .ffmpeg), "9.2")

        fake.server.file("/python.tar.gz", sampleData(5000))
        try fake.publish("yt-dlp", "1.0")
        let refused = await problem { try await toolbox.install(.ytdlp) }
        XCTAssertTrue(refused!.message.contains("Python could not be installed. The downloaded file does not match"), refused!.message)
    }

    func testCompleteFFmpeg() async throws {
        try await fake.publishFFmpeg("9.1")
        let toolbox = fake.toolbox
        XCTAssertNil(toolbox.ffmpeg)
        let program = try await toolbox.completeFFmpeg()
        XCTAssertEqual(toolbox.version(of: .ffmpeg), "9.1")
        XCTAssertEqual(toolbox.ffmpeg, program)
        // From now on the tools use it.
        try fake.publish("gallery-dl", "1.5")
        let path = try await toolbox.command(for: .gallery).environment["PATH"]!
        XCTAssertTrue(path.hasPrefix(program.deletingLastPathComponent().path + ":"), path)
    }

    func testClearsAwayWhatVersion2Had() async throws {
        for path in ["lux/v0.24.1", "you-get/0.4", "phantomjs/x", "gallery-dl/1.5"] { try FileManager.default.createDirectory(at: scratch["tools/" + path], withIntermediateDirectories: true) }
        await fake.toolbox.removeRetired()
        XCTAssertEqual(contents("tools"), ["gallery-dl"])
    }

    func testNobodyWaitsForAnInstallation() async throws {
        try fake.publish("yt-dlp", "1.0")
        try fake.publish("slow", "")
        let toolbox = fake.toolbox, one = Task { try await toolbox.command(for: .ytdlp) }, two = Task { try await toolbox.command(for: .ytdlp) }
        while toolbox.installing[.ytdlp] ?? 0 == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        let start = Date()
        one.cancel()
        do { _ = try await one.value; XCTFail("cancelled") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        let answer = try await two.value.run(["x"])
        XCTAssertEqual(answer.text, "1.0\n", "the other one still gets it")
        XCTAssertEqual(toolbox.installing, [:])

        try fake.publish("yt-dlp", "1.1")
        let three = Task { try await toolbox.update(.ytdlp, force: true) }
        while toolbox.installing[.ytdlp] ?? 0 == 0 { try await Task.sleep(nanoseconds: 10_000_000) }
        await toolbox.stop()
        do { _ = try await three.value; XCTFail("stopped") } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(contents("tools/yt-dlp"), ["1.0", "installed.json", "lock"], "nothing half finished stays")
    }

    func testTwoProcessesInstallOnlyOnce() async throws {
        try fake.publish("yt-dlp", "1.0")
        try fake.publish("slow", "")
        let toolboxes = (0..<4).map { _ in fake.toolbox }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for toolbox in toolboxes { group.addTask { try await toolbox.install(.ytdlp) } }
            try await group.waitForAll()
        }
        XCTAssertEqual(fake.server.count("/python.tar.gz"), 1)
        XCTAssertEqual(fake.pip.filter { $0.hasPrefix("install") }.count, 1)
        XCTAssertEqual(contents("tools/yt-dlp"), ["1.0", "installed.json", "lock"])
    }

    func testFindsChecksum() {
        let hash = String(repeating: "ab", count: 32)
        XCTAssertEqual(Toolbox.hash(of: "x.zip", in: "\(String(repeating: "0", count: 64))  x\n\(hash)  x.zip\n"), hash)
        XCTAssertEqual(Toolbox.hash(of: "x.zip", in: "\(hash.uppercased()) *x.zip"), hash)
        XCTAssertNil(Toolbox.hash(of: "x.zip", in: "<html>Unicorn!</html>"))
        XCTAssertNil(Toolbox.hash(of: "x.zip", in: "short  x.zip"))
    }
}
