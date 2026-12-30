import Foundation

/// yt-dlp: looks videos up, and downloads the few kinds that XDM's own engines cannot.
enum YTDLP {
    private static let mark = "XDM\u{1}"

    private static let formatFields = "format_id,url,ext,protocol,width,height,fps,tbr,vcodec,acodec,filesize,filesize_approx,format_note,dynamic_range,has_drm," +
        "language,language_preference,audio_channels,http_headers,cookies,downloader_options,available_at,fragment_base_url,fragments"

    /// One line for each video, with what matters here. The complete description can be megabytes long, mostly subtitles
    /// in a hundred languages, so only yt-dlp itself ever holds it.
    private static let template = mark + #"{"info":%(.{id,title,uploader,channel,duration,thumbnail,is_live,webpage_url,playlist_title,playlist_index,"# + formatFields
        + #"})j,"about":%(description.:300|null)j,"picture":%(thumbnails.-1.url|null)j,"formats":%(formats.:.{"# + formatFields + "}|null)j}"

    /// Everything a run needs, whatever it is for.
    private static func run(_ errand: Errand, _ arguments: [String], known: URL? = nil, onLine: (@Sendable (String) -> Void)? = nil) async throws -> Subprocess.Result {
        var all = ["--ignore-config", "--color", "never", "--socket-timeout", "20", "--cache-dir", Paths.cache.appendingPathComponent("yt-dlp").path,
                   "--extractor-args", "generic:impersonate"]
        if let referer = errand.referer { all += ["--referer", referer] }
        // Some sites only accept a session from the browser it was started in.
        if errand.session?.isEmpty == false, let agent = errand.userAgent { all += ["--user-agent", agent] }
        all += arguments
        all += known.map { ["--load-info-json", $0.path] } ?? ["--", errand.url.absoluteString]
        return try await errand.run(all, onLine: onLine)
    }

    // MARK: Looking up

    private struct Line {
        var info: [String: Any]
        var formats: [[String: Any]]?
        var about: String?, picture: URL?

        init?(_ text: String) {
            guard text.hasPrefix(YTDLP.mark), let json = try? JSONSerialization.jsonObject(with: Data(text.dropFirst(YTDLP.mark.count).utf8)) as? [String: Any],
                  let info = json["info"] as? [String: Any] else { return nil }
            (self.info, formats, about) = (info, json["formats"] as? [[String: Any]], json["about"] as? String)
            picture = ((info["thumbnail"] ?? json["picture"]) as? String).flatMap(URL.init(string:))
        }

        var address: URL? { ((info["url"] ?? info["webpage_url"]) as? String).flatMap(URL.init(string:)) }
        var duration: Double? { (info["duration"] as? NSNumber)?.doubleValue }
    }

    static func read(_ errand: Errand, notes: URL) async throws -> Errand.Findings {
        var arguments = ["--flat-playlist", "--print", template, "--print-to-file", "%()j", notes.path.replacingOccurrences(of: "%", with: "%%"),
                         errand.wholePlaylist ? "--yes-playlist" : "--no-playlist"]
        if let index = errand.playlistIndex { arguments += ["--playlist-items", "\(index)"] }
        // Only the first of a list is needed in full. The list can be thousands long.
        let found = Locked((first: Line?.none, entries: [MediaInfo.Entry]()))
        let result = try await run(errand, arguments + errand.options + ["--simulate"]) { text in
            guard let line = Line(text) else { return }
            found.with {
                $0.entries.append(entry(line, index: $0.entries.count + 1, of: errand.url))
                $0.first = $0.first ?? line
            }
        }
        let (first, entries) = found.current
        guard let line = first else {
            throw result.status == 0 ? XDMError(.unsupported, "No downloadable video was found on this page.") : error(from: result.errors)
        }
        if entries.count > 1 {
            try? FileManager.default.removeItem(at: notes)
            var info = MediaInfo(url: errand.url, title: line.info["playlist_title"] as? String ?? title(line.info, about: line.about) ?? "Videos", site: Prober.site(errand.url))
            (info.entries, info.thumbnail) = (entries, line.picture)
            return .init(info: info)
        }

        if line.formats == nil, line.info["ext"] == nil { // a list with a single entry, which leads to the video's own page
            guard let next = line.address, next != errand.url else { throw XDMError(.unsupported, "No downloadable video was found on this page.") }
            try? FileManager.default.removeItem(at: notes)
            var errand = errand
            (errand.url, errand.playlistIndex) = (next, nil)
            return try await read(errand, notes: notes)
        }

        let page = (line.info["webpage_url"] as? String).flatMap(URL.init(string:)) ?? errand.url
        var info = MediaInfo(url: page, title: title(line.info, about: line.about) ?? "", site: Prober.site(page), uploader: (line.info["uploader"] ?? line.info["channel"]) as? String,
                             duration: line.duration, thumbnail: line.picture)
        info.isLive = line.info["is_live"] as? Bool ?? false
        let all = line.formats ?? [line.info], open = all.filter { !($0["has_drm"] as? Bool ?? false) }
        if open.isEmpty, !all.isEmpty { throw StreamDownload.drmError }
        let formats = open.enumerated().compactMap { MediaFormat($1, order: $0) }.filter { $0.proto != "mhtml" && !($0.videoCodec == "none" && $0.audioCodec == "none") }
        guard !formats.isEmpty else { throw XDMError(.unsupported, "No downloadable video was found on this page.") }
        return .init(info: info, formats: formats)
    }

