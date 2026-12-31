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
    /// Who is to look. XDM decides if nobody is named: it reads streams by itself and leaves pages to yt-dlp.
    public var tool: Tool?

    public init(url: URL, context: HTTPContext = HTTPContext(), page: URL? = nil, title: String? = nil, tool: Tool? = nil) {
        self.url = url
        self.context = context
        self.page = page
        self.title = title
        self.tool = tool
    }
}

extension Lookup {
    var leadsToStream: Bool { tool == nil && (isStream || Prober.isPlaylist(url)) }
}

public enum Found: Codable, Equatable, Sendable {
    case file(HTTPDownload.Info)
    case media(MediaInfo)
}

/// What a lookup learned. Kept on disk, readable only by the user, because it holds signed addresses.
struct Details: Codable {
    var info: MediaInfo
    var formats: [MediaFormat]
    var lookup: Lookup
    var created = Date()
    /// Who found it. Nil for the streams that XDM reads by itself.
    var tool: Tool?
    /// The sign-in that the site insisted on.
    var session: CookieJar?
    /// yt-dlp's own description lies next to this. It can download from that later.
    var hasNotes = false

    var picker: FormatPicker { FormatPicker(formats: formats, duration: info.duration) }

    /// How to ask for one of the formats.
    func context(for format: MediaFormat) -> HTTPContext {
        var context = format.headers.isEmpty ? lookup.context : HTTPContext(headers: format.headers)
        if let cookies = format.cookies { context.jar.add(ytdlp: cookies) } else if let session { context.jar = context.jar.merging(session) }
        return context
    }
}

