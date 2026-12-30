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

    init(_ tool: Tool, from toolbox: Toolbox, for lookup: Lookup, session: CookieJar?, _ settings: Prober.Options) {
        (self.tool, self.toolbox, channel, self.session, options) = (tool, toolbox, settings.channel, session, settings.arguments[tool] ?? [])
        (url, playlistIndex, wholePlaylist) = (lookup.url, lookup.playlistIndex, lookup.wholePlaylist)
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
            try Paths.writePrivate(Data(session.netscapeFile().utf8), to: new)
            arguments = ["--cookies", new.path] + arguments
        }
        return try await toolbox.command(for: tool, channel: channel).run(arguments, onLine: onLine)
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
        // Instagram hides from strangers in many ways, and gallery-dl 1.32 stumbles over them. Reddit blocks some networks.
        let isHidden = site == "instagram.com" && session?.isEmpty != false && has("unboundlocalerror", "not found", "notfounderror", "could not be found")
        if isHidden || has("redirect to", "blocked by network security", "login", "log in", "sign in", "logged in", "cookies", "401", "403", "unauthorized", "forbidden", "authrequired", "authorizationerror", "premium", "vip") {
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
