import Foundation
#if os(macOS)
import CoreServices
#endif

/// Carries out one download from start to finish: looks the link up, fetches the parts side by side,
/// puts them together and moves the result into place.
final class Transfer: @unchecked Sendable {
    enum Outcome: Sendable {
        case finished(URL, note: String?)
        /// The link was a playlist or a post with several videos.
        case several(MediaInfo)
    }

    /// Facts that become known along the way and belong in the list.
    enum Event: Sendable {
        case looking, downloading, finishing
        case recognised(Item.Source)
        case resolved(MediaInfo, Quality)
        case described(HTTPDownload.Info)
    }

    private enum Part {
        case file(HTTPDownload)
        case stream(StreamDownload)
        case external(Locked<Errand.Progress>)
    }

    private let item: Item
    private let settings: Settings
    private let prober: Prober
    private let limiter: RateLimiter
    private let report: @Sendable (Event) async -> Void
    private let parts = Locked<[Part]>([])
    private let finishing = Locked<Double?>(nil)
    /// Both can still be changed while the download runs.
    private let goal: Locked<(name: String?, folder: URL)>

    init(_ item: Item, settings: Settings, prober: Prober, limiter: RateLimiter, report: @escaping @Sendable (Event) async -> Void) {
        self.item = item
        goal = Locked((item.name, item.folder))
        self.settings = settings
        self.prober = prober
        self.limiter = limiter
        self.report = report
    }

    func run() async throws -> Outcome {
        let work = Self.workFolder(for: item)
        do { try Paths.ensurePrivateDirectory(work) } catch { throw Self.cannotSave(to: work.deletingLastPathComponent(), error) }
        let outcome: Outcome
        switch item.source {
        case .file: outcome = try await file(in: work)
        case .media(let want): outcome = try await media(want, in: work)
        case .link(let want):
            await report(.looking)
            let source: Item.Source
            if case .file = try await prober.look(lookup, options: probing) { source = .file } else { source = .media(want) }
            await report(.recognised(source))
            if case .media(let want) = source { outcome = try await media(want, in: work) } else { outcome = try await file(in: work) }
        case .conversion(let format):
            await report(.finishing)
            finishing.with { $0 = 0 }
            let file = try await prober.toolbox.convert(item.url, to: format, in: work) { [finishing] done in finishing.with { $0 = done } }
            outcome = .finished(try deliver(file, as: name ?? item.title, isSorted: false), note: nil)
        }
        try? FileManager.default.removeItem(at: work)
        return outcome
    }

    func change(name: String?, folder: URL) { goal.with { $0 = (name, folder) } }

    /// Ends a live recording early and keeps it.
    func stopRecording() {
        for case .stream(let stream) in parts.current { stream.stop() }
    }

    // MARK: Plain files

    private func file(in work: URL) async throws -> Outcome {
        await report(.downloading)
        let download = HTTPDownload(url: item.url, context: item.context, part: Self.part(in: work),
                                    options: .init(connections: settings.connections, allowsHTML: ["html", "htm"].contains(item.url.pathExtension.lowercased())), limiter: limiter)
        download.onInfo = { [report] info in Task { await report(.described(info)) } }
        parts.with { $0 = [.file(download)] }
        let info: HTTPDownload.Info
        do { info = try await download.run() } catch is HTTPDownload.IsWebPage {
            throw XDMError(.unsupported, "The link leads to a web page, not a file. It may need a sign-in.")
        }
        return .finished(try deliver(Self.part(in: work), as: name ?? info.filename), note: nil)
    }

    /// Where a plain file grows.
    static func part(in work: URL) -> URL { work.appendingPathComponent("file") }

    // MARK: Media

    private func media(_ want: Want, in work: URL) async throws -> Outcome {
        var details = try await lookUp(want, fresh: false)
        if !details.info.entries.isEmpty { return .several(details.info) }

        // Options can mean anything, so the tool they are for has to do the whole job.
        if probing.arguments[details.tool ?? .ytdlp] == nil, want.kind != .all {
            var renewals = 0
            while true {
                let choice = try choose(want, details)
                await report(.resolved(details.info, choice))
                let formats = details.picker.formats(for: choice)
                guard !formats.isEmpty, formats.allSatisfy({ $0.transport != .other }) else { break }
                do {
                    return choice.kind == .file ? try await single(formats[0], details, in: work) : try await fetch(formats, choice, details, in: work)
                } catch let error as XDMError where [.expired, .needsLogin, .http].contains(error.kind) {
                    // Signed addresses last a few hours. New ones carry on with the parts already here.
                    renewals += 1
                    guard renewals <= 2 else {
                        guard details.tool != nil else { throw error }
                        break
                    }
                    details = try await lookUp(want, fresh: true)
                    continue
                }
            }
        }
        return try await external(want, details, in: work)
    }

