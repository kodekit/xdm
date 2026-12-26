import Foundation

/// Runs yt-dlp: to find out what a page offers, and as the downloader for anything XDM cannot fetch by itself.
struct YTDLP {
    let program: URL
    var cookies: CookieJar?
    var userAgent: String?
    var referer: String?

    /// - Parameter withSession: hand over the browser's cookies.
    init(program: URL, for lookup: Lookup? = nil, withSession: Bool = false) {
        self.program = program
        guard let lookup else { return }
        func header(_ name: String) -> String? { lookup.context.headers.first { $0.key.lowercased() == name }?.value }
        userAgent = header("user-agent")
        // Some videos can only be seen on the pages they are embedded in.
        if lookup.page != nil, lookup.page != lookup.url { referer = header("referer") }
        if withSession { cookies = lookup.context.jar }
    }

    /// Splits a line of options the way a shell would.
    static func split(_ line: String) -> [String] {
        var words: [String] = [], word = "", quote: Character?, escaped = false, started = false
        for ch in line {
            if escaped { word.append(ch); escaped = false; continue }
            if ch == "\\", quote != "'" { escaped = true; started = true; continue }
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

    // MARK: Looking up

    /// The JSON yt-dlp prints for `url`.
    func describe(_ url: URL, playlistIndex: Int? = nil, wholePlaylist: Bool = false, extra: [String] = []) async throws -> [String: Any] {
        var arguments = ["--dump-single-json", "--flat-playlist", wholePlaylist ? "--yes-playlist" : "--no-playlist"]
        if let playlistIndex { arguments += ["--playlist-items", "\(playlistIndex)"] }
        let result = try await run(arguments + extra + (extra.isEmpty ? [] : ["--simulate"]), url)
        if let json = try? JSONSerialization.jsonObject(with: result.output) as? [String: Any] { return json }
        // Extra options can make it print more than the one line that was asked for.
        guard let line = result.output.split(separator: UInt8(ascii: "\n")).last(where: { $0.first == UInt8(ascii: "{") }),
              let json = try? JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { throw Self.error(from: result.errors) }
        return json
    }

    private func run(_ arguments: [String], _ url: URL?, onLine: (@Sendable (String) -> Void)? = nil) async throws -> Subprocess.Result {
        var all = ["--ignore-config", "--color", "never", "--socket-timeout", "20", "--cache-dir", Paths.cache.appendingPathComponent("yt-dlp").path,
                   "--extractor-args", "generic:impersonate"]
        if let engine = Tools.javaScript { all += ["--no-js-runtimes", "--js-runtimes", engine] }
        if let ffmpeg = Tools.ffmpeg { all += ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path] }
        if let referer { all += ["--referer", referer] }

        var cookieFile: URL?
        defer { if let cookieFile { try? FileManager.default.removeItem(at: cookieFile) } }
        if let cookies, !cookies.isEmpty {
            let file = Paths.cache.appendingPathComponent("session-\(UUID().uuidString).txt")
            try Paths.writePrivate(Data(cookies.netscapeFile().utf8), to: file)
            cookieFile = file
            all += ["--cookies", file.path]
            // Some sites only accept a session from the browser it was started in.
            if let userAgent { all += ["--user-agent", userAgent] }
        }
        all += arguments
        if let url { all += ["--", url.absoluteString] }
        return try await Subprocess.run(program, all, onLine: onLine)
    }

    // MARK: Downloading

    struct Progress: Sendable {
        var received: Int64 = 0
        var total: Int64?
        var fragment: Int?
        var fragments: Int?
        var isProcessing = false
    }

    /// Lets yt-dlp do the whole job. Returns the finished file inside `folder`.
    /// - Parameter known: saved details of the video, which spare looking it up again.
    func download(_ url: URL, known: URL?, formats: String?, playlistIndex: Int?, into folder: URL, name: String, connections: Int, speedLimit: Int64,
                  audio: Want.Kind?, container: String?, extra: [String], onProgress: @escaping @Sendable (Progress) -> Void) async throws -> URL {
        try Paths.ensurePrivateDirectory(folder)
        let mark = "XDM\u{1}"
        var arguments = ["--newline", "--progress", "--no-simulate", "--no-mtime", "--continue", "--no-overwrites",
                         "--concurrent-fragments", "\(connections)", "--paths", "home:\(folder.path)",
                         "--output", name.replacingOccurrences(of: "%", with: "%%") + ".%(ext)s",
                         "--progress-template", "download:\(mark)%(progress.downloaded_bytes)s \(mark)%(progress.total_bytes)s \(mark)%(progress.total_bytes_estimate)s \(mark)%(progress.fragment_index)s \(mark)%(progress.fragment_count)s",
                         "--progress-template", "postprocess:\(mark)processing",
                         "--print", "after_move:\(mark)file %(filepath)s"]
        if let playlistIndex { arguments += ["--playlist-items", "\(playlistIndex)"] } else { arguments.append("--no-playlist") }
        if speedLimit > 0 { arguments += ["--limit-rate", "\(speedLimit)"] }
        if let formats { arguments += ["--format", formats] }
        switch audio {
        case .mp3: arguments += ["--extract-audio", "--audio-format", "mp3", "--audio-quality", "2"]
        case .m4a: arguments += ["--extract-audio", "--audio-format", "m4a"]
        default: if let container { arguments += ["--merge-output-format", container == "mkv" ? "mkv" : container + "/mkv"] }
        }
        arguments += extra
        if let known { arguments += ["--load-info-json", known.path] }

        let state = Locked((progress: Progress(), finished: Int64(0), files: [String]()))
        let result = try await run(arguments, known == nil ? url : nil) { line in
            guard line.hasPrefix(mark) else { return }
            let fields = line.components(separatedBy: mark).dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
            let progress = state.with { s -> Progress in
                if fields[0].hasPrefix("file ") {
                    s.files.append(String(fields[0].dropFirst(5)))
                } else if fields[0] == "processing" {
                    s.progress.isProcessing = true
                } else if fields.count >= 5, let received = Double(fields[0]).map({ Int64(limiting: $0) }) {
                    // Picture and sound are fetched one after the other; keep the count from jumping back.
                    if received < s.progress.received - s.finished { s.finished = s.progress.received }
                    s.progress.isProcessing = false
                    s.progress.received = s.finished + received
                    s.progress.total = (Double(fields[1]) ?? Double(fields[2])).map { s.finished + Int64(limiting: $0) }
                    s.progress.fragment = Int(fields[3])
                    s.progress.fragments = Int(fields[4])
                }
                return s.progress
            }
            onProgress(progress)
        }
        guard result.status == 0, let file = state.current.files.last(where: { FileManager.default.fileExists(atPath: $0) }) else {
            throw Self.error(from: result.errors)
        }
        return URL(fileURLWithPath: file)
    }

    // MARK: Errors

    /// Turns yt-dlp's messages into something that says what to do.
    static func error(from log: String) -> XDMError {
        let lines = log.split(whereSeparator: \.isNewline).map(String.init)
        guard var message = lines.last(where: { $0.hasPrefix("ERROR:") })?.dropFirst(6).trimmingCharacters(in: .whitespaces) else {
            let last = lines.last { !$0.hasPrefix("WARNING") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return XDMError(.extractor, "yt-dlp stopped unexpectedly." + (last.map { " \($0)" } ?? ""))
        }
        // `[youtube] dQw4w9WgXcQ: Video unavailable`
        message = message.replacingOccurrences(of: #"^\[[^\]]+\]\s*([^\s:]+:\s+)?"#, with: "", options: .regularExpression)
        for tail in ["; please report this issue on", ". Please report this issue on", " Use --cookies", " Use --username", ". See  https", " (caused by"] {
            if let cut = message.range(of: tail) { message = String(message[..<cut.lowerBound]) }
        }
        let text = message.lowercased()
        func has(_ parts: String...) -> Bool { parts.contains { text.contains($0) } }

        if has("not a bot") {
            return XDMError(.needsLogin, "YouTube wants proof that you are not a bot. Sign in to YouTube in Chrome, then start the download from the video's page.")
        }
        if has("confirm your age", "age-restricted", "inappropriate for some users") {
            return XDMError(.needsLogin, "This video is age-restricted. Sign in to the site in Chrome, then start the download from the video's page.")
        }
        if has("drm") { return StreamDownload.drmError }
        if has("log in", "login", "logged-in", "logged in", "sign in", "registered users", "private", "cookies", "empty media response", "members-only", "join this channel") {
            return XDMError(.needsLogin, "This video needs a sign-in. Sign in to the site in Chrome and start the download from there. (\(message))")
        }
        if has("unsupported url", "no video formats found", "no video could be found", "there's no video", "there is no video") {
            return XDMError(.unsupported, "No downloadable video was found on this page.")
        }
        if has("429", "too many requests", "rate-limit", "rate limit") {
            return XDMError(.extractor, "The site is limiting requests from your connection. Please try again later.")
        }
        if has("requested format is not available") { return XDMError(.expired, "This quality is no longer offered.") }
        if has("no space left") { return XDMError(.disk, "The disk is full.") }
        if has("timed out", "failed to resolve", "getaddrinfo", "network is unreachable", "connection refused", "connection reset") {
            return XDMError(.network, "The site could not be reached. \(message)")
        }
        if has("unable to extract", "nsig", "signature") {
            return XDMError(.extractor, "The site has changed and yt-dlp needs an update to read it. (\(message))")
        }
        return XDMError(.extractor, message.prefix(1).uppercased() + message.dropFirst())
    }
}
