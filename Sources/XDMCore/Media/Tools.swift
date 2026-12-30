import Foundation

/// The programs that know how to read websites: one for videos and sound, one for pictures.
public enum Tool: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
    case ytdlp = "yt-dlp", gallery = "gallery-dl"

    /// Version 2 had two more tools. What they had begun goes to yt-dlp, so that a list with such downloads can still be read.
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer(), name = try container.decode(String.self)
        guard let tool = Tool(rawValue: name) ?? (Self.retired.contains(name) ? .ytdlp : nil) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown tool: \(name)")
        }
        self = tool
    }
    private static let retired: Set = ["lux", "you-get"]

    public var name: String { rawValue }

    public var summary: String {
        switch self {
        case .ytdlp: return "Videos and sound from more than a thousand sites"
        case .gallery: return "Pictures and whole galleries"
        }
    }

    public var home: URL {
        switch self {
        case .ytdlp: return URL(string: "https://github.com/yt-dlp/yt-dlp")!
        case .gallery: return URL(string: "https://codeberg.org/mikf/gallery-dl")!
        }
    }

    /// yt-dlp also publishes what is new every night.
    public enum Channel: String, Codable, CaseIterable, Sendable { case stable, nightly }
}

/// How to start a tool.
public struct Command: Sendable {
    public var program: URL
    /// What comes before the arguments meant for the tool.
    public var prefix: [String]
    public var environment: [String: String]

    init(_ program: URL, prefix: [String] = []) {
        (self.program, self.prefix) = (program, prefix)
        // The tools join and convert with the FFmpeg that is part of XDM.
        let path = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin:/usr/local/bin"
        environment = ["PATH": [Helpers.ffmpeg?.deletingLastPathComponent().path, path].compactMap { $0 }.joined(separator: ":")]
    }

    /// Lets the tool find `helper` before any other program of that name.
    mutating func add(folderOf helper: URL) { environment["PATH"] = helper.deletingLastPathComponent().path + ":" + (environment["PATH"] ?? "") }

    /// Lets the tool take over this process, with its terminal and everything. Only returns if that fails.
    public func replaceThisProcess(with arguments: [String]) {
        for (name, value) in environment { setenv(name, value, 1) }
        let argv = ([program.path] + prefix + arguments).map { strdup($0) } + [nil]
        execv(program.path, argv)
    }

    /// Splits a line of options the way a shell would.
    public static func split(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, escaped = false, started = false
        for ch in line {
            if escaped { // a line that goes on in the next one
                if !ch.isNewline { word.append(ch); started = true }
                escaped = false
                continue
            }
            if ch == "\\", quote != "'" { escaped = true; continue }
            if let q = quote { if ch == q { quote = nil } else { word.append(ch) }; continue }
            if ch == "\"" || ch == "'" { quote = ch; started = true; continue }
            if ch.isWhitespace {
                if started { words.append(word) }
                word = ""
                started = false
            } else { word.append(ch); started = true }
        }
        if started { words.append(word) }
        return words
    }

    /// - Parameter onLine: receives standard output line by line; the lines are then not collected.
    public func run(_ arguments: [String], in folder: URL? = nil, onLine: (@Sendable (String) throws -> Void)? = nil) async throws -> Subprocess.Result {
        try await Subprocess.run(program, prefix + arguments, environment: environment, in: folder, onLine: onLine)
    }

    /// Runs what the user typed. Everything the tool prints is passed on as it comes.
    public func run(_ arguments: [String], in folder: URL, onOutput: @escaping @Sendable (Data) -> Void) async throws -> Int32 {
        try await Subprocess.run(program, prefix + arguments, environment: environment, in: folder, onOutput: onOutput).status
    }
}

/// The small programs that ship inside the app.
public enum Helpers {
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

    static func locate(_ name: String, variable: String, searchPath: Bool = true) -> URL? {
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
