import Foundation

/// One entry in the download list.
public struct Item: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case queued, looking, downloading, finishing, paused, completed, failed
        public var isActive: Bool { [.looking, .downloading, .finishing].contains(self) }
        public var isUnfinished: Bool { self != .completed }
    }

    public enum Source: Codable, Equatable, Sendable {
        /// The address is the file.
        case file
        /// The address is a page or stream to choose a quality from.
        case media(Want)
        /// Not known yet. Becomes one of the others once the download starts.
        case link(Want)
        /// The address is a file on this Mac, to be turned into another kind.
        case conversion(Conversion)
    }

    public let id: UUID
    public var url: URL
    public var source: Source
    public var title: String
    public var folder: URL
    /// A name chosen by the user or the browser. The server's suggestion is used otherwise.
    public var name: String?
    public var page: URL?
    public var playlistIndex: Int?
    public var quality: Quality?
    public var thumbnail: URL?
    /// Who reads the page. XDM decides if nobody is named.
    public var tool: Tool?
    /// Options passed on to the tool, which then does the whole download itself.
    public var options: String?

    public var state = State.queued
    public var error: String?
    public var errorKind: XDMError.Kind?
    /// Something worth knowing about a finished download.
    public var note: String?
    public var received: Int64 = 0
    public var total: Int64?
    public var isLive = false
    /// Whether the server lets a file be continued after a pause. Nil until it has said so.
    public var resumable: Bool?
    /// The finished file.
    public var file: URL?
    public var added = Date()
    public var finished: Date?
    /// Nil is the main one.
    public var queue: UUID?
    /// Set by the user. Otherwise the name of the file decides.
    public var kind: Category?
    /// When it was moved to the front of its queue.
    var preferred: Date?

    /// See `Lookup.isStream`.
    var isStream: Bool?
    /// How many lists had to be opened to get to this one. Keeps a page that lists itself from expanding forever.
    var depth: Int?
    /// When the user went to fetch a new link in the browser. The next download from that page then continues this one.
    var awaitsLink: Date?
    /// Request headers and cookies. Wiped as soon as the download is done.
    var context: HTTPContext
    var token: String?
    /// Where the parts are, if the user has chosen another disk since they were begun.
    var parts: URL?

    private enum CodingKeys: String, CodingKey {
        case id, url, source, title, folder, name, page, playlistIndex, quality, thumbnail, tool, options = "ytdlpOptions"
        case state, error, errorKind, note, received, total, isLive, resumable, file, added, finished, queue, kind, preferred, isStream, depth, awaitsLink, context, token, parts
    }

    public init(url: URL, source: Source = .file, title: String? = nil, folder: URL, context: HTTPContext = HTTPContext()) {
        id = UUID()
        self.url = url
        self.source = source
        self.title = title ?? (source == .file ? Filename.suggested(disposition: nil, url: url, mimeType: nil) : Self.placeholder(for: url))
        self.folder = folder
        self.context = context
    }

    /// One of the qualities that `media`, found at `link`, offers.
    public init(_ media: MediaInfo, at link: URL, _ want: Want, folder: URL) {
        self.init(url: link, source: .media(want), title: media.title, folder: folder)
        token = media.token
        thumbnail = media.thumbnail
        isLive = media.isLive
    }

    /// Another kind of file made from a finished one, which stays as it is.
    public init(converting file: URL, to format: Conversion, page: URL? = nil) {
        self.init(url: file, source: .conversion(format), title: Filename.sanitize(file.deletingPathExtension().lastPathComponent) + "." + format.ext, folder: file.deletingLastPathComponent())
        self.page = page
    }

    /// Stands in for the title of a page until it is known.
    static func placeholder(for url: URL) -> String { "\(url.host ?? "")\(url.path)" }

    public var category: Category {
        if let kind { return kind }
        if case .media(let want) = source, want.kind == .all || file == nil { return want.kind == .video ? .video : [.file, .all].contains(want.kind) ? .pictures : .music }
        if let file { return Category(filename: file.lastPathComponent) }
        return Category(filename: name ?? title)
    }

    public var displayName: String { file?.lastPathComponent ?? name ?? title }

    /// The page to go to for more about it.
    public var site: URL? {
        let link = page ?? url
        return ["http", "https"].contains(link.scheme?.lowercased() ?? "") ? link : nil
    }

    /// Pictures are not converted, nor are folders full of them.
    public var isConvertible: Bool { state == .completed && file.map { [.video, .music].contains(Category(filename: $0.lastPathComponent)) && !Errand.isFolder($0) } == true }
}

