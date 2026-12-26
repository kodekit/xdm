import Foundation

/// Finds the helpers XDM relies on: FFmpeg and the JavaScript runner ship inside the app,
/// yt-dlp is installed on first use because it needs updating every few weeks.
public enum Tools {
    public static var ffmpeg: URL? { locate("ffmpeg", variable: "XDM_FFMPEG") }

    static func requireFFmpeg() throws -> URL {
        guard let ffmpeg else { throw XDMError(.missingTool, "FFmpeg is missing. Please reinstall XDM.") }
        return ffmpeg
    }

    /// The engine yt-dlp uses to solve YouTube's JavaScript challenges, as an argument for `--js-runtimes`.
    static var javaScript: String? {
        if let own = locate("xdm-js", variable: "XDM_JS", searchPath: false) { return "quickjs:" + own.path }
        for name in ["deno", "node"] { if let found = locate(name, variable: "") { return "\(name):\(found.path)" } }
        return nil
    }

    private static func locate(_ name: String, variable: String, searchPath: Bool = true) -> URL? {
        let environment = ProcessInfo.processInfo.environment, files = FileManager.default
        if let path = environment[variable], files.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        // Next to the running program: Contents/MacOS or Contents/Helpers in the app, the build folder otherwise.
        let here = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent()
        var candidates = [here?.appendingPathComponent(name), here?.deletingLastPathComponent().appendingPathComponent("Helpers/\(name)")].compactMap { $0 }
        if searchPath {
            let path = (environment["PATH"] ?? "/usr/bin:/bin") + ":/usr/local/bin"
            candidates += path.split(separator: ":").map { URL(fileURLWithPath: String($0)).appendingPathComponent(name) }
        }
        return candidates.first { files.isExecutableFile(atPath: $0.path) }
    }
}

