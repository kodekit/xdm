import Foundation

/// What XDM fetches on demand instead of carrying it around.
public enum Package: String, Codable, CaseIterable, Sendable {
    case ytdlp = "yt-dlp", lux, youget = "you-get", gallery = "gallery-dl"
    /// What three of the tools are written in.
    case python
    /// With every codec there is. The small one inside XDM joins videos and makes the usual sound files.
    case ffmpeg
    /// A browser without a window. A few sites only tell yt-dlp where a video is after it ran their scripts.
    case phantomjs

    public var tool: Tool? { Tool(rawValue: rawValue) }

    public var name: String {
        switch self {
        case .python: return "Python"
        case .ffmpeg: return "FFmpeg"
        case .phantomjs: return "PhantomJS"
        default: return tool!.name
        }
    }

    public var summary: String {
        switch self {
        case .python: return "Runs yt-dlp, you-get and gallery-dl"
        case .ffmpeg: return "Converts to every format"
        case .phantomjs: return "Helps yt-dlp with a few sites, such as iq.com"
        default: return tool!.summary
        }
    }

    var isWrittenInPython: Bool { tool != nil && self != .lux }
}

extension Tool {
    public var package: Package { Package(rawValue: rawValue)! }
    fileprivate var module: String { rawValue.replacingOccurrences(of: "-", with: "_") }
    /// A program to use in place of the installed one, for tests: `XDM_YTDLP`, `XDM_LUX`, `XDM_YOUGET`, `XDM_GALLERYDL`.
    fileprivate var replacement: URL? {
        ProcessInfo.processInfo.environment["XDM_" + rawValue.uppercased().filter(\.isLetter)].map { URL(fileURLWithPath: $0) }
    }
}

