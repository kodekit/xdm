import Foundation

/// gallery-dl: pictures, whole galleries and profiles.
public enum GalleryDL {
    /// The user's own settings, in gallery-dl's format.
    public static var config: URL { Paths.home.appendingPathComponent("gallery-dl.conf") }

    /// A lookup ends here. Galleries can be endless, reading them takes a request for every page, and a site that gets
    /// too many of those makes gallery-dl wait for minutes. That is fine for a download, but not while someone waits for a list.
    static let mostFiles = 200, patience = 15.0, inHaste = ["-o", "retries=1", "-o", "sleep-429=3"]

    private struct Enough: Error {}

    private static func arguments(_ errand: Errand) -> [String] {
        var all = ["--config-ignore"]
        if FileManager.default.fileExists(atPath: config.path) { all += ["--config", config.path] }
        // Some sites only accept a session from the browser it was started in.
        if errand.session?.isEmpty == false, let agent = errand.userAgent { all += ["-o", "user-agent=\(agent)"] }
        return all
    }

    // MARK: Looking up

    static func read(_ errand: Errand) async throws -> Errand.Findings {
        let root = URL(string: "/", relativeTo: errand.url)?.absoluteString ?? errand.url.absoluteString
        let found = Locked((files: [MediaFormat](), title: String?.none, error: String?.none)), start = Date()
        let arguments = arguments(errand) + ["--resolve-json", "-o", "output.jsonl=true", "-o", "output.private=true"] + inHaste + errand.options + [errand.url.absoluteString]
        var result: Subprocess.Result?
        do {
            result = try await withThrowingTaskGroup(of: Subprocess.Result.self) { group in
                group.addTask {
                    try await errand.run(arguments) { line in
                        // [2, {…}] opens a post, [3, "address", {…}] is a file, [-1, {…}] an error
                        guard let message = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [Any], let kind = (message.first as? NSNumber)?.intValue else { return }
                        let details = message.last as? [String: Any] ?? [:]
                        let count = found.with { f -> Int in
                            switch kind {
                            case 2: f.title = f.title ?? Self.title(details)
                            case 3: if message.count > 2, let link = message[1] as? String, let file = file(link, details, number: f.files.count + 1, referer: root) { f.files.append(file) }
                            case -1: f.error = [details["error"], details["message"]].compactMap { $0 as? String }.joined(separator: ": ")
                            default: break
                            }
                            return f.files.count
                        }
                        if count >= mostFiles { throw Enough() }
                    }
                }
                group.addTask {
                    repeat { try await Task.sleep(nanoseconds: 300_000_000) } while Date().timeIntervalSince(start) < patience || found.current.files.isEmpty
                    throw Enough()
                }
                defer { group.cancelAll() }
                return try await group.next()!
            }
        } catch is Enough {}
        let (files, title, error) = found.current
        guard !files.isEmpty else {
            if let error { throw errand.problem(error) }
            throw result.map { problem(errand, $0) } ?? errand.nothingFound
        }
        var info = MediaInfo(url: errand.url, title: title ?? "", site: Prober.site(errand.url))
        info.thumbnail = files.first { Quality.isPicture($0.ext) }?.url
        return .init(info: info, formats: files, isComplete: result?.status == 0 && error == nil)
    }

    private static func file(_ link: String, _ details: [String: Any], number: Int, referer: String) -> MediaFormat? {
        // Texts have no address. Videos that are left to yt-dlp are marked.
        let isLeft = link.hasPrefix("ytdl:")
        guard !link.hasPrefix("text:"), let url = URL(lenient: isLeft ? String(link.dropFirst(5)) : link) else { return nil }
        func count(_ keys: String...) -> Int64? { keys.lazy.compactMap { (details[$0] as? NSNumber)?.int64Value }.first { $0 > 0 } }
        let name = (details["filename"] as? String).flatMap { $0.isEmpty ? nil : $0 }, ext = details["extension"] as? String ?? url.pathExtension
        var file = MediaFormat(file: url, number: number, name: name.map { Filename.sanitize($0, limit: 120) }, ext: isLeft && ext.isEmpty ? "mp4" : ext, size: count("filesize", "file_size", "size"),
                               headers: ["Referer": referer].merging(details["_http_headers"] as? [String: String] ?? [:]) { $1 })
        file.width = count("width", "image_width").map { Int(limiting: Double($0)) }
        file.height = count("height", "image_height").map { Int(limiting: Double($0)) }
        if isLeft { file.proto = "ytdl" }
        return file
    }

    /// Every site names things its own way.
    static func title(_ j: [String: Any]) -> String? {
        func text(_ keys: String...) -> String? {
            keys.lazy.compactMap { key in
                let (outer, inner) = (key.split(separator: ".").first.map(String.init)!, key.split(separator: ".").dropFirst().first.map(String.init))
                return (inner.map { (j[outer] as? [String: Any])?[$0] } ?? j[outer]) as? String
            }.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
        }
        let what = text("title", "album.title", "gallery.title", "board.name", "grid_title", "description", "content", "text")?.split(whereSeparator: \.isNewline).first.map { Filename.shorten(String($0), to: 80) }
        let who = text("username", "author.name", "author.handle", "author.username", "user.name", "user.username", "artist", "uploader", "subreddit")
        let parts = [who, what].compactMap { $0 }
        return parts.isEmpty ? text("category").map { site in (j["id"] as? NSNumber).map { "\(site) \($0)" } ?? site } : parts.joined(separator: " - ")
    }

    // MARK: Downloading

    static func download(_ errand: Errand, _ order: Errand.Order, _ onProgress: @escaping @Sendable (Errand.Progress) -> Void) async throws -> (file: URL, note: String?) {
        var arguments = arguments(errand) + ["-d", order.folder.path]
        if !order.isWhole, let number = FormatPicker.ids(order.choice.id).first { arguments += ["--range", number] }
        if order.speedLimit > 0 { arguments += ["--limit-rate", "\(order.speedLimit)"] }
        // It says when a file is there: its path, with a mark in front if it was there before.
        let done = Locked((files: 0, bytes: Int64(0)))
        let result = try await errand.run(arguments + errand.options + [errand.url.absoluteString]) { line in
            let path = line.hasPrefix("# ") ? String(line.dropFirst(2)) : line
            guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber else { return }
            let now = done.with { d -> (files: Int, bytes: Int64) in
                d = (d.files + 1, d.bytes + size.int64Value)
                return d
            }
            onProgress(.init(received: now.bytes, total: order.choice.bytes, files: now.files))
        }
        let files = Errand.files(in: order.folder)
        guard !files.isEmpty else { throw problem(errand, result) }
        let missing = result.errors.split(whereSeparator: \.isNewline).filter { $0.contains("[error]") }.count
        let note = result.status != 0 ? "\(max(1, missing)) \(missing > 1 ? "files" : "file") could not be downloaded." : nil
        guard order.isWhole else { return (files[0].url, note) }
        // gallery-dl sorts into folders of its own. Only the innermost that holds everything is worth keeping.
        var folder = order.folder
        while let items = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil), items.count == 1, Errand.isFolder(items[0]) { folder = items[0] }
        return (folder, note)
    }

    private static func problem(_ errand: Errand, _ result: Subprocess.Result) -> XDMError {
        // [instagram][error] HttpError: '401 Unauthorized' for 'https://…'
        guard let line = result.errors.split(whereSeparator: \.isNewline).last(where: { $0.contains("[error]") }) else { return errand.nothingFound }
        if line.contains("Unsupported URL") { return errand.unknownSite }
        return errand.problem(line.components(separatedBy: "[error] ").last ?? String(line))
    }
}