/// Finds out what a link leads to: a plain file, a stream, or a page with videos.
public actor Prober {
    public struct Options: Sendable {
        public var preference = Preference.compatible
        /// Pass the browser's cookies on when a site asks for a sign-in.
        public var usesSession = true
        public var channel = Tool.Channel.stable
        /// The user's own options for each tool. Some decide whether a page can be read at all.
        public var arguments: [Tool: [String]] = [:]
        /// Nobody has asked for this yet, so it must not cost much: nothing is installed for it, and a sign-in is only
        /// used on sites that have needed it before.
        public var isAhead = false
        /// It is what the page in the browser is about, so a sign-in may be used for it like after a click.
        public var isOpened = false
        public init() {}
    }

    /// Cookies and headers change all the time without making it a different question.
    private struct Question: Hashable {
        let url: URL, tool: Tool?, index: Int?, whole: Bool, preference: Preference
        /// Streams have no title of their own; it comes from the page.
        let title: String?
        let arguments: [String]?
        init(_ l: Lookup, _ o: Options) {
            (url, index, whole, preference, title) = (l.url, l.playlistIndex, l.wholePlaylist, o.preference, l.leadsToStream ? l.title : nil)
            tool = l.leadsToStream ? nil : l.tool ?? .ytdlp
            arguments = tool.flatMap { o.arguments[$0] }
        }
    }

    private let folder: URL
    let toolbox: Toolbox
    private var recent: [Question: String] = [:]
    private var running: [Question: (task: Task<Details, Error>, isAhead: Bool)] = [:]
    /// Sites that turned out to need the browser session.
    private var privateSites: Set<String> = []

    public init(folder: URL = Paths.cache.appendingPathComponent("lookups", isDirectory: true), toolbox: Toolbox = .shared) {
        (self.folder, self.toolbox) = (folder, toolbox)
        // Addresses inside stop working after some hours, so old lookups are worthless.
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if modified < Date().addingTimeInterval(-86_400) { try? FileManager.default.removeItem(at: file) }
        }
    }

    public func look(_ lookup: Lookup, options: Options = Options()) async throws -> Found {
        if lookup.tool == nil, !Self.isMediaPage(lookup.url), !lookup.leadsToStream {
            if let file = try await Self.file(at: lookup) { return .file(file) }
        }
        return .media(try await media(lookup, options: options).info)
    }

    /// Like `look`, for links known to be media. Repeated questions within an hour are answered from memory.
    func media(_ lookup: Lookup, options: Options = Options(), fresh: Bool = false) async throws -> Details {
        let question = Question(lookup, options)
        if !fresh, let token = recent[question], let known = details(token), known.created > Date().addingTimeInterval(-3600) { return known }
        let before = running[question], task = before?.task ?? Task { [self] in
            defer { running[question] = nil }
            let details = lookup.leadsToStream ? try await stream(lookup, options) : try await page(lookup, options)
            try? Paths.writePrivate(JSONEncoder().encode(details), to: file(details.info.token))
            recent[question] = details.info.token
            return details
        }
        running[question] = (task, before?.isAhead ?? options.isAhead)
        do { return try await task.wait() } catch where before?.isAhead == true && !options.isAhead && !Task.isCancelled {
            // It may only have failed because nobody was waiting for it.
            return try await media(lookup, options: options, fresh: fresh)
        }
    }

    /// Ends all lookups, and with them the programs they started.
    func stop() async {
        running.values.forEach { $0.task.cancel() }
        await toolbox.stop()
    }

    func details(_ token: String) -> Details? {
        guard token.allSatisfy({ $0.isHexDigit || $0 == "-" }), let data = try? Data(contentsOf: file(token)) else { return nil }
        return try? JSONDecoder().decode(Details.self, from: data)
    }

    nonisolated func notes(_ token: String) -> URL { folder.appendingPathComponent(token + ".info.json") }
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
            return .init(url: lookup.url, filename: Filename.suggested(disposition: nil, url: lookup.url, mimeType: nil), resumable: false)
        } catch let error as URLError where error.code != .cancelled { throw HTTPDownload.describe(error) }
        let mime = response.contentType
        if mime == "text/html" || mime == "application/xhtml+xml" || mime?.contains("mpegurl") == true || mime == "application/dash+xml" || M3U8.looksLikePlaylist(head) { return nil }
        let total = response.statusCode == 206 ? response.contentRange?.total : response.length.flatMap { $0 > 0 ? $0 : nil }
        return .init(url: lookup.url, filename: Filename.suggested(disposition: response.header("Content-Disposition"), url: response.url ?? lookup.url, mimeType: mime),
                     mimeType: mime, total: total, resumable: response.statusCode == 206, etag: response.header("ETag"), lastModified: response.header("Last-Modified"))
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
        return Details(info: info, formats: formats, lookup: lookup)
    }

    // MARK: Pages

    private func page(_ lookup: Lookup, _ options: Options) async throws -> Details {
        guard ["http", "https"].contains(lookup.url.scheme?.lowercased() ?? "") else { throw XDMError(.unsupported, "Only web addresses can be downloaded.") }
        // Most things are public. A sign-in is only handed over once the site insists on it, or if the user wants that.
        let tool = lookup.tool ?? .ytdlp, site = lookup.url.host?.lowercased() ?? "", saved = SignIns.entry(for: lookup.url)
        let session = CookieJar(saved?.cookies ?? []).merging(options.usesSession || saved != nil ? lookup.context.jar : CookieJar())
        var isSignedIn = !session.isEmpty && (saved?.isAlways == true || privateSites.contains(site))
        if options.isAhead, !toolbox.has(tool) { throw XDMError(.missingTool, "\(tool.name) is not installed yet.") }
        while true {
            let errand = Errand(tool, from: toolbox, for: lookup, session: isSignedIn ? session : nil, options), token = UUID().uuidString
            do {
                try Paths.ensurePrivateDirectory(folder)
                let found = try await errand.read(notes: notes(token))
                if isSignedIn { privateSites.insert(site) }
                var details = Details(info: found.info, formats: found.formats, lookup: lookup, tool: tool, session: isSignedIn ? session : nil)
                details.info.token = token
                details.hasNotes = (try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: notes(token).path)) != nil
                if details.info.title.isEmpty { details.info.title = lookup.title ?? "Video" }
                if details.info.entries.isEmpty {
                    await fillIn(&details)
                    details.info.qualities = details.formats.contains { $0.number != nil } ? Quality.list(details.formats, isComplete: found.isComplete)
                        : FormatPicker(formats: details.formats, duration: details.info.duration, preference: options.preference).qualities()
                }
                return details
            } catch let error as XDMError where error.kind == .needsLogin && !session.isEmpty && !isSignedIn && (!options.isAhead || options.isOpened) {
                isSignedIn = true
            }
        }
    }

    /// `youtube.com` for `www.youtube.com`.
    static func site(_ url: URL) -> String {
        let host = url.host?.lowercased() ?? ""
        return ["www.", "m.", "mobile."].first(where: host.hasPrefix).map { String(host.dropFirst($0.count)) } ?? host
    }

    /// Asks the media servers for what the site did not say: sizes, and the resolution of files that are only called "HD".
    private func fillIn(_ details: inout Details) async {
        var formats = details.formats
        let isGallery = formats.contains { $0.number != nil }, now = Date().timeIntervalSince1970
        func isNameless(_ i: Int) -> Bool { !isGallery && formats[i].hasVideo && formats[i].height == nil }
        let unknown = formats.indices.filter { formats[$0].transport == .file && (formats[$0].size == nil || isNameless($0)) && (formats[$0].availableAt ?? 0) <= now }
        // Those without a resolution matter most; the best of the rest are the ones that end up in the menu.
        let chosen = isGallery ? Array(unknown.prefix(24)) : unknown.filter(isNameless).prefix(6) + unknown.filter { !isNameless($0) }.suffix(14)
        guard !chosen.isEmpty else { return }
        let answers = await withTaskGroup(of: (Int, MP4Header?, Int64?).self) { group in
            for i in chosen {
                let format = formats[i], context = details.context(for: format), needsHeader = isNameless(i)
                group.addTask {
                    let answer = try? await HTTPFetcher(context: context).fetch(format.url, range: 0..<(needsHeader ? 256 << 10 : 1), timeout: 4)
                    return (i, needsHeader ? answer.flatMap { MP4Header($0.data) } : nil, answer?.response.contentRange?.total)
                }
            }
            return await group.reduce(into: []) { $0.append($1) }
        }
        for (i, header, size) in answers {
            formats[i].size = size ?? formats[i].size
            guard let header else { continue }
            details.info.duration = details.info.duration ?? header.duration
            formats[i].width = header.width
            formats[i].height = header.height
            let codecs = header.codecs.map(Codec.init(tag:))
            formats[i].videoCodec = formats[i].videoCodec ?? codecs.first(where: \.isVideo)?.tag ?? "none"
            formats[i].audioCodec = codecs.first { !$0.isVideo && $0.family != .other }?.tag ?? "none"
            if let size, let length = details.info.duration, length > 0, formats[i].bitrate == nil { formats[i].bitrate = Double(size) / 125 / length }
        }
        details.formats = formats
    }
}

extension MediaFormat {
    init(hls id: String, _ url: URL, height: Int?) {
        (self.id, self.url, self.height) = (id, url, height)
        ext = "mp4"
        proto = "m3u8_native"
    }
}
