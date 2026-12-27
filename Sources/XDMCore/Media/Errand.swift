import Foundation

/// One tool, sent to read or download one page.
struct Errand: Sendable {
    let tool: Tool
    let toolbox: Toolbox
    let channel: Tool.Channel
    var url: URL
    /// The page the address was found on, if it is another one.
    var referer: String?
    var userAgent: String?
    /// The sign-in to use.
    var session: CookieJar?
    /// The user's own options.
    var options: [String] = []
    var playlistIndex: Int?
    var wholePlaylist = false
    /// See `Prober.Options`.
    var isAhead = false

    init(_ tool: Tool, from toolbox: Toolbox, for lookup: Lookup, session: CookieJar?, _ settings: Prober.Options) {
        (self.tool, self.toolbox, channel, self.session, options) = (tool, toolbox, settings.channel, session, settings.arguments[tool] ?? [])
        (url, playlistIndex, wholePlaylist, isAhead) = (lookup.url, lookup.playlistIndex, lookup.wholePlaylist, settings.isAhead)
        userAgent = lookup.context.headers.first { $0.key.lowercased() == "user-agent" }?.value
        // Some sites only accept a session from the browser it was started in.
        if session != nil, userAgent == nil { userAgent = SignIns.entry(for: url)?.userAgent }
        referer = lookup.page.flatMap { $0 == lookup.url ? nil : $0.absoluteString }
    }

    /// What a page turned out to hold.
    struct Findings {
        var info: MediaInfo
        var formats: [MediaFormat] = []
        /// False if a gallery was too long to be read to its end.
        var isComplete = true
    }

    /// - Parameter notes: where yt-dlp may leave its own description, which it can download from later.
    func read(notes: URL) async throws -> Findings {
        switch tool {
        case .ytdlp: return try await YTDLP.read(self, notes: notes)
        case .lux: return try await Lux.read(self)
        case .youget: return try await YouGet.read(self)
        case .gallery: return try await GalleryDL.read(self)
        }
    }

    /// What the tool is to download, and how.
    struct Order: Sendable {
        var choice: Quality
        /// All files of the page go into `folder`, instead of one that is called `name`.
        var isWhole: Bool { choice.kind == .all }
        var folder: URL
        var name: String
        var connections: Int
        var speedLimit: Int64
        /// yt-dlp's own description of the page, which spares reading it again.
        var notes: URL?
    }

    struct Progress: Sendable {
        var received: Int64 = 0
        var total: Int64?
        /// Of a whole gallery: how many of its files are done.
        var files: Int?
        var isProcessing = false
    }

    /// Lets the tool do the whole job. Returns the finished file, or the folder with all of them.
    func download(_ order: Order, onProgress: @escaping @Sendable (Progress) -> Void) async throws -> (file: URL, note: String?) {
        try Paths.ensurePrivateDirectory(order.folder)
        switch tool {
        case .ytdlp: return (try await YTDLP.download(self, order, onProgress), nil)
        case .lux: return (try await watching(order, onProgress) { try await Lux.download(self, order) }, nil)
        case .youget: return (try await watching(order, onProgress) { try await YouGet.download(self, order) }, nil)
        case .gallery: return try await GalleryDL.download(self, order, onProgress)
        }
    }

    func run(_ arguments: [String], onLine: (@Sendable (String) throws -> Void)? = nil) async throws -> Subprocess.Result {
        var arguments = arguments, file: URL?
        defer { file.map { try? FileManager.default.removeItem(at: $0) } }
        if let session, !session.isEmpty {
            // In a private file, because every program on the Mac can see the arguments of the others.
            let new = Paths.cache.appendingPathComponent("session-\(UUID().uuidString).txt")
            file = new
            // lux would send every cookie to every server, so it only gets those that are meant for the page.
            try Paths.writePrivate(Data((tool == .lux ? session.header(for: url) ?? "" : session.netscapeFile()).utf8), to: new)
            arguments = [[.ytdlp, .gallery].contains(tool) ? "--cookies" : "-c", new.path] + arguments
        }
        let result = try await toolbox.command(for: tool, channel: channel).run(arguments, onLine: onLine)
        guard !isAhead, result.status != 0, result.errors.contains("PhantomJS not found"), toolbox.version(of: .phantomjs) == nil else { return result }
        try await toolbox.install(.phantomjs)
        return try await toolbox.command(for: tool, channel: channel).run(arguments, onLine: onLine)
    }

    // MARK: Tools that do not say how far they are

    /// Measures the folder while `body` fills it, and returns what it ended up with.
    private func watching(_ order: Order, _ onProgress: @escaping @Sendable (Progress) -> Void, _ body: () async throws -> Void) async throws -> URL {
        let watch = Task {
            while !Task.isCancelled {
                onProgress(Progress(received: Self.size(of: order.folder), total: order.choice.bytes))
                try await Task.sleep(nanoseconds: 500_000_000)
            }
        }
        defer { watch.cancel() }
        try await body()
        if order.isWhole { return order.folder }
        guard let file = Self.files(in: order.folder).max(by: { $0.size < $1.size })?.url else { throw XDMError(.extractor, "\(tool.name) did not save anything.") }
        return file
    }

