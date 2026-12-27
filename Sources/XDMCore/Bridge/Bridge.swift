import Foundation

/// Something the browser extension or the command line asks for.
///
/// There is deliberately no way to pass yt-dlp options, a folder or a program: whatever reaches a web
/// page's reach must not be able to run anything.
public struct BridgeRequest: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case hello, look, add, status, show }
    public var type: Kind
    public var id: Int?
    public var url: URL?
    /// Where redirects led the browser, to try if `url` no longer works.
    public var alternative: URL?
    /// The page the link was found on.
    public var page: URL?
    public var title: String?
    /// What the browser sent when it made the request itself.
    public var headers: [String: String]?
    public var cookies: [CookieRecord]?
    /// Height of the picture that was playing.
    public var height: Int?
    public var playlistIndex: Int?
    /// The browser knows this to be a stream's playlist.
    public var isStream: Bool?
    /// Who is to look. XDM decides if nobody is named.
    public var tool: Tool?
    /// The choice made from an earlier `look`, whose token goes with it.
    public var want: Want?
    public var token: String?
    public var name: String?
    /// Set when a download is taken over from the browser: the size it saw, or 0. The app then only
    /// agrees if it gets the same file.
    public var size: Int64?

    public init(_ type: Kind, id: Int? = nil, url: URL? = nil) {
        self.type = type
        self.id = id
        self.url = url
    }
}

public struct BridgeReply: Codable, Sendable {
    public struct Failure: Codable, Equatable, Sendable {
        public var kind: String
        public var message: String
    }
    public struct File: Codable, Equatable, Sendable {
        public var name: String
        public var bytes: Int64?
        public var resumable: Bool
    }
    public struct Status: Codable, Equatable, Sendable {
        public struct Row: Codable, Equatable, Sendable {
            public var id: UUID
            public var name: String
            public var state: Item.State
            public var fraction: Double?
            public var speed: Double?
            public var error: String?
        }
        public var active: Int
        public var waiting: Int
        public var speed: Double
        public var recent: [Row]
    }

    public var id: Int?
    public var ok = true
    public var error: Failure?
    public var version: String?
    public var media: MediaInfo?
    public var file: File?
    public var item: UUID?
    /// The download was here already, unfinished, and goes on where it stopped.
    public var isResumed: Bool?
    public var status: Status?

    public init(id: Int? = nil) { self.id = id }

    public static func failure(_ error: Error, id: Int?) -> BridgeReply {
        var reply = BridgeReply(id: id)
        let error = HTTPDownload.describe(error)
        reply.ok = false
        reply.error = Failure(kind: error.kind.rawValue, message: error.message)
        return reply
    }
}

public enum Version {
    public static let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
}

extension DownloadManager {
    /// Carries out a request. `show` is left to whoever has a window to show.
    public nonisolated func answer(_ request: BridgeRequest) async -> BridgeReply {
        var reply = BridgeReply(id: request.id)
        do {
            switch request.type {
            case .hello: reply.version = Version.current
            case .look:
                switch try await prober.look(try request.lookup(), options: await settings.probing(request.tool)) {
                case .file(let info): reply.file = .init(name: info.filename, bytes: info.total, resumable: info.resumable)
                case .media(var info):
                    info.entries = Array(info.entries.prefix(500)) // Chrome accepts at most a megabyte
                    reply.media = info
                }
            case .add:
                let (item, info) = try await item(for: request)
                (reply.item, reply.isResumed) = await take(item, info)
            case .status: reply.status = Self.status(of: snapshot)
            case .show: break
            }
        } catch { return .failure(error, id: request.id) }
        return reply
    }

    private nonisolated func item(for request: BridgeRequest) async throws -> (Item, HTTPDownload.Info?) {
        var lookup = try request.lookup(), source = Item.Source.link(Want()), info: HTTPDownload.Info?
        let folder = await settings.folder
        if let size = request.size {
            guard let match = await sameFile(lookup, alternative: request.alternative, size: size) else {
                throw XDMError(.unsupported, "The server does not hand out this file a second time.")
            }
            (lookup.url, info, source) = (match.url, match, .file)
        } else if let want = request.want {
            source = .media(want)
        }
        var item = Item(url: lookup.url, source: source, title: request.name ?? request.title, folder: folder, context: lookup.context)
        item.name = request.name.map { Filename.sanitize($0) }
        item.page = lookup.page
        item.playlistIndex = lookup.playlistIndex
        item.isStream = request.isStream
        item.token = request.token
        item.tool = request.tool
        return (item, info)
    }

    /// Links that work only once, need a form to be sent or lead to a sign-in page stay with the browser.
    private nonisolated func sameFile(_ lookup: Lookup, alternative: URL?, size: Int64) async -> HTTPDownload.Info? {
        for url in [lookup.url] + (alternative.map { $0 == lookup.url ? [] : [$0] } ?? []) {
            var lookup = lookup
            lookup.url = url
            guard let info = try? await Prober.file(at: lookup) else { continue }
            if size <= 0 || info.total == nil || info.total == size { return info }
        }
        return nil
    }

    static func status(of snapshot: Snapshot) -> BridgeReply.Status {
        let rows = snapshot.items.prefix(200).filter { $0.state.isActive || $0.state == .queued } + snapshot.items.filter { !$0.state.isActive && $0.state != .queued }.prefix(3)
        return .init(active: snapshot.items.filter(\.state.isActive).count, waiting: snapshot.items.filter { $0.state == .queued }.count, speed: snapshot.speed,
                     recent: rows.prefix(6).map { item in
                         let activity = snapshot.activities[item.id]
                         return .init(id: item.id, name: item.displayName, state: item.state, fraction: activity?.fraction, speed: activity?.speed, error: item.error)
                     })
    }
}

extension BridgeRequest {
    func lookup() throws -> Lookup {
        guard let url, let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) || Prober.isInlinePlaylist(url) else {
            throw XDMError(.unsupported, "Only web addresses can be downloaded.")
        }
        var context = HTTPContext(headers: headers ?? [:], jar: CookieJar(cookies ?? []))
        context.host = url.host?.lowercased()
        if let sent = headers?.first(where: { $0.key.lowercased() == "cookie" })?.value { context.jar.add(header: sent, for: url) }
        var lookup = Lookup(url: url, context: context, page: page, title: title)
        lookup.height = height
        lookup.playlistIndex = playlistIndex
        lookup.isStream = isStream ?? false
        lookup.tool = tool
        return lookup
    }
}