/// Fetches the tools from where their makers publish them, makes sure they are what they should be, and keeps them up to date.
///
/// All heavy work happens in other programs (tar, pip), so that none of it ever weighs on XDM itself.
public actor Toolbox {
    public static let shared = Toolbox()

    struct Sources: Sendable {
        /// Python and PhantomJS are always the same, so what they must look like is known.
        var python: URL, pythonHash: String
        /// Its makers stopped in 2016 and their own link is dead. This copy is the one they gave to npm, and matches the checksum on phantomjs.org.
        var phantom: URL, phantomHash: String
        var lux = URL(string: "https://github.com/iawia002/lux/releases")!
        /// The FFmpeg project itself only publishes source code. These builds follow its releases, with current libraries.
        var ffmpeg = URL(string: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/amd64/release/ffmpeg.zip")!
        /// The team that signs them, as Apple knows it.
        var ffmpegTeam: String? = "KU3N25YGLU"

        #if os(macOS)
        private static let system = "x86_64-apple-darwin", hash = "f42a1c210e73a27dcbecb5bafc0ef6733b5d9f2606c73fc714ecef3e3428cfc0"
        private static let phantom = ("macosx.zip", "538cf488219ab27e309eafc629e2bcee9976990fe90b1ec334f541779150f8c1")
        #else
        private static let system = "x86_64-unknown-linux-gnu", hash = "ff74eb4cbfedf13968cb04545b4626bbcd1c05bf976f7dbaa625cb5143ef44b7"
        private static let phantom = ("linux-x86_64.tar.bz2", "86dd9a4bf4aee45f1a84c9f61cf1947c1d6dce9b9e8d2a907105da7852460d2f")
        #endif
        private static let version = "3.13.18", date = "20261215"
        static let official = Sources(
            python: URL(string: "https://github.com/astral-sh/python-build-standalone/releases/download/\(date)/cpython-\(version)%2B\(date)-\(system)-install_only_stripped.tar.gz")!,
            pythonHash: hash, phantom: URL(string: "https://github.com/Medium/phantomjs/releases/download/v2.1.1/phantomjs-2.1.1-\(phantom.0)")!, phantomHash: phantom.1)
    }

    private struct Installed: Codable {
        var version: String
        /// Tells one release from the next.
        var release: String
        var folder: String
        var bytes: Int64
        var checked: Date
        /// The Python that a package was put together for.
        var python: String?
    }

    /// Packages contain parts that only fit one series of Python.
    private static let series = "3.13"

    private let home: URL
    private let sources: Sources
    private var running: [Package: Task<Void, Error>] = [:]
    private let state = Locked<[Package: Double]>([:])

    init(home: URL = Paths.tools, sources: Sources = .official) { (self.home, self.sources) = (home, sources) }

    // MARK: What is there

    /// The installations under way, with their progress from 0 to 1.
    public nonisolated var installing: [Package: Double] { state.current }

    public nonisolated func version(of package: Package) -> String? { installed(package)?.version }
    nonisolated func has(_ tool: Tool) -> Bool { tool.replacement != nil || version(of: tool.package) != nil }
    /// How much room it takes.
    public nonisolated func size(of package: Package) -> Int64? { installed(package)?.bytes }

    /// The complete FFmpeg, if it has been needed before.
    public nonisolated var ffmpeg: URL? {
        ProcessInfo.processInfo.environment["XDM_FFMPEG_FULL"].map { URL(fileURLWithPath: $0) } ?? program(.ffmpeg)
    }

    private nonisolated func home(_ package: Package) -> URL { home.appendingPathComponent(package.rawValue, isDirectory: true) }
    private nonisolated func record(_ package: Package) -> URL { home(package).appendingPathComponent("installed.json") }

    private nonisolated func installed(_ package: Package) -> Installed? {
        guard let data = try? Data(contentsOf: record(package)), let found = try? JSONDecoder().decode(Installed.self, from: data),
              FileManager.default.fileExists(atPath: Self.program(package, in: home(package).appendingPathComponent(found.folder)).path),
              !package.isWrittenInPython || found.python == Self.series, package != .python || found.release == sources.pythonHash else { return nil }
        return found
    }

    private nonisolated func folder(_ package: Package) -> URL? { installed(package).map { home(package).appendingPathComponent($0.folder, isDirectory: true) } }
    private nonisolated func program(_ package: Package) -> URL? { folder(package).map { Self.program(package, in: $0) } }

    private static func program(_ package: Package, in folder: URL) -> URL {
        switch package {
        case .python: return folder.appendingPathComponent("bin/python\(series)")
        case .lux, .ffmpeg, .phantomjs: return folder.appendingPathComponent(package.rawValue)
        default: return folder.appendingPathComponent(package.tool!.module + "/__main__.py")
        }
    }

    // MARK: Using it

    /// How to run `tool`, which is installed first if necessary.
    public func command(for tool: Tool, channel: Tool.Channel = .stable) async throws -> Command {
        var command: Command
        if let replacement = tool.replacement {
            command = Command(replacement)
        } else {
            try await install(tool.package, channel)
            guard let folder = folder(tool.package) else { throw XDMError(.missingTool, "\(tool.name) is missing. Please try again.") }
            command = try self.command(tool, in: folder)
        }
        // The tools find these by their names.
        for helper in [ffmpeg, program(.phantomjs)] { if let helper { command.add(folderOf: helper) } }
        return command
    }

    /// The complete FFmpeg, installed first if necessary.
    public func completeFFmpeg() async throws -> URL {
        if let ffmpeg { return ffmpeg }
        try await install(.ffmpeg, .stable)
        guard let ffmpeg else { throw XDMError(.missingTool, "FFmpeg is missing. Please try again.") }
        return ffmpeg
    }

    /// Runs a module with nothing around it: no settings, packages or folders of another Python get in.
    private static let launcher = """
        import runpy, sys, warnings
        warnings.filterwarnings("ignore", message=".*in sys.modules after import")
        folders, module, name = sys.argv[1:4]
        sys.path[:0] = folders.splitlines()
        sys.argv[:] = [name] + sys.argv[4:]
        runpy.run_module(module, run_name="__main__")
        """

    private func command(_ tool: Tool, in folder: URL) throws -> Command {
        guard tool.package.isWrittenInPython else { return Command(Self.program(tool.package, in: folder)) }
        // gallery-dl leaves some videos to yt-dlp.
        let folders = [folder] + (tool == .gallery ? [self.folder(.ytdlp)].compactMap { $0 } : [])
        return try python(["-c", Self.launcher, folders.map(\.path).joined(separator: "\n"), tool.module, tool.rawValue])
    }

    private func python(_ arguments: [String], in folder: URL? = nil) throws -> Command {
        guard let python = folder.map({ Self.program(.python, in: $0) }) ?? program(.python) else { throw XDMError(.missingTool, "Python is missing. Please try again.") }
        return Command(python, prefix: ["-I", "-u", "-X", "utf8"] + arguments)
    }

    // MARK: Installing

    /// Installs `package` unless it is there already, along with what it needs.
    public func install(_ package: Package, _ channel: Tool.Channel = .stable) async throws {
        guard installed(package) == nil || package.isWrittenInPython && installed(.python) == nil else { return }
        try await prepare(package, channel, isUpdate: false)
    }

    /// Looks for a newer version, at most once a day unless forced. Returns true if one was installed.
    @discardableResult
    public func update(_ package: Package, _ channel: Tool.Channel = .stable, force: Bool = false) async throws -> Bool {
        guard package.tool?.replacement == nil else { return false }
        let before = installed(package)
        if !force, let before, abs(before.checked.timeIntervalSinceNow) < 86_400 { return false }
        try await prepare(package, channel, isUpdate: true)
        return installed(package)?.release != before?.release
    }

    /// Brings everything that is in use up to date, or at least what can be.
    public func updateAll(_ channel: Tool.Channel = .stable) async {
        for package in Package.allCases where ![.python, .phantomjs].contains(package) && FileManager.default.fileExists(atPath: record(package).path) {
            do { try await update(package, package == .ytdlp ? channel : .stable) } catch { Log.debug("\(package.name): \(error.localizedDescription)") }
        }
    }

    public func remove(_ package: Package) async throws {
        running[package]?.cancel()
        _ = await running[package]?.result
        let lock = try await lock(package)
        defer { close(lock) }
        clear(home(package))
        // Nobody else needs Python.
        if package.isWrittenInPython, !Package.allCases.contains(where: { $0.isWrittenInPython && installed($0) != nil }) { clear(home(.python)) }
    }

    /// Gives all installations up and waits until nothing is left of them.
    func stop() async {
        let tasks = Array(running.values)
        tasks.forEach { $0.cancel() }
        for task in tasks { _ = await task.result }
    }

    private func prepare(_ package: Package, _ channel: Tool.Channel, isUpdate: Bool) async throws {
        if package.isWrittenInPython, installed(.python) == nil { try await prepare(.python, channel, isUpdate: false) }
        let task = running[package] ?? Task {
            defer { running[package] = nil; state.with { $0[package] = nil } }
            let lock = try await lock(package)
            defer { close(lock) }
            if !isUpdate, installed(package) != nil { return } // another process was faster
            do { try await fetch(package, channel) } catch let error as XDMError {
                throw XDMError(error.kind, "\(package.name) could not be installed. \(error.message)")
            }
        }
        running[package] = task
        try await task.wait()
    }

    /// The app and the command line share the folder. Only one of them may change it at a time.
    private func lock(_ package: Package) async throws -> Int32 {
        try Paths.ensurePrivateDirectory(home(package))
        let file = open(home(package).appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw XDMError(.disk, "\(package.name) could not be installed: \(String(cString: strerror(errno)))") }
        while flock(file, LOCK_EX | LOCK_NB) != 0, [EWOULDBLOCK, EINTR].contains(errno) { // some network disks have no locks
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { close(file); throw error }
        }
        return file
    }

    private func clear(_ home: URL, except folder: String? = nil) {
        let kept = ["lock"] + (folder.map { [$0, "installed.json"] } ?? [])
        for item in (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? [] where !kept.contains(item) {
            try? FileManager.default.removeItem(at: home.appendingPathComponent(item))
        }
    }

    private struct Release { var id: String, source: URL? }

    private func fetch(_ package: Package, _ channel: Tool.Channel) async throws {
        state.with { $0[package] = 0 }
        let home = home(package), current = installed(package)
        // Older versions stay until the next check, because a download may still be running from them.
        if let current { clear(home, except: current.folder) }
        let latest = try await latest(package, channel)
        if var current, current.release == latest.id {
            current.checked = Date()
            return try Paths.writePrivate(JSONEncoder().encode(current), to: record(package))
        }

        let staging = home.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        try Paths.ensurePrivateDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }
        let unpacked = try await unpack(package, latest, in: staging)

        // Running it once proves that it works here before it replaces anything, and gets the system's checks over with.
        let command = package == .python ? try python([], in: unpacked) : try package.tool.map { try self.command($0, in: unpacked) } ?? Command(Self.program(package, in: unpacked))
        let answer = try await command.run([package == .ffmpeg ? "-version" : "--version"])
        let said = answer.text + answer.errors
        guard answer.status == 0, let number = said.range(of: #"\d+(\.\d+)+"#, options: .regularExpression) else {
            throw XDMError(.missingTool, "The new version does not run on this Mac. \(answer.errors.suffix(200))")
        }
        let folder = Filename.sanitize(String(latest.id.prefix(40))), target = home.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: unpacked, to: target)
        if current == nil { clear(home, except: folder) } // whatever was there does not work any more
        let size = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/du"), ["-sk", target.path]).text.prefix { $0.isNumber }
        let new = Installed(version: String(said[number]), release: latest.id, folder: folder, bytes: (Int64(size) ?? 0) << 10, checked: Date(),
                            python: package.isWrittenInPython ? Self.series : nil)
        try Paths.writePrivate(JSONEncoder().encode(new), to: record(package))
    }

    // MARK: Sources

    private func latest(_ package: Package, _ channel: Tool.Channel) async throws -> Release {
        switch package {
        case .python: return Release(id: sources.pythonHash, source: sources.python)
        case .phantomjs: return Release(id: sources.phantomHash, source: sources.phantom)
        case .lux: // …/releases/latest leads to …/releases/tag/v0.24.1
            let tag = try await destination(sources.lux.appendingPathComponent("latest")).lastPathComponent
            guard tag.contains(where: \.isNumber) else { throw XDMError(.missingTool, "Its current version could not be found.") }
            return Release(id: tag, source: sources.lux.appendingPathComponent("download/\(tag)"))
        case .ffmpeg: // …/latest/…/ffmpeg.zip leads to …/1795212433_9.1/ffmpeg.zip
            let archive = try await destination(sources.ffmpeg)
            return Release(id: archive.deletingLastPathComponent().lastPathComponent, source: archive)
        case .ytdlp, .youget, .gallery: // yt-dlp (2026.12.12)
            let answer = try await pip(["index", "versions", package.rawValue] + (package == .ytdlp && channel == .nightly ? ["--pre"] : []))
            guard let version = answer.split(whereSeparator: \.isNewline).first?.split(whereSeparator: { "() ".contains($0) }).last else {
                throw XDMError(.missingTool, "Its current version could not be found.")
            }
            return Release(id: String(version), source: nil)
        }
    }

    /// Where a link ends up.
    private func destination(_ link: URL) async throws -> URL {
        do { return try await HTTPFetcher(context: HTTPContext()).fetch(link, range: 0..<1, timeout: 30).response.url ?? link } catch { throw Self.explain(error) }
    }

    private static func explain(_ error: Error) -> Error { error is CancellationError || error is XDMError ? error : HTTPDownload.describe(error) }

    /// Puts the files of a release into a folder of their own.
    private func unpack(_ package: Package, _ release: Release, in staging: URL) async throws -> URL {
        let folder = staging.appendingPathComponent("new", isDirectory: true)
        switch package {
        case .python:
            let archive = try await download(release.source!, hash: sources.pythonHash, for: package, to: staging)
            // The parts for windows, for programmers and for building it into other programs are more than a third of it.
            let lib = "python/lib/", series = lib + "python\(Self.series)/"
            try await Self.unpack(archive, into: folder, without: ["python/include", "python/share", lib + "pkgconfig", lib + "libpython*"]
                + ["tcl*", "libtcl*", "tk*", "libtk*", "itcl*", "thread*"].map { lib + $0 }
                + ["config-*", "ensurepip", "idlelib", "pydoc_data", "tkinter", "turtledemo", "turtle.py"].map { series + $0 })
            return folder.appendingPathComponent("python", isDirectory: true)
        case .phantomjs:
            let archive = try await download(release.source!, hash: sources.phantomHash, for: package, to: staging)
            try await Self.unpack(archive, into: folder, without: ["*/examples", "*/ChangeLog", "*/README.md", "*/third-party.txt"])
            guard let inner = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first else { break }
            for (name, text) in Self.confinement { try Data(text.utf8).write(to: inner.appendingPathComponent(name)) }
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.program(package, in: inner).path)
            return inner
        case .lux:
            let version = release.id.drop { !$0.isNumber }
            #if os(macOS)
            let name = "lux_\(version)_Darwin_x86_64.tar.gz"
            #else
            let name = "lux_\(version)_Linux_x86_64.tar.gz"
            #endif
            let hash = try await hash(of: name, in: release.source!.appendingPathComponent("lux_\(version)_checksums.txt"))
            try await Self.unpack(download(release.source!.appendingPathComponent(name), hash: hash, for: package, to: staging), into: folder)
        case .ffmpeg:
            let hash = try await hash(of: release.source!.lastPathComponent, in: release.source!.appendingPathExtension("sha256"))
            try await Self.unpack(download(release.source!, hash: hash, for: package, to: staging), into: folder)
            #if os(macOS)
            if let team = sources.ffmpegTeam {
                let check = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/codesign"), [
                    "--verify", "--strict", "-R=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"", Self.program(package, in: folder).path])
                guard check.status == 0 else { throw XDMError(.missingTool, "Its signature is not valid. \(check.errors.suffix(200))") }
            }
            #endif
        case .ytdlp, .youget, .gallery:
            // yt-dlp's extras let it look like a browser and read YouTube's scripts.
            let name = package.rawValue + (package == .ytdlp ? "[default,curl-cffi]" : ""), whole = package == .ytdlp ? 20e6 : 2.5e6
            let progress = Locked((before: 0.0, now: 0.0))
            _ = try await pip(["install", "--only-binary", ":all:", "--no-compile", "--no-cache-dir", "--progress-bar", "raw", "--target", folder.path, "\(name)==\(release.id)"]) { [state] line in
                // Progress 262144 of 3201786
                let words = line.split(separator: " ")
                guard words.count == 4, words[0] == "Progress", let now = Double(words[1]) else { return }
                let share = progress.with { p -> Double in
                    if now < p.now { p.before += p.now }
                    p.now = now
                    return min(0.95, (p.before + p.now) / whole)
                }
                state.with { $0[package] = share }
            }
        }
        return folder
    }

    /// PhantomJS runs code from websites, and nobody has mended its holes for ten years. So it only gets to see what it needs:
    /// itself, the system and the files that yt-dlp hands over in the folder for temporary files.
    #if os(macOS)
    private static let confinement = ["phantomjs": """
        #!/bin/sh
        here=$(cd "$(dirname "$0")" && pwd -P)
        temp=$(cd "${TMPDIR:-/tmp}" && pwd -P)
        exec /usr/bin/sandbox-exec -D HERE="$here" -D TEMP="$temp" -f "$here/confined.sb" "$here/bin/phantomjs" "$@"

        """, "confined.sb": """
        (version 1)
        (allow default)
        (deny file-write*)
        (allow file-write* (subpath "/dev") (subpath (param "TEMP")))
        (deny file-read-data (subpath "/Users") (subpath "/Volumes"))
        (allow file-read-data (subpath (param "HERE")) (subpath (param "TEMP")))
        (deny process-exec*)
        (allow process-exec* (literal (string-append (param "HERE") "/bin/phantomjs")))

        """]
    #else
    private static let confinement = ["phantomjs": "#!/bin/sh\nOPENSSL_CONF=/dev/null exec \"$(dirname \"$0\")/bin/phantomjs\" \"$@\"\n"]
    #endif

    private func pip(_ arguments: [String], onLine: (@Sendable (String) throws -> Void)? = nil) async throws -> String {
        let answer = try await python(["-m", "pip", "--isolated", "--disable-pip-version-check", "--no-input", "--retries", "2", "--timeout", "20"] + arguments).run([], onLine: onLine)
        guard answer.status == 0 else {
            let problem = answer.errors.split(whereSeparator: \.isNewline).last { $0.hasPrefix("ERROR:") }.map { $0.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            throw XDMError(.missingTool, "pypi.org could not provide it" + (problem.map { ": \($0)" } ?? "."))
        }
        return answer.text
    }

    private func hash(of name: String, in list: URL) async throws -> String {
        let text: String
        do { text = String(decoding: try await HTTPFetcher(context: HTTPContext()).fetch(list, limit: 1 << 20, timeout: 30).data, as: UTF8.self) } catch { throw Self.explain(error) }
        guard let hash = Self.hash(of: name, in: text) else { throw XDMError(.missingTool, "The release could not be verified. Please try again later.") }
        return hash
    }

    /// Reads what `sha256sum` writes.
    static func hash(of name: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count == 2, fields[1].drop(while: { $0 == "*" }) == name else { continue }
            let hash = fields[0].lowercased()
            return hash.count == 64 && hash.allSatisfy(\.isHexDigit) ? hash : nil
        }
        return nil
    }

    private func download(_ link: URL, hash: String, for package: Package, to folder: URL) async throws -> URL {
        let file = folder.appendingPathComponent(link.lastPathComponent), download = HTTPDownload(url: link, context: HTTPContext(), part: file)
        let watch = Task { [state] in
            while !Task.isCancelled {
                let p = download.progress
                state.with { $0[package] = 0.9 * Double(p.received) / Double(max(p.total ?? 40_000_000, 1)) }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { watch.cancel() }
        do { _ = try await download.run() } catch { throw Self.explain(error) }
        guard try Crypto.sha256(ofFile: file) == hash else { throw XDMError(.missingTool, "The downloaded file does not match its published checksum.") }
        return file
    }

    private static func unpack(_ archive: URL, into folder: URL, without patterns: [String] = []) async throws {
        try Paths.ensurePrivateDirectory(folder)
        var (program, arguments) = ("/usr/bin/tar", ["-xf", archive.path, "-C", folder.path] + patterns.flatMap { ["--exclude", $0] })
        #if !os(macOS)
        if archive.pathExtension == "zip" { (program, arguments) = ("/usr/bin/env", ["unzip", "-q", archive.path, "-d", folder.path]) }
        #endif
        let result = try await Subprocess.run(URL(fileURLWithPath: program), arguments)
        guard result.status == 0 else { throw XDMError(.disk, "It could not be unpacked: \(result.errors.suffix(200))") }
        try? FileManager.default.removeItem(at: archive)
    }
}