    static func isFolder(_ url: URL) -> Bool { (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }

    static func files(in folder: URL) -> [(url: URL, size: Int64)] {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        guard let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys)) else { return [] }
        return all.compactMap { item in
            guard let url = item as? URL, let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return nil }
            return (url, Int64(values.fileSize ?? 0))
        }
    }

    static func size(of folder: URL) -> Int64 { files(in: folder).reduce(0) { $0 + $1.size } }

    // MARK: Problems

    /// What a refusal means, whichever tool ran into it.
    func problem(_ message: String) -> XDMError {
        let site = Prober.site(url), isAboutTheSite = message.contains(site)
        // Addresses can be pages long. Whose they are is enough.
        let message = message.replacingOccurrences(of: #"https?://([^/\s'"]+)[^\s'"]*"#, with: "$1", options: .regularExpression), text = message.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }
        if has("login", "log in", "sign in", "logged in", "cookies", "401", "403", "unauthorized", "forbidden", "authrequired", "authorizationerror", "premium", "vip") {
            return XDMError(.needsLogin, "\(site) refuses this without a sign-in. Sign in there in your browser and start from the page, or add your sign-in in XDM under Settings → Sign-ins. (\(message.prefix(200)))")
        }
        if isAboutTheSite && has("404", "not found") || has("notfounderror") { return XDMError(.unsupported, "\(site) has nothing at this address any more.") }
        if has("429", "too many requests", "rate limit") { return XDMError(.extractor, "\(site) is limiting requests from your connection. Please try again later.") }
        if has("no space left") { return XDMError(.disk, "The disk is full.") }
        if has("timed out", "timeout", "failed to resolve", "getaddrinfo", "no such host", "network is unreachable", "connection refused", "connection reset") {
            return XDMError(.network, "\(site) could not be reached. (\(message.prefix(300)))")
        }
        return XDMError(.extractor, "\(tool.name) could not read this page. (\(message.prefix(300)))")
    }

    var unknownSite: XDMError { XDMError(.unsupported, "\(tool.name) does not know this site.") }
    var nothingFound: XDMError { XDMError(.unsupported, "\(tool.name) found nothing to download on this page.") }
}

/// One version of a video as lux and you-get describe it: a name, and the addresses it is made of.
struct ToolStream {
    var id: String
    /// Whatever the site calls it: `1080P 高清`, `720p video/mp4; codecs="avc1.64001F"`
    var text: String
    var ext: String
    var size: Int64?
    var picture: [URL]
    /// Only if the site keeps it apart from the picture.
    var sound: [URL] = []
    var pictureSize: Int64?, soundSize: Int64?

    /// - Parameter streams: worst first.
    static func formats(_ streams: [ToolStream], headers: [String: String]) -> [MediaFormat] {
        // Often all pictures share one sound.
        var sounds: Set<URL> = []
        return streams.enumerated().flatMap { $1.formats(order: $0, headers: headers) }.reversed().filter { !$0.id.hasSuffix(soundMark) || sounds.insert($0.url).inserted }.reversed()
    }

    private func formats(order: Int, headers: [String: String]) -> [MediaFormat] {
        guard let first = picture.first else { return [] }
        var video = MediaFormat(id: id, url: first, ext: ext)
        video.order = order
        video.headers = headers
        video.note = text.count <= 24 && !text.isEmpty ? text : nil
        video.height = Self.height(in: text + " " + id)
        video.fps = text.range(of: #"(?<=\d[pP])(50|60|120)|\d+(?= ?fps)"#, options: .regularExpression).flatMap { Double(text[$0]) }
        let codecs = Self.codecs(in: text)
        video.videoCodec = codecs.first(where: \.isVideo)?.tag
        // Several parts have to be put together, which the tool itself knows best.
        if picture.count > 1 || sound.count > 1 { video.proto = "parts" }
        guard let track = sound.first else {
            if Quality.isSound(ext) { video.videoCodec = "none" }
            video.audioCodec = codecs.first { !$0.isVideo }?.tag
            video.size = size.flatMap { $0 > 0 ? $0 : nil }
            return [video]
        }
        video.size = pictureSize
        video.audioCodec = "none"
        var audio = MediaFormat(id: id + Self.soundMark, url: track, ext: ext == "webm" ? "webm" : "m4a")
        (audio.order, audio.headers, audio.proto) = (order, headers, picture.count > 1 || sound.count > 1 ? "parts" : audio.proto)
        (audio.videoCodec, audio.audioCodec, audio.size) = ("none", codecs.first { !$0.isVideo }?.tag ?? (ext == "webm" ? "opus" : "mp4a"), soundSize)
        return [video, audio]
    }

    /// Tells the sound of a stream from its picture.
    static let soundMark = "~sound"

    static func height(in text: String) -> Int? {
        func number(_ pattern: String) -> Int? { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]).flatMap { Int(text[$0]) } }
        if let lines = number(#"(?<!\d)\d{3,4}(?=p)"#) ?? number(#"(?<=\d[x×])\d{3,4}(?!\d)"#) { return lines }
        return number(#"(?<!\d)\d(?=k\b)"#).flatMap { [2: 1440, 4: 2160, 8: 4320][$0] }
    }

    static func codecs(in text: String) -> [Codec] {
        guard let pattern = try? NSRegularExpression(pattern: #"\b(avc[13]|hev1|hvc1|av01|vp0?9|vp0?8|mp4a|opus|flac|ec-3|ac-3)[\w.]*"#, options: .caseInsensitive) else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { Range($0.range, in: text).map { Codec(tag: String(text[$0])) } }
    }
}

extension MediaFormat {
    init(id: String, url: URL, ext: String) {
        (self.id, self.url, self.ext) = (id, url, ext)
        proto = ["m3u8", "m3u"].contains(url.pathExtension.lowercased()) || ext == "m3u8" ? "m3u8_native" : url.scheme ?? "https"
        if self.ext == "m3u8" { self.ext = "mp4" }
    }
}