    private static func entry(_ line: Line, index: Int, of page: URL) -> MediaInfo.Entry {
        // Entries with formats are part of one post; the others are links to videos of their own.
        let own = line.formats == nil && line.info["ext"] == nil ? line.address : nil
        return MediaInfo.Entry(title: title(line.info, about: line.about) ?? "Video \(index)", url: own ?? page, index: own == nil ? index : nil, duration: line.duration, thumbnail: line.picture)
    }

    static func title(_ j: [String: Any], about: String?) -> String? {
        guard var title = (j["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        // Facebook puts its counters in front of the title.
        title = title.replacingOccurrences(of: #"^[\d.,]+[KMB]? (views|plays|reactions)( · [\d.,]+[KMB]? \w+)* \| "#, with: "", options: .regularExpression)
        // Instagram has no titles; the first line of the caption says more than "Video by someone".
        if title.range(of: #"^(Video|Post|Reel|Story) by \S+$"#, options: .regularExpression) != nil,
           let caption = about?.split(whereSeparator: \.isNewline).first.map(String.init), !caption.isEmpty {
            title = "\(title.components(separatedBy: " by ").last ?? "") - \(Filename.shorten(caption, to: 80))"
        }
        return Filename.shorten(title, to: 150)
    }

    // MARK: Downloading

    static func download(_ errand: Errand, _ order: Errand.Order, _ onProgress: @escaping @Sendable (Errand.Progress) -> Void) async throws -> URL {
        var arguments = ["--newline", "--progress", "--no-simulate", "--no-mtime", "--continue", "--no-overwrites",
                         "--concurrent-fragments", "\(order.connections)", "--paths", "home:\(order.folder.path)",
                         "--output", order.name.replacingOccurrences(of: "%", with: "%%") + ".%(ext)s",
                         "--progress-template", "download:\(mark)%(progress.downloaded_bytes)s \(mark)%(progress.total_bytes)s \(mark)%(progress.total_bytes_estimate)s",
                         "--progress-template", "postprocess:\(mark)processing",
                         "--print", "after_move:\(mark)file %(filepath)s"]
        if let index = errand.playlistIndex, order.notes == nil { arguments += ["--playlist-items", "\(index)"] } else { arguments.append("--no-playlist") }
        if order.speedLimit > 0 { arguments += ["--limit-rate", "\(order.speedLimit)"] }
        let ids = FormatPicker.ids(order.choice.id)
        if !ids.contains("") {
            arguments += ["--format", ids.joined(separator: "+")]
        } else if let height = order.choice.height { arguments += ["--format-sort", "res:\(height)"] }
        if order.choice.kind == .audio, !order.choice.isTrack {
            arguments += ["--extract-audio"] + (order.choice.isConverted ? ["--audio-format", "mp3", "--audio-quality", "2"] : order.choice.container == "m4a" ? ["--audio-format", "m4a"] : [])
        } else if order.choice.kind == .video, !order.choice.container.isEmpty {
            // Without codecs to go by, the container is a guess.
            arguments += ["--merge-output-format", order.choice.codecs.isEmpty && order.choice.container != "mkv" ? order.choice.container + "/mkv" : order.choice.container]
        }

        let state = Locked((progress: Errand.Progress(), finished: Int64(0), files: [String]()))
        let result = try await run(errand, arguments + errand.options, known: order.notes) { line in
            guard line.hasPrefix(mark) else { return }
            let fields = line.components(separatedBy: mark).dropFirst().map { $0.trimmingCharacters(in: .whitespaces) }
            let progress = state.with { s -> Errand.Progress in
                if fields[0].hasPrefix("file ") {
                    s.files.append(String(fields[0].dropFirst(5)))
                } else if fields[0] == "processing" {
                    s.progress.isProcessing = true
                } else if fields.count >= 3, let received = Double(fields[0]).map({ Int64(limiting: $0) }) {
                    // Picture and sound are fetched one after the other; keep the count from jumping back.
                    if received < s.progress.received - s.finished { s.finished = s.progress.received }
                    s.progress.isProcessing = false
                    s.progress.received = s.finished + received
                    s.progress.total = (Double(fields[1]) ?? Double(fields[2])).map { s.finished + Int64(limiting: $0) }
                }
                return s.progress
            }
            onProgress(progress)
        }
        guard result.status == 0, let file = state.current.files.last(where: { FileManager.default.fileExists(atPath: $0) }) else { throw error(from: result.errors) }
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
        if has("phantomjs") { return XDMError(.unsupported, "This site only works with PhantomJS, a browser that is no longer maintained. XDM does not use it.") }
        if has("unable to extract", "nsig", "signature") {
            return XDMError(.extractor, "The site has changed and yt-dlp needs an update to read it. (\(message))")
        }
        return XDMError(.extractor, message.prefix(1).uppercased() + message.dropFirst())
    }
}
