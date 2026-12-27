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
        sources = Toolbox.Sources(python: server.url("/python.tar.gz"), pythonHash: try Crypto.sha256(ofFile: python), phantom: server.url("/phantomjs-2.1.1.tar.gz"), phantomHash: "")
        server.file("/python.tar.gz", try Data(contentsOf: python))
        sources.lux = server.url("/lux/releases")
        sources.ffmpeg = server.url("/ffmpeg/latest/ffmpeg.zip")
        sources.ffmpegTeam = nil
    }

    var toolbox: Toolbox { Toolbox(home: scratch["tools"], sources: sources) }

    func publish(_ package: String, _ version: String) throws { try Data(version.utf8).write(to: scratch["pypi/" + package]) }
    private func read(_ name: String) -> [String] { ((try? String(contentsOf: scratch["pypi/" + name], encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var pip: [String] { read("pip") }
    var runs: [String] { read("runs") }

    func publishLux(_ version: String, hash: String? = nil) async throws {
        #if os(macOS)
        let name = "lux_\(version)_Darwin_x86_64.tar.gz"
        #else
        let name = "lux_\(version)_Linux_x86_64.tar.gz"
        #endif
        let archive = try await Self.pack(["lux": "#!/bin/sh\necho 'lux: version \(version), A fast and simple video downloader.'\n", "README.md": "x"], in: scratch)
        let sum = try hash ?? Crypto.sha256(ofFile: archive), tag = "/lux/releases/tag/v\(version)", files = "/lux/releases/download/v\(version)/"
        server.route("/lux/releases/latest") { $1.send(302, ["Location": tag]) }
        server.route(tag) { $1.send(200, "text/html", "<html>") }
        server.file(files + name, try Data(contentsOf: archive))
        server.route(files + "lux_\(version)_checksums.txt") { $1.send(200, "text/plain", "\(String(repeating: "0", count: 64))  other.tar.gz\n\(sum)  \(name)\n") }
    }

    func publishFFmpeg(_ version: String) async throws {
        let folder = scratch["ffmpeg-\(version)"], zip = scratch["ffmpeg-\(version).zip"]
        try Self.write("#!/bin/sh\necho 'ffmpeg version \(version)-https://example.com Copyright (c) 2000-2026 the FFmpeg developers'\n", to: folder.appendingPathComponent("ffmpeg"))
        let made = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/zip"), ["-qj", zip.path, folder.appendingPathComponent("ffmpeg").path])
        XCTAssertEqual(made.status, 0, made.errors)
        let path = "/ffmpeg/17_\(version)/ffmpeg.zip", sum = try Crypto.sha256(ofFile: zip)
        server.route("/ffmpeg/latest/ffmpeg.zip") { $1.send(307, ["Location": path]) }
        server.file(path, try Data(contentsOf: zip))
        server.route(path + ".sha256") { $1.send(200, "text/plain", sum + "  ffmpeg.zip\n") }
    }

    /// A program with this C code takes the place of PhantomJS. A script could not run where PhantomJS does.
    func publishPhantom(_ code: String) async throws {
        let source = scratch["phantom.c"], folder = scratch["phantomjs-2.1.1"]
        try Data(code.utf8).write(to: source)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("examples"), withIntermediateDirectories: true)
        let built = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/cc"), ["-o", folder.appendingPathComponent("bin/phantomjs").path, source.path])
        XCTAssertEqual(built.status, 0, built.errors)
        let archive = scratch["phantom.tar.gz"]
        _ = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/tar"), ["-czf", archive.path, "-C", scratch.url.path, "phantomjs-2.1.1"])
        sources.phantomHash = try Crypto.sha256(ofFile: archive)
        server.file("/phantomjs-2.1.1.tar.gz", try Data(contentsOf: archive))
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
        XCTAssertEqual(fake.runs.last, "yt_dlp --print x")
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
        let toolbox = fake.toolbox, missing = await problem { try await toolbox.install(.youget) }
        XCTAssertEqual(missing?.message, "you-get could not be installed. pypi.org could not provide it: No matching distribution found for you-get")
        let unreachable = await problem { try await toolbox.install(.lux) }
        XCTAssertTrue(unreachable!.message.hasPrefix("Lux could not be installed."), unreachable!.message)
    }

    /// An archive that does not match its checksum must never replace a working version.
    func testTamperedReleases() async throws {
        let toolbox = fake.toolbox
        try await fake.publishLux("0.1.0")
        let command = try await toolbox.command(for: .lux), answer = try await command.run(["-v"])
        XCTAssertTrue(answer.text.contains("version 0.1.0"))
        XCTAssertEqual(toolbox.version(of: .lux), "0.1.0")
        XCTAssertNil(toolbox.version(of: .python), "not needed for this one")
        for hash in [String(repeating: "a", count: 64), "<html>"] {
            try await fake.publishLux("0.2.0", hash: hash)
            let refused = await problem { try await toolbox.update(.lux, force: true) }
            XCTAssertEqual(refused?.kind, .missingTool)
            XCTAssertEqual(toolbox.version(of: .lux), "0.1.0")
        }
        try await fake.publishLux("0.2.0")
        try await toolbox.update(.lux, force: true)
        XCTAssertEqual(toolbox.version(of: .lux), "0.2.0")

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
        try await fake.publishLux("0.1.0")
        let path = try await toolbox.command(for: .lux).environment["PATH"]!
        XCTAssertTrue(path.hasPrefix(program.deletingLastPathComponent().path + ":"), path)
    }

    /// Fetched the first time a page needs it, and kept from the user's files.
    func testPhantomJS() async throws {
        try await fake.publishPhantom(#"""
            #include <stdio.h>
            #include <string.h>
            int main(int c, char **v) {
                if (c == 2) return puts("2.1.1"), 0;
                FILE *f = fopen(v[2], v[1][0] == 'w' ? "w" : "r");
                puts(f && (v[1][0] == 'w' || fgetc(f) != EOF) ? "allowed" : "refused");
                return 0;
            }
            """#)
        try fake.publish("yt-dlp", "1.0")
        let toolbox = fake.toolbox
        try await toolbox.install(.ytdlp)
        // The way yt-dlp puts it.
        let program = scratch["tools/yt-dlp/1.0/yt_dlp/__main__.py"]
        try Data("phantomjs --version || { echo 'ERROR: [iq.com] x: PhantomJS not found, Please download it from https://phantomjs.org/download.html' >&2; exit 1; }".utf8).write(to: program)
        let errand = Errand(.ytdlp, from: toolbox, for: Lookup(url: URL(string: "https://www.iq.com/play/x")!), session: nil, .init())
        let answer = try await errand.run(["x"])
        XCTAssertEqual(answer.text, "2.1.1\n", answer.errors)
        XCTAssertEqual(toolbox.version(of: .phantomjs), "2.1.1")
        _ = try await errand.run(["x"])
        XCTAssertEqual(fake.server.count("/phantomjs-2.1.1.tar.gz"), 1)

        let folder = "tools/phantomjs/" + String(fake.sources.phantomHash.prefix(40)), phantom = scratch[folder + "/phantomjs"]
        XCTAssertFalse(contents(folder).contains("examples"))
        func attempt(_ how: String, _ file: URL) async throws -> String { try await Subprocess.run(phantom, [how, file.path]).text }
        let own = scratch["cookies.txt"], written = try await attempt("write", own), read = try await attempt("read", phantom)
        XCTAssertEqual(written, "allowed\n", "yt-dlp passes everything through the folder for temporary files")
        XCTAssertEqual(read, "allowed\n")
        #if os(macOS)
        let private_ = URL(fileURLWithPath: #filePath), elsewhere = URL(fileURLWithPath: "/private/tmp/xdm-\(UUID().uuidString)")
        let secret = try await attempt("read", private_), stray = try await attempt("write", elsewhere)
        if private_.path.hasPrefix("/Users/") { XCTAssertEqual(secret, "refused\n") }
        XCTAssertEqual(stray, "refused\n")
        #endif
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
        XCTAssertEqual(Toolbox.hash(of: "lux.zip", in: "\(String(repeating: "0", count: 64))  lux\n\(hash)  lux.zip\n"), hash)
        XCTAssertEqual(Toolbox.hash(of: "lux.zip", in: "\(hash.uppercased()) *lux.zip"), hash)
        XCTAssertNil(Toolbox.hash(of: "lux.zip", in: "<html>Unicorn!</html>"))
        XCTAssertNil(Toolbox.hash(of: "lux.zip", in: "short  lux.zip"))
    }
}
