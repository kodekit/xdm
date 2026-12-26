import Foundation

/// A link to look at, with whatever the browser knew about it.
public struct Lookup: Codable, Equatable, Sendable {
    public var url: URL
    public var context: HTTPContext
    /// The page the link was found on.
    public var page: URL?
    public var title: String?
    /// The size of the picture that was playing, for streams that do not say.
    public var height: Int?
    public var playlistIndex: Int?
    public var wholePlaylist = false
    /// The browser saw a stream's playlist come from here, whatever the address looks like.
    public var isStream = false

    public init(url: URL, context: HTTPContext = HTTPContext(), page: URL? = nil, title: String? = nil) {
        self.url = url
        self.context = context
        self.page = page
        self.title = title
    }
}

extension Lookup {
    var leadsToStream: Bool { isStream || Prober.isPlaylist(url) }
}

public enum Found: Equatable, Sendable {
    case file(HTTPDownload.Info)
    case media(MediaInfo)
}

/// What a lookup learned. Kept on disk, readable only by the user, because it holds signed addresses.
struct Details: Codable {
    var info: MediaInfo
    var formats: [MediaFormat]
    var lookup: Lookup
    var created: Date
    var usedSession = false
    /// yt-dlp's own description, which it can download from.
    var raw: String?

    var picker: FormatPicker { FormatPicker(formats: formats, duration: info.duration) }
}