/// What a running download is doing right now. Not saved.
public struct Activity: Codable, Equatable, Sendable {
    /// A stretch of the whole, with bounds between 0 and 1.
    public struct Segment: Codable, Equatable, Sendable {
        public var start: Double, filled: Double, end: Double
        public var isActive: Bool
        public init(start: Double, filled: Double, end: Double, isActive: Bool) {
            (self.start, self.filled, self.end, self.isActive) = (start, filled, end, isActive)
        }
    }
    public var received: Int64 = 0
    public var total: Int64?
    public var isEstimate = false
    /// 0...1, or nil if the end is not known.
    public var fraction: Double?
    public var segments: [Segment] = []
    public var connections = 0
    /// Bytes per second.
    public var speed: Double = 0
    public var secondsLeft: Double?
    /// Progress of joining or converting, 0...1.
    public var finishing: Double?
    /// Playing time recorded so far from a live stream.
    public var recorded: Double?
    /// How many files of a gallery are done.
    public var files: Int?
}

public struct Settings: Codable, Equatable, Sendable {
    public var folder = Paths.defaultDownloads
    public var connections = 8
    public var maximumActive = 4
    /// Bytes per second for everything together; 0 is unlimited.
    public var speedLimit: Int64 = 0
    public var preference = Preference.compatible
    public var usesBrowserSession = true
    public var ytdlpChannel = Tool.Channel.stable
    public var updatesTools = true
    /// Applied whenever the tool is used, which then does the whole download itself.
    public var options: [Tool: String] = [:]
    public var showsNotifications = true
    /// The main one is always the first.
    public var queues = [DownloadQueue.main]

    public init() {}

    /// Missing keys keep their defaults, so settings from an older version still load.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) { if let v = try? c.decodeIfPresent(T.self, forKey: key) { value = v } }
        read(.folder, &folder)
        read(.connections, &connections)
        read(.maximumActive, &maximumActive)
        read(.speedLimit, &speedLimit)
        read(.preference, &preference)
        read(.usesBrowserSession, &usesBrowserSession)
        read(.ytdlpChannel, &ytdlpChannel)
        read(.updatesTools, &updatesTools)
        // By name, because version 2 had tools that are gone.
        for (name, line) in (try? c.decodeIfPresent([String: String].self, forKey: .options)) ?? [:] { if let tool = Tool(rawValue: name) { options[tool] = line } }
        read(.showsNotifications, &showsNotifications)
        read(.queues, &queues)
        if queues.first?.id != DownloadQueue.main.id { queues = [.main] + queues.filter { $0.id != DownloadQueue.main.id } }
        // Up to 1.0 there was only yt-dlp.
        if let old = try? decoder.container(keyedBy: Before.self) {
            updatesTools = (try? old.decode(Bool.self, forKey: .updatesYTDLP)) ?? updatesTools
            if let line = try? old.decode(String.self, forKey: .ytdlpOptions), !line.isEmpty { options[.ytdlp] = line }
        }
        connections = max(1, min(32, connections))
        maximumActive = max(1, min(20, maximumActive))
        speedLimit = max(0, speedLimit)
    }

    private enum Before: String, CodingKey { case updatesYTDLP, ytdlpOptions }

    public static func load() -> Settings {
        (try? Data(contentsOf: Paths.settings)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } ?? Settings()
    }

    public func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try Paths.writePrivate(encoder.encode(self), to: Paths.settings)
    }

    /// How to look something up with `tool`.
    /// - Parameter line: options for this one time.
    func probing(_ tool: Tool? = nil, _ line: String = "") -> Prober.Options {
        var o = Prober.Options()
        (o.preference, o.usesSession, o.channel, o.arguments) = (preference, usesBrowserSession, ytdlpChannel, options.mapValues(Command.split))
        o.arguments[tool ?? .ytdlp, default: []] += Command.split(line)
        o.arguments = o.arguments.filter { !$0.value.isEmpty }
        return o
    }
}