    private var lookup: Lookup {
        var lookup = Lookup(url: item.url, context: item.context, page: item.page, title: item.title == Item.placeholder(for: item.url) ? nil : item.title)
        lookup.playlistIndex = item.playlistIndex
        lookup.isStream = item.isStream ?? false
        lookup.tool = item.tool
        return lookup
    }

    private func lookUp(_ want: Want, fresh: Bool) async throws -> Details {
        if !fresh, let token = item.token, let known = await prober.details(token), known.created > Date().addingTimeInterval(-4 * 3600) { return known }
        await report(.looking)
        return try await prober.media(lookup, options: probing, fresh: fresh)
    }

    private var probing: Prober.Options { settings.probing(item.tool, item.options ?? "") }

    private func choose(_ want: Want, _ details: Details) throws -> Quality {
        var want = want
        // After a renewal the same format may go by another name; the height finds it again.
        if want.height == nil, let before = item.quality { want.height = before.height }
        guard let choice = FormatPicker.select(want, from: details.info.qualities, before: item.quality) else {
            throw XDMError(.unsupported, want.kind == .file ? "The file is not on this page any more." : "No downloadable video was found on this page.")
        }
        return choice
    }

    /// One file of a gallery, which stays as it is.
    private func single(_ format: MediaFormat, _ details: Details, in work: URL) async throws -> Outcome {
        await report(.downloading)
        guard case .file(let download) = part(format, settings.connections, details, in: work) else { throw XDMError(.unsupported, "This kind of file is not supported.") }
        parts.with { $0 = [.file(download)] }
        let info: HTTPDownload.Info
        do { info = try await download.run() } catch is HTTPDownload.IsWebPage { throw XDMError(.expired, "The server sent a web page instead of the file.") }
        let ext = format.ext.isEmpty ? (info.filename as NSString).pathExtension : format.ext
        let base = name.map(Self.removingMediaExtension) ?? Filename.sanitize(format.name ?? "\(details.info.title) \(format.number ?? 1)")
        return .finished(try deliver(Self.partFile(format, in: work), as: ext.isEmpty ? base : base + "." + ext), note: nil)
    }