/// Finds out what a link leads to: a plain file, a stream, or a page with videos.
public actor Prober {
    public struct Options: Sendable {
        public var preference = Preference.compatible
        /// Pass the browser's cookies on when a site asks for a sign-in.
        public var usesSession = true
        public var channel = YTDLPInstaller.Channel.stable
        /// The user's own yt-dlp options. Some decide whether a page can be read at all.
        public var arguments: [String] = []
        public init() {}
    }

    /// Cookies and headers change all the time without making it a different question.
    private struct Question: Hashable {
        let url: URL, index: Int?, whole: Bool, preference: Preference
        /// Streams have no title of their own; it comes from the page.
        let title: String?
        let arguments: [String]
        init(_ l: Lookup, _ o: Options) {
            (url, index, whole, preference, title, arguments) = (l.url, l.playlistIndex, l.wholePlaylist, o.preference, l.leadsToStream ? l.title : nil, o.arguments)
        }
    }

    private let folder: URL
    private var recent: [Question: String] = [:]
    private var running: [Question: Task<Details, Error>] = [:]
    /// Sites that turned out to need the browser session.
    private var privateSites: Set<String> = []

    public init(folder: URL = Paths.cache.appendingPathComponent("lookups", isDirectory: true)) {
        self.folder = folder
        // Addresses inside stop working after some hours, so old lookups are worthless.
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < Date().addingTimeInterval(-86_400) { try? FileManager.default.removeItem(at: file) }
        }
    }

    public func look(_ lookup: Lookup, options: Options = Options()) async throws -> Found {
        if !Self.isMediaPage(lookup.url), !lookup.leadsToStream {
            if let file = try await Self.file(at: lookup) { return .file(file) }
        }
        return .media(try await media(lookup, options: options).info)
    }

    /// Like `look`, for links known to be media. Repeated questions within a few minutes are answered from memory.
    func media(_ lookup: Lookup, options: Options = Options(), fresh: Bool = false) async throws -> Details {
        let question = Question(lookup, options)
        if !fresh, let token = recent[question], let known = details(token), known.created > Date().addingTimeInterval(-600) { return known }
        if let running = running[question] { return try await running.value }
        let task = Task { [self] in
            lookup.leadsToStream ? try await stream(lookup, options) : try await page(lookup, options)
        }
        running[question] = task
        defer { running[question] = nil }
        let details = try await task.value
        try? Paths.writePrivate(JSONEncoder().encode(details), to: file(details.info.token))
        recent[question] = details.info.token
        return details
    }

    func details(_ token: String) -> Details? {
        guard token.allSatisfy({ $0.isHexDigit || $0 == "-" }), let data = try? Data(contentsOf: file(token)) else { return nil }
        return try? JSONDecoder().decode(Details.self, from: data)
    }

    nonisolated func rawFile(_ details: Details) -> URL? { details.raw.map { folder.appendingPathComponent($0) } }
    private nonisolated func file(_ token: String) -> URL { folder.appendingPathComponent(token + ".json") }

    // MARK: Files

    static func isPlaylist(_ url: URL) -> Bool { ["m3u8", "m3u"].contains(url.pathExtension.lowercased()) || isInlinePlaylist(url) }

    /// Some players put a playlist together in the page, so it has no address at all. The extension sends it as a `data:` link.
    static func isInlinePlaylist(_ url: URL) -> Bool { url.scheme?.lowercased() == "data" && url.absoluteString.prefix(60).lowercased().contains("mpegurl") }

    /// Sites where the address of a page never is the file itself, so asking the server first would be a waste.
    static func isMediaPage(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return ["youtube.com", "youtu.be", "instagram.com", "facebook.com", "fb.watch", "tiktok.com", "vimeo.com", "twitter.com", "x.com",
                "dailymotion.com", "twitch.tv", "reddit.com", "soundcloud.com"].contains { host == $0 || host.hasSuffix("." + $0) }
    }

    /// Asks the server what `lookup` is. Nil if it is a web page or a stream.
    static func file(at lookup: Lookup) async throws -> HTTPDownload.Info? {
        let fetcher = HTTPFetcher(context: lookup.context)
        let response: HTTPURLResponse, head: Data
        do {
            (head, response) = try await fetcher.fetch(lookup.url, range: 0..<1024, timeout: 20)
        } catch let error as HTTPStatusError {
            guard [400, 405, 416, 501].contains(error.status) else {
                // A page may still be readable to yt-dlp, which knows how to look like a browser.
                if [401, 403, 429, 503].contains(error.status), Category(filename: lookup.url.lastPathComponent) == .other { return nil }
                throw HTTPDownload.describe(error)
            }
            return .init(url: lookup.url, filename: Filename.suggested(disposition: nil, url: lookup.url, mimeType: nil), mimeType: nil, total: nil, resumable: false)
        } catch let error as URLError where error.code != .cancelled { throw HTTPDownload.describe(error) }
        let mime = response.mimeType?.lowercased()
        if mime == "text/html" || mime == "application/xhtml+xml" || mime?.contains("mpegurl") == true || mime == "application/dash+xml" || M3U8.looksLikePlaylist(head) { return nil }
        let total = response.statusCode == 206 ? response.contentRange?.total : response.expectedContentLength > 0 ? response.expectedContentLength : nil
        return .init(url: lookup.url, filename: Filename.suggested(disposition: response.header("Content-Disposition"), url: response.url ?? lookup.url, mimeType: mime),
                     mimeType: mime, total: total, resumable: response.statusCode == 206)
    }

    // MARK: HLS

    private func stream(_ lookup: Lookup, _ options: Options) async throws -> Details {
        let fetcher = HTTPFetcher(context: lookup.context), site = Self.site(lookup.page ?? lookup.url)
        var formats: [MediaFormat] = [], media: M3U8.Media?
        switch try await StreamDownload.fetchPlaylist(lookup.url, with: fetcher) {
        case .media(let only):
            media = only
            formats = [MediaFormat(hls: "stream", lookup.url, height: lookup.height)]
        case .master(let master):
            guard !master.usesDRM else { throw StreamDownload.drmError }
            for (n, v) in master.variants.enumerated() {
                let sound = master.audio(for: v), codecs = v.codecs.map(Codec.init(tag:))
                var f = MediaFormat(hls: "v\(n)", v.url, height: v.height)
                f.width = v.width
                f.fps = v.frameRate
                f.bitrate = Double(v.averageBandwidth ?? v.bandwidth) / 1000
                f.isHDR = v.isHDR
                f.videoCodec = v.hasVideo ? codecs.first(where: \.isVideo)?.tag : "none"
                f.audioCodec = sound != nil && v.hasVideo ? "none" : codecs.first { !$0.isVideo }?.tag ?? (codecs.isEmpty ? nil : "none")
                // Lists that only name the video codec still carry sound, unless they say where else it is.
                if f.audioCodec == "none", sound == nil { f.audioCodec = nil }
                f.order = v.bandwidth
                formats.append(f)
            }
            for (n, r) in master.renditions.enumerated() where r.type == "AUDIO" {
                guard let url = r.url else { continue }
                var f = MediaFormat(hls: "a\(n)", url, height: nil)
                let group = master.variants.first { $0.audioGroup == r.group }
                (f.videoCodec, f.audioCodec) = ("none", group?.codecs.map(Codec.init(tag:)).first { !$0.isVideo }?.tag ?? "mp4a")
                f.language = r.language
                f.languagePreference = r.isDefault ? 10 : -1
                f.estimatedSize = 0 // a variant's bandwidth already includes its sound
                formats.append(f)
            }
            guard let sample = formats.first(where: \.hasVideo) ?? formats.first else { throw XDMError(.invalid, "The stream has no playable version.") }
            if case .media(let one)? = try? await StreamDownload.fetchPlaylist(sample.url, with: fetcher) { media = one }
        }
        if media?.protection == .drm { throw StreamDownload.drmError }
        let length = media.flatMap { $0.isComplete ? $0.duration : nil }
        let name = Self.isInlinePlaylist(lookup.url) ? "Video" : lookup.url.deletingPathExtension().lastPathComponent
        var info = MediaInfo(token: UUID().uuidString, url: lookup.url, title: lookup.title ?? name, site: site, duration: length)
        info.isLive = media.map { !$0.isComplete } ?? false
        info.qualities = FormatPicker(formats: formats, duration: length, preference: options.preference).qualities()
        return Details(info: info, formats: formats, lookup: lookup, created: Date())
    }

    // MARK: Pages

    private func page(_ lookup: Lookup, _ options: Options) async throws -> Details {
        guard ["http", "https"].contains(lookup.url.scheme?.lowercased() ?? "") else { throw XDMError(.unsupported, "Only web addresses can be downloaded.") }
        let program = try await YTDLPInstaller.shared.executable(channel: options.channel)
        var tool = YTDLP(program: program)
        if lookup.page != nil, lookup.page != lookup.url { tool.referer = lookup.context.headers.first { $0.key.lowercased() == "referer" }?.value }
        tool.userAgent = lookup.context.headers.first { $0.key.lowercased() == "user-agent" }?.value

        // Most videos are public. The browser session is only handed over once the site insists on it.
        let site = lookup.url.host?.lowercased() ?? "", hasSession = options.usesSession && !lookup.context.jar.isEmpty
        var usesSession = hasSession && privateSites.contains(site)
        while true {
            tool.cookies = usesSession ? lookup.context.jar : nil
            do {
                let json = try await tool.describe(lookup.url, playlistIndex: lookup.playlistIndex, wholePlaylist: lookup.wholePlaylist, extra: options.arguments)
                if usesSession { privateSites.insert(site) }
                return try await read(json, lookup, options, usesSession)
            } catch let error as XDMError where error.kind == .needsLogin && hasSession && !usesSession {
                usesSession = true
            }
        }
    }

    private func read(_ json: [String: Any], _ lookup: Lookup, _ options: Options, _ usedSession: Bool) async throws -> Details {
        var json = json, entries: [MediaInfo.Entry] = []
        if json["_type"] as? String == "playlist" {
            let list = (json["entries"] as? [[String: Any]?] ?? []).compactMap { $0 }
            guard let first = list.first else { throw XDMError(.unsupported, "No downloadable video was found on this page.") }
            if list.count == 1 || lookup.playlistIndex != nil {
                guard first["formats"] != nil else {
                    guard let next = (first["url"] as? String).flatMap(URL.init(string:)), next != lookup.url else { throw XDMError(.unsupported, "No downloadable video was found on this page.") }
                    var inner = lookup
                    inner.url = next
                    inner.playlistIndex = nil
                    return try await page(inner, options)
                }
                json = first
            } else {
                entries = list.enumerated().compactMap { Self.entry($1, index: $0 + 1, of: lookup.url) }
            }
        }

        let page = (json["webpage_url"] as? String).flatMap(URL.init(string:)) ?? lookup.url
        var info = MediaInfo(token: UUID().uuidString, url: page, title: Self.title(json) ?? lookup.title ?? "Video",
                             site: Self.site(page), uploader: (json["uploader"] ?? json["channel"]) as? String,
                             duration: (json["duration"] as? NSNumber)?.doubleValue, thumbnail: (json["thumbnail"] as? String).flatMap(URL.init(string:)))
        info.isLive = json["is_live"] as? Bool ?? false
        info.entries = entries
        var details = Details(info: info, formats: [], lookup: lookup, created: Date(), usedSession: usedSession)
        guard entries.isEmpty else { return details }

        let all = json["formats"] as? [[String: Any]] ?? (json["url"] != nil ? [json] : [])
        let open = all.filter { !($0["has_drm"] as? Bool ?? false) }
        if open.isEmpty, !all.isEmpty { throw StreamDownload.drmError }
        var formats = open.enumerated().compactMap { MediaFormat($1, order: $0) }
            .filter { $0.proto != "mhtml" && !($0.videoCodec == "none" && $0.audioCodec == "none") }
        guard !formats.isEmpty else { throw XDMError(.unsupported, "No downloadable video was found on this page.") }

        await Self.fillIn(&formats, duration: &details.info.duration)
        details.formats = formats
        details.info.qualities = FormatPicker(formats: formats, duration: details.info.duration, preference: options.preference).qualities()
        if let raw = try? JSONSerialization.data(withJSONObject: json) {
            details.raw = info.token + ".info.json"
            try Paths.writePrivate(raw, to: folder.appendingPathComponent(details.raw!))
        }
        return details
    }

    private static func entry(_ j: [String: Any], index: Int, of page: URL) -> MediaInfo.Entry? {
        // Entries with formats are part of one post; the others are links to videos of their own.
        let own = j["formats"] == nil ? ((j["url"] ?? j["webpage_url"]) as? String).flatMap(URL.init(string:)) : nil
        let picture = (j["thumbnail"] as? String) ?? (j["thumbnails"] as? [[String: Any]])?.last?["url"] as? String
        return MediaInfo.Entry(title: title(j) ?? "Video \(index)", url: own ?? page, index: own == nil ? index : nil,
                               duration: (j["duration"] as? NSNumber)?.doubleValue, thumbnail: picture.flatMap(URL.init(string:)))
    }

    /// `youtube.com` for `www.youtube.com`.
    static func site(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return ["www.", "m.", "mobile."].first(where: host.hasPrefix).map { String(host.dropFirst($0.count)) } ?? host
    }

    static func title(_ j: [String: Any]) -> String? {
        guard var title = (j["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        // Facebook puts its counters in front of the title.
        title = title.replacingOccurrences(of: #"^[\d.,]+[KMB]? (views|plays|reactions)( · [\d.,]+[KMB]? \w+)* \| "#, with: "", options: .regularExpression)
        // Instagram has no titles; the first line of the caption says more than "Video by someone".
        if title.range(of: #"^(Video|Post|Reel|Story) by \S+$"#, options: .regularExpression) != nil,
           let caption = (j["description"] as? String)?.split(whereSeparator: \.isNewline).first.map(String.init), !caption.isEmpty {
            let who = title.components(separatedBy: " by ").last ?? ""
            title = "\(who) - \(caption.count > 80 ? caption.prefix(80).trimmingCharacters(in: .whitespaces) + "…" : caption)"
        }
        return title.count > 150 ? title.prefix(150).trimmingCharacters(in: .whitespaces) + "…" : title
    }

    /// Asks the media servers for what the site did not say: sizes, and the resolution of files that are only called "HD".
    private static func fillIn(_ formats: inout [MediaFormat], duration: inout Double?) async {
        let unknown = formats.indices.filter { formats[$0].transport == .file && formats[$0].size == nil && (formats[$0].availableAt ?? 0) <= Date().timeIntervalSince1970 }
        // Those without a resolution matter most; the best of the rest are the ones that end up in the menu.
        let chosen = unknown.filter { formats[$0].hasVideo && formats[$0].height == nil }.prefix(6) + unknown.filter { formats[$0].height != nil || !formats[$0].hasVideo }.suffix(14)
        guard !chosen.isEmpty else { return }
        let answers = await withTaskGroup(of: (Int, MP4Header?, Int64?).self) { group in
            for i in chosen {
                let format = formats[i]
                group.addTask {
                    var context = HTTPContext(headers: format.headers)
                    if let cookies = format.cookies { context.jar.add(ytdlp: cookies) }
                    let needsHeader = format.hasVideo && format.height == nil
                    let answer = try? await HTTPFetcher(context: context).fetch(format.url, range: 0..<(needsHeader ? 256 << 10 : 1), timeout: 4)
                    return (i, needsHeader ? answer.flatMap { MP4Header($0.data) } : nil, answer?.response.contentRange?.total)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        for (i, header, size) in answers {
            formats[i].size = size
            guard let header else { continue }
            duration = duration ?? header.duration
            formats[i].width = header.width
            formats[i].height = header.height
            let codecs = header.codecs.map(Codec.init(tag:))
            formats[i].videoCodec = formats[i].videoCodec ?? codecs.first(where: \.isVideo)?.tag ?? "none"
            formats[i].audioCodec = codecs.first { !$0.isVideo && $0.family != .other }?.tag ?? "none"
            if let size, let length = duration, length > 0, formats[i].bitrate == nil { formats[i].bitrate = Double(size) / 125 / length }
        }
    }
}

extension MediaFormat {
    init(hls id: String, _ url: URL, height: Int?) {
        (self.id, self.url, self.height) = (id, url, height)
        ext = "mp4"
        proto = "m3u8_native"
    }
}