/// Installs yt-dlp and keeps it current.
///
/// The official build is fetched over HTTPS and checked against the project's published SHA-256 sums. It is
/// unpacked beside the old version and only then put into use, so a failed update never breaks a working one.
public actor YTDLPInstaller {
    public static let shared = YTDLPInstaller()

    struct Installed: Codable, Equatable {
        var folder: String
        var hash: String
        var version: String
        var checked: Date
    }

    public enum Channel: String, Codable, CaseIterable, Sendable {
        case stable, nightly
        var releases: String {
            ProcessInfo.processInfo.environment["XDM_YTDLP_RELEASES"]
                ?? "https://github.com/yt-dlp/\(self == .stable ? "yt-dlp" : "yt-dlp-nightly-builds")/releases/latest/download"
        }
    }

    private static let asset = "yt-dlp_macos.zip", program = "yt-dlp_macos"
    private let home: URL
    private var running: Task<URL, Error>?
    private let state = Locked<Double?>(nil)

    init(home: URL = Paths.tools.appendingPathComponent("yt-dlp", isDirectory: true)) { self.home = home }

    /// 0...1 while an installation is under way.
    public nonisolated var progress: Double? { state.current }

    public nonisolated var version: String? { installed?.version }

    private nonisolated var record: URL { home.appendingPathComponent("installed.json") }
    private nonisolated var installed: Installed? {
        guard let data = try? Data(contentsOf: record), let found = try? JSONDecoder().decode(Installed.self, from: data),
              FileManager.default.isExecutableFile(atPath: executable(found).path) else { return nil }
        return found
    }
    private nonisolated func executable(_ i: Installed) -> URL { home.appendingPathComponent(i.folder).appendingPathComponent(Self.program) }

    /// The program to run, installing it first if necessary.
    public func executable(channel: Channel = .stable) async throws -> URL {
        if let path = ProcessInfo.processInfo.environment["XDM_YTDLP"] { return URL(fileURLWithPath: path) }
        if let installed { return executable(installed) }
        return try await install(channel, isUpdate: false)
    }

    /// Looks for a newer version, at most once a day unless forced. Returns true if one was installed.
    @discardableResult
    public func update(channel: Channel = .stable, force: Bool = false) async throws -> Bool {
        guard ProcessInfo.processInfo.environment["XDM_YTDLP"] == nil else { return false }
        let before = installed
        if !force, let before, Date().timeIntervalSince(before.checked) < 86_400 { return false }
        _ = try await install(channel, isUpdate: true)
        return installed?.hash != before?.hash
    }

    private func install(_ channel: Channel, isUpdate: Bool) async throws -> URL {
        let task = running ?? Task {
            defer { running = nil; state.with { $0 = nil } }
            let lock = try await lock()
            defer { close(lock) }
            if !isUpdate, let installed { return executable(installed) } // another process was faster
            return try await fetch(channel)
        }
        running = task
        return try await task.wait()
    }

    /// Gives an installation up and waits until nothing is left of it.
    func stop() async {
        running?.cancel()
        _ = await running?.result
    }

    /// The app and the command line share the folder. Only one of them may change it at a time.
    private func lock() async throws -> Int32 {
        try Paths.ensurePrivateDirectory(home)
        let file = open(home.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw XDMError(.disk, "yt-dlp could not be installed: \(String(cString: strerror(errno)))") }
        while flock(file, LOCK_EX | LOCK_NB) != 0, [EWOULDBLOCK, EINTR].contains(errno) { // some network disks have no locks
            do { try await Task.sleep(nanoseconds: 200_000_000) } catch { close(file); throw error }
        }
        return file
    }

    private func fetch(_ channel: Channel) async throws -> URL {
        removeOldVersions()
        let sums: Data
        do {
            sums = try await HTTPFetcher(context: HTTPContext()).fetch(URL(string: channel.releases + "/SHA2-256SUMS")!, limit: 1 << 20).data
        } catch is CancellationError { throw CancellationError() } catch {
            throw XDMError(.missingTool, "yt-dlp could not be downloaded, which videos from websites need. \(HTTPDownload.describe(error).message)")
        }
        guard let hash = Self.hash(of: Self.asset, in: String(decoding: sums, as: UTF8.self)) else {
            throw XDMError(.missingTool, "The yt-dlp release could not be verified. Please try again later.")
        }
        if var current = installed, current.hash == hash {
            current.checked = Date()
            try Paths.writePrivate(JSONEncoder().encode(current), to: record)
            return executable(current)
        }

        let folder = String(hash.prefix(16)), staging = home.appendingPathComponent("staging", isDirectory: true)
        try? FileManager.default.removeItem(at: staging)
        try Paths.ensurePrivateDirectory(staging)
        defer { try? FileManager.default.removeItem(at: staging) }

        let archive = staging.appendingPathComponent(Self.asset)
        let download = HTTPDownload(url: URL(string: channel.releases + "/" + Self.asset)!, context: HTTPContext(), part: archive)
        let watch = Task { [state] in
            while !Task.isCancelled {
                let p = download.progress
                state.with { $0 = Double(p.received) / Double(max(p.total ?? 60_000_000, 1)) }
                try await Task.sleep(nanoseconds: 200_000_000)
            }
        }
        defer { watch.cancel() }
        _ = try await download.run()
        guard try Crypto.sha256(ofFile: archive) == hash else {
            throw XDMError(.missingTool, "The downloaded yt-dlp does not match its published checksum, so it was not installed.")
        }

        let whole = staging.appendingPathComponent("whole", isDirectory: true)
        try await Self.unpack(archive, to: whole)
        var working: (folder: URL, version: String)?, problem = ""
        for candidate in [await Self.slim(whole, to: staging.appendingPathComponent("slim", isDirectory: true)), whole].compactMap({ $0 }) where working == nil {
            // Running it once proves that it works here before it replaces anything, and warms up the system's checks.
            let check = try await Subprocess.run(candidate.appendingPathComponent(Self.program), ["--ignore-config", "--version"])
            let version = check.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if check.status == 0, !version.isEmpty { working = (candidate, version) } else { problem = String(check.errors.suffix(200)) }
        }
        guard let (unpacked, version) = working else { throw XDMError(.missingTool, "The new yt-dlp does not run on this Mac. \(problem)") }
        let target = home.appendingPathComponent(folder, isDirectory: true)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: unpacked, to: target)
        let new = Installed(folder: folder, hash: hash, version: version, checked: Date())
        try Paths.writePrivate(JSONEncoder().encode(new), to: record)
        return executable(new)
    }

    static func hash(of asset: String, in sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count == 2, fields[1].drop(while: { $0 == "*" }) == asset else { continue }
            let hash = fields[0].lowercased()
            return hash.count == 64 && hash.allSatisfy(\.isHexDigit) ? hash : nil
        }
        return nil
    }

    private static func unpack(_ archive: URL, to folder: URL) async throws {
        #if os(macOS)
        try await check(Subprocess.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", archive.path, folder.path]))
        #else
        try await check(Subprocess.run(URL(fileURLWithPath: "/usr/bin/unzip"), ["-q", archive.path, "-d", folder.path]))
        #endif
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.appendingPathComponent(program).path)
    }

    /// The release carries its libraries for two kinds of processor. A copy with just the right ones takes half the
    /// space. The program itself stays as it is: its data hangs on the half that would be left out.
    private static func slim(_ whole: URL, to folder: URL) async -> URL? {
        #if os(macOS)
        #if arch(x86_64)
        let architecture = "x86_64"
        #else
        let architecture = "arm64"
        #endif
        let libraries = "_internal", ditto = URL(fileURLWithPath: "/usr/bin/ditto")
        for (options, item) in [(["--arch", architecture], libraries), ([], program)] {
            let result = try? await Subprocess.run(ditto, options + [whole.appendingPathComponent(item).path, folder.appendingPathComponent(item).path])
            if result?.status != 0 { return nil }
        }
        return folder
        #else
        return nil
        #endif
    }

    private static func check(_ result: Subprocess.Result) throws {
        guard result.status == 0 else { throw XDMError(.disk, "yt-dlp could not be unpacked: \(result.errors.suffix(200))") }
    }

    /// Older versions stay until the next check, because a download may still be running from them.
    private func removeOldVersions() {
        guard let current = installed?.folder else { return }
        for item in (try? FileManager.default.contentsOfDirectory(at: home, includingPropertiesForKeys: nil)) ?? []
        where ![current, record.lastPathComponent, "lock"].contains(item.lastPathComponent) { try? FileManager.default.removeItem(at: item) }
    }
}