    private func fetch(_ formats: [MediaFormat], _ choice: Quality, _ details: Details, in work: URL) async throws -> Outcome {
        if let ready = formats.compactMap(\.availableAt).max() {
            let wait = ready - Date().timeIntervalSince1970
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(min(wait + 0.5, 60) * 1e9)) }
        }
        await report(.downloading)

        // Sound is small next to the picture, so it gets the smaller share of the connections.
        let share = formats.count == 1 ? [settings.connections] : [max(1, settings.connections - 2), max(1, min(2, settings.connections / 2))]
        let jobs = zip(formats, share).map { format, connections in part(format, connections, details, in: work) }
        parts.with { $0 = jobs }
        var tracks: [(Int, StreamDownload.Track)] = []
        try await withThrowingTaskGroup(of: (Int, StreamDownload.Track).self) { group in
            for (n, job) in jobs.enumerated() {
                group.addTask {
                    switch job {
                    case .file(let download):
                        do { _ = try await download.run() } catch is HTTPDownload.IsWebPage { throw XDMError(.expired, "The server sent a web page instead of the video.") }
                        let file = Self.partFile(formats[n], in: work)
                        return (n, .init(inputs: [file], container: Container(sniffing: file), duration: details.info.duration ?? 0, missing: 0))
                    case .stream(let stream): return (n, try await stream.run())
                    case .external: fatalError("not used here")
                    }
                }
            }
            for try await track in group { tracks.append(track) }
        }
        return try await finish(tracks.sorted { $0.0 < $1.0 }.map(\.1), formats, choice, details, in: work)
    }

    private static func partFile(_ format: MediaFormat, in work: URL) -> URL { work.appendingPathComponent(Filename.sanitize("track-" + format.id)) }

    private func part(_ format: MediaFormat, _ connections: Int, _ details: Details, in work: URL) -> Part {
        let context = details.context(for: format), target = Self.partFile(format, in: work)
        switch format.transport {
        case .hls: return .stream(StreamDownload(source: .playlist(format.url), context: context, folder: target, connections: connections, limiter: limiter))
        case .fragments: return .stream(StreamDownload(source: .fragments(format.fragments ?? []), context: context, folder: target, connections: connections, limiter: limiter))
        default: return .file(HTTPDownload(url: format.url, context: context, part: target,
                                           options: .init(connections: connections, maximumRequest: format.maximumRequest), limiter: limiter))
        }
    }

    private func finish(_ tracks: [StreamDownload.Track], _ formats: [MediaFormat], _ choice: Quality, _ details: Details, in work: URL) async throws -> Outcome {
        /// Asked for last, because the name can change until then.
        func base() -> String { name.map(Self.removingMediaExtension) ?? Filename.sanitize(details.info.title) }
        let missing = tracks.reduce(0) { $0 + $1.missing }
        var note = missing > 0 ? "\(missing) \(missing == 1 ? "part was" : "parts were") missing on the server." : nil

        // A complete file in the right format needs no further work.
        let isOriginal = choice.isTrack || choice.kind == .video || choice.container == formats[0].ext && choice.container != "m4a"
        if tracks.count == 1, formats[0].transport == .file, isOriginal, !choice.isConverted {
            return .finished(try deliver(tracks[0].inputs[0], as: base() + "." + choice.container), note: note)
        }
        await report(.finishing)
        finishing.with { $0 = 0 }
        let output: FFmpeg.Output = choice.kind == .video ? .video(container: choice.container) : choice.isConverted ? .mp3 : .sound(container: choice.container)
        let expected = tracks.map(\.duration).max() ?? 0
        let result = try await FFmpeg(program: Helpers.requireFFmpeg()).run(
            tracks, to: work.appendingPathComponent("finished." + choice.container), as: output, codecs: formats.flatMap { [$0.video, $0.audio] }.compactMap { $0 },
            metadata: ["title": details.info.title, "artist": details.info.uploader ?? ""]) { [finishing] seconds in
                if expected > 0 { finishing.with { $0 = min(1, seconds / expected) } }
            }
        if expected > 10, result.seconds < expected * 0.9 {
            note = [note, "It plays for \(Format.clock(result.seconds)) instead of \(Format.clock(expected))."].compactMap { $0 }.joined(separator: " ")
        }
        return .finished(try deliver(result.file, as: base() + "." + result.file.pathExtension), note: note)
    }

    /// Hands the whole job to the tool that found it.
    private func external(_ want: Want, _ details: Details, in work: URL) async throws -> Outcome {
        guard details.tool != nil || probing.arguments[.ytdlp] != nil else { throw XDMError(.unsupported, "This kind of stream is not supported.") }
        var choice = try choose(want, details)
        await report(.resolved(details.info, choice))
        await report(.downloading)
        let progress = Locked(Errand.Progress())
        parts.with { $0 = [.external(progress)] }
        let tool = details.tool ?? .ytdlp, errand = Errand(tool, from: prober.toolbox, for: lookup, session: details.session, probing)
        if details.tool == nil { choice.id = "" } // the versions of a stream mean nothing to yt-dlp
        let working = name.map(Self.removingMediaExtension) ?? Filename.sanitize(details.info.title)
        let isFresh = details.created > Date().addingTimeInterval(-3600)
        let order = Errand.Order(choice: choice, folder: work.appendingPathComponent(tool.rawValue, isDirectory: true), name: working, connections: settings.connections,
                                 speedLimit: settings.speedLimit, notes: details.hasNotes && isFresh ? prober.notes(details.info.token) : nil)
        let (file, note) = try await errand.download(order) { new in progress.with { $0 = new } }
        if order.isWhole { return .finished(try deliver(file, as: name ?? working, category: .pictures), note: note) }
        // gallery-dl names files the way their site does, unless the user has a better idea.
        let ownName = tool == .gallery || name != item.name ? name.map { Self.removingMediaExtension($0) + "." + file.pathExtension } : nil
        return .finished(try deliver(file, as: ownName ?? file.lastPathComponent), note: note)
    }

    private static func removingMediaExtension(_ name: String) -> String {
        [.video, .music, .pictures].contains(Category(filename: name)) ? (name as NSString).deletingPathExtension : name
    }

    // MARK: Delivery

    /// A name chosen by the user or the browser.
    private var name: String? { goal.current.name }

    private static let delivery = NSLock()

    /// - Parameters:
    ///   - file: or a folder full of them.
    ///   - isSorted: put it into the folder for its kind, if that is what the user wants.
    private func deliver(_ file: URL, as name: String, category: Category? = nil, isSorted: Bool = true) throws -> URL {
        var folder = goal.current.folder
        if isSorted, settings.usesCategoryFolders, folder == settings.folder { folder.appendPathComponent((category ?? Category(filename: name)).folderName, isDirectory: true) }
        // Two downloads may finish at the same moment under the same name.
        Self.delivery.lock()
        defer { Self.delivery.unlock() }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = Filename.unique(Filename.sanitize(name), in: folder)
            try FileManager.default.moveItem(at: file, to: target)
            let isFolder = target.hasDirectoryPath || Errand.isFolder(target)
            try? FileManager.default.setAttributes([.posixPermissions: isFolder ? 0o755 : 0o644], ofItemAtPath: target.path)
            for file in isFolder ? Errand.files(in: target).map(\.url) : [target] { markAsDownloaded(file) }
            return target
        } catch { throw Self.cannotSave(to: folder, error) }
    }

    /// macOS guards some folders and disks. After a No to its question only the user can change that.
    private static func cannotSave(to folder: URL, _ error: Error) -> XDMError {
        var cause = error as NSError
        while let deeper = cause.userInfo[NSUnderlyingErrorKey] as? Error { cause = deeper as NSError }
        let isRefused = cause.domain == NSPOSIXErrorDomain && cause.code == Int(EPERM)
        return XDMError(.disk, "Could not save to \(folder.path): " + (isRefused
            ? "macOS does not let XDM use this folder. Change that in System Settings → Privacy & Security → Files & Folders, then try again."
            : error.localizedDescription))
    }

    /// Tells macOS where the file came from, so that Gatekeeper checks downloaded programs as usual.
    private func markAsDownloaded(_ file: URL) {
        #if os(macOS)
        var file = file, values = URLResourceValues()
        var quarantine: [String: Any] = [kLSQuarantineAgentNameKey as String: "XDM", kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String]
        if let page = item.page { quarantine[kLSQuarantineOriginURLKey as String] = page }
        values.quarantineProperties = quarantine
        try? file.setResourceValues(values)
        #endif
    }

    /// Parts are kept on the disk they will end up on, so that finishing is a rename and not a copy.
    static func workFolder(for item: Item) -> URL {
        if let parts = item.parts { return parts }
        let name = item.id.uuidString
        func device(_ url: URL) -> UInt64? {
            var url = url, info = stat()
            while stat(url.path, &info) != 0 {
                guard url.path != "/" else { return nil }
                url.deleteLastPathComponent()
            }
            return UInt64(truncatingIfNeeded: info.st_dev)
        }
        return device(item.folder) == device(Paths.parts) ? Paths.parts.appendingPathComponent(name, isDirectory: true)
            : item.folder.appendingPathComponent(".xdm-" + name, isDirectory: true)
    }

    // MARK: Progress

    var activity: Activity {
        struct Piece { var received: Int64, total: Int64?, fraction: Double?, segments: [Activity.Segment]? = nil }
        var a = Activity()
        a.finishing = finishing.current
        let pieces = parts.current.map { part -> Piece in
            switch part {
            case .file(let download):
                let p = download.progress, whole = Double(max(1, p.total ?? 1))
                a.connections += p.connections
                return Piece(received: p.received, total: p.total, fraction: p.total.map { $0 > 0 ? Double(p.received) / Double($0) : 1 }, segments: p.segments.map {
                    .init(start: Double($0.start) / whole, filled: Double($0.position) / whole, end: Double($0.end) / whole, isActive: $0.active)
                })
            case .stream(let stream):
                let p = stream.progress
                a.connections += p.connections
                if p.isLive { a.recorded = max(a.recorded ?? 0, p.seconds) } else { a.isEstimate = true }
                return Piece(received: p.received, total: p.isLive ? nil : p.total, fraction: p.fraction)
            case .external(let progress):
                let p = progress.current
                a.connections += 1
                a.files = p.files
                if p.isProcessing { a.finishing = a.finishing ?? 0 }
                return Piece(received: p.received, total: p.total, fraction: p.total.map { Double(p.received) / Double(max(1, $0)) })
            }
        }
        guard !pieces.isEmpty else { return a }
        a.received = pieces.reduce(0) { $0 + $1.received }
        if pieces.allSatisfy({ $0.total != nil }) { a.total = pieces.reduce(0) { $0 + $1.total! } }
        // Picture and sound share one bar, each as wide as its share of the bytes.
        var offset = 0.0, done = 0.0
        for piece in pieces {
            let width = a.total.map { $0 > 0 ? Double(piece.total!) / Double($0) : 1 } ?? 1 / Double(pieces.count)
            let whole = Activity.Segment(start: 0, filled: piece.fraction ?? 0, end: 1, isActive: true)
            for part in piece.segments ?? [whole] {
                a.segments.append(Activity.Segment(start: offset + part.start * width, filled: offset + part.filled * width,
                                                   end: offset + part.end * width, isActive: part.isActive))
            }
            done += (piece.fraction ?? 0) * width
            offset += width
        }
        if pieces.allSatisfy({ $0.fraction != nil }) { a.fraction = min(1, done) }
        return a
    }
}

extension Category {
    public var folderName: String {
        switch self {
        case .video: return "Videos"
        case .music: return "Music"
        case .pictures: return "Pictures"
        case .documents: return "Documents"
        case .programs: return "Programs"
        case .archives: return "Archives"
        case .other: return "Other"
        }
    }
}
