import Foundation

/// What a page or link offers, reduced to choices a person can make.
public struct MediaInfo: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public var title: String
        public var url: URL
        /// Position within a post that holds several videos; nil if the entry has an address of its own.
        public var index: Int?
        public var duration: Double?
        public var thumbnail: URL?
    }

    /// Refers to the details kept on disk, so that starting a download does not repeat the lookup.
    public var token: String
    public var url: URL
    public var title: String
    public var site: String
    public var uploader: String?
    public var duration: Double?
    public var thumbnail: URL?
    public var isLive = false
    public var qualities: [Quality] = []
    /// Filled instead of `qualities` for playlists and posts with several videos.
    public var entries: [Entry] = []
}

/// One row of the quality menu.
public struct Quality: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable { case video, audio }
    /// The formats it is made of, for example `299+140`, or `mp3:251`.
    public var id: String
    public var kind: Kind
    /// `1080p60`, `HD`, `M4A`
    public var label: String
    public var height: Int?
    public var container: String
    /// `H.264 + AAC`
    public var codecs: String
    public var bytes: Int64?
    public var isEstimate = false
    /// Another encoding of a resolution that is already listed.
    public var isAlternate = false
    public var isSilent = false

    /// The encoding of the picture, if QuickTime Player on an Intel Mac has no decoder for it.
    var codecOfOtherPlayers: String? { kind == .video ? ["VP8", "VP9", "AV1"].first(where: codecs.hasPrefix) : nil }
}

/// What to download when the exact choice is not known, for example for each video of a playlist.
public struct Want: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable { case video, m4a, mp3 }
    public var kind: Kind
    /// Best available if nil.
    public var height: Int?
    /// An exact choice from an earlier lookup.
    public var id: String?
    public init(_ kind: Kind = .video, height: Int? = nil, id: String? = nil) {
        self.kind = kind
        self.height = height
        self.id = id
    }
}

/// Which of several encodings to list first.
public enum Preference: String, Codable, CaseIterable, Sendable {
    /// H.264 in MP4, which every Mac plays.
    case compatible
    /// Whatever looks best for its size, usually VP9 or AV1.
    case efficient
}

/// One entry of yt-dlp's format list, reduced to what matters here.
struct MediaFormat: Codable, Equatable, Sendable {
    var id: String
    var url: URL
    var ext: String
    var proto: String
    var width: Int?
    var height: Int?
    var fps: Double?
    /// Kilobits per second.
    var bitrate: Double?
    /// Nil if unknown, `none` if there certainly is no such track.
    var videoCodec: String?
    var audioCodec: String?
    var size: Int64?
    var estimatedSize: Int64?
    var note: String?
    var isHDR = false
    var language: String?
    var languagePreference = -1
    var channels: Int?
    var headers: [String: String] = [:]
    var cookies: String?
    /// Largest range the server hands out at full speed.
    var maximumRequest: Int64?
    /// Some addresses only start working a few seconds after they are issued.
    var availableAt: Double?
    var fragments: [StreamDownload.Fragment]?
    /// Position in yt-dlp's list, which is sorted from worst to best.
    var order = 0

    init?(_ j: [String: Any], order: Int) {
        guard let id = j["format_id"] as? String, let url = (j["url"] as? String).flatMap(URL.init(string:)) else { return nil }
        func number(_ key: String) -> Double? { (j[key] as? NSNumber)?.doubleValue }
        self.id = id
        self.url = url
        self.order = order
        ext = j["ext"] as? String ?? ""
        proto = j["protocol"] as? String ?? url.scheme ?? ""
        width = number("width").map { Int(limiting: $0) }
        height = number("height").map { Int(limiting: $0) }
        fps = number("fps")
        bitrate = number("tbr")
        videoCodec = j["vcodec"] as? String
        audioCodec = j["acodec"] as? String
        size = number("filesize").map { Int64(limiting: $0) }
        estimatedSize = number("filesize_approx").map { Int64(limiting: $0) }
        note = j["format_note"] as? String
        if let range = j["dynamic_range"] as? String { isHDR = range != "SDR" }
        language = j["language"] as? String
        languagePreference = number("language_preference").map { Int(limiting: $0) } ?? -1
        channels = number("audio_channels").map { Int(limiting: $0) }
        headers = j["http_headers"] as? [String: String] ?? [:]
        cookies = j["cookies"] as? String
        maximumRequest = ((j["downloader_options"] as? [String: Any])?["http_chunk_size"] as? NSNumber)?.int64Value
        availableAt = number("available_at")
        if proto.hasPrefix("http_dash_segments") {
            let base = (j["fragment_base_url"] as? String).flatMap(URL.init(string:))
            fragments = (j["fragments"] as? [[String: Any]])?.compactMap { part in
                let address = (part["url"] as? String).flatMap(URL.init(string:))
                    ?? (part["path"] as? String).flatMap { URL(string: $0, relativeTo: base)?.absoluteURL }
                return address.map { .init(url: $0, duration: (part["duration"] as? NSNumber)?.doubleValue ?? 0) }
            }
        }
        // Audio without details (YouTube's spatial sound, PeerTube's "Audio_only") must not pass for a video.
        let saysAudio = "\(id) \(note ?? "")".range(of: "audio[ _-]?only", options: [.regularExpression, .caseInsensitive]) != nil
        if videoCodec == nil, audioCodec == nil, height == nil, saysAudio || ["m4a", "mp3", "aac", "opus", "ogg", "flac", "wav", "weba"].contains(ext) {
            videoCodec = "none"
        }
    }

    var hasVideo: Bool { videoCodec != "none" }
    /// Unknown counts as yes: a file that only calls itself "HD" has sound unless its header says otherwise.
    var hasAudio: Bool { audioCodec != "none" }
    var video: Codec.Family? { videoCodec.flatMap { $0 == "none" ? nil : Codec(tag: $0).family } }
    var audio: Codec.Family? { audioCodec.flatMap { $0 == "none" ? nil : Codec(tag: $0).family } }

    enum Transport { case file, hls, fragments, other }
    var transport: Transport {
        switch proto {
        case "http", "https": return .file
        case "m3u8", "m3u8_native": return .hls
        default: return fragments?.isEmpty == false ? .fragments : .other
        }
    }

    /// The number people know a resolution by. Portrait and wide-screen videos are named after the
    /// 16:9 frame they correspond to, the way the sites do it.
    var tier: Int? {
        if let note, let match = note.range(of: #"^\d{3,4}(?=p)"#, options: .regularExpression) { return Int(note[match]) }
        guard let height, height > 0 else { return nil }
        let short = min(width ?? height, height), long = max(width ?? height, height)
        let size = max(Double(short), width == nil ? 0 : Double(long) * 9 / 16)
        let nearest = [144, 240, 360, 480, 540, 720, 1080, 1440, 2160, 4320].min { abs(Double($0) - size) < abs(Double($1) - size) }!
        return abs(Double(nearest) - size) <= size * 0.08 ? nearest : Int(limiting: size.rounded())
    }

    /// Bytes, and whether that is a guess.
    func size(duration: Double?) -> (bytes: Int64, isEstimate: Bool)? {
        if let size { return (size, false) }
        if let estimatedSize { return (estimatedSize, true) }
        if let bitrate, let duration, duration > 0 { return (Int64(limiting: bitrate * 125 * duration), true) }
        return nil
    }
}

/// Turns a long list of formats into the short list a person wants to see.
struct FormatPicker {
    let formats: [MediaFormat]
    let duration: Double?
    var preference = Preference.compatible

    /// Formats only yt-dlp can fetch are offered if there is nothing else.
    init(formats: [MediaFormat], duration: Double?, preference: Preference = .compatible) {
        let own = formats.filter { $0.transport != .other }
        self.formats = own.isEmpty ? formats : own
        self.duration = duration
        self.preference = preference
    }

    static let mp3BitsPerSecond = 190_000.0

    func qualities() -> [Quality] {
        let videos = formats.filter(\.hasVideo)
        var rows: [Quality] = [], alternates: [Quality] = []

        for (tier, group) in Dictionary(grouping: videos, by: \.tier).sorted(by: { ($0.key ?? 0) > ($1.key ?? 0) }) {
            let ranked = group.sorted(by: better)
            guard tier != nil else {
                // Without a resolution the names are all there is to go by.
                var names: Set<String> = []
                rows += ranked.sorted { $0.order > $1.order }.map(row).filter { names.insert($0.label).inserted }
                continue
            }
            rows.append(row(ranked[0]))
            var seen: Set<String> = [variant(ranked[0])]
            for format in ranked.dropFirst() where seen.insert(variant(format)).inserted {
                var other = row(format)
                other.isAlternate = true
                alternates.append(other)
            }
        }
        return rows + audioRows() + alternates
    }

    private func variant(_ f: MediaFormat) -> String { "\(f.video?.rawValue ?? "h264")\(f.isHDR)" }

    /// The formats a choice consists of, video first.
    func formats(for quality: Quality) -> [MediaFormat] { Self.ids(quality.id).compactMap { id in formats.first { $0.id == id } } }

    static func ids(_ choice: String) -> [String] {
        (choice.firstIndex(of: ":").map { String(choice[choice.index(after: $0)...]) } ?? choice).components(separatedBy: "+")
    }

    static func select(_ want: Want, from qualities: [Quality]) -> Quality? {
        if let id = want.id, let exact = qualities.first(where: { $0.id == id }) { return exact }
        switch want.kind {
        case .m4a, .mp3:
            return qualities.first { $0.kind == .audio && $0.id.hasPrefix(want.kind.rawValue + ":") } ?? qualities.first { $0.kind == .audio }
        case .video:
            let videos = qualities.filter { $0.kind == .video && !$0.isAlternate }
            guard let height = want.height, !videos.isEmpty else { return videos.first ?? qualities.first }
            return videos.first { ($0.height ?? 0) <= height && $0.height != nil } ?? videos.last { $0.height != nil } ?? videos.first
        }
    }

    // MARK: Ranking

    private func better(_ a: MediaFormat, _ b: MediaFormat) -> Bool {
        let hasSound = !audios.isEmpty
        func key(_ f: MediaFormat) -> [Double] {
            [f.hasAudio || hasSound ? 0 : 1, f.isHDR ? 1 : 0, preference == .compatible ? codecRank(f.video) : 0, -(f.fps ?? 0).rounded(),
             preference == .efficient ? Double(-f.order) : 0, f.transport == .file ? 0 : f.transport == .fragments ? 1 : 2, -rate(f), Double(-f.order)]
        }
        return key(a).lexicographicallyPrecedes(key(b))
    }

    /// Size settles it where the site gives no bit rate.
    private func rate(_ f: MediaFormat) -> Double {
        f.bitrate ?? f.size.flatMap { size in duration.map { Double(size) / 125 / max($0, 1) } } ?? 0
    }

    private func codecRank(_ family: Codec.Family?) -> Double {
        switch family {
        case .h264, nil: return 0
        case .hevc: return 1
        case .vp9, .vp8: return 2 // Intel Macs decode VP9 in hardware, but not AV1
        case .av1: return 3
        default: return 4
        }
    }

    // MARK: Audio

    private var audios: [MediaFormat] { formats.filter { !$0.hasVideo && $0.hasAudio } }

    private func bestAudio(_ families: [Codec.Family]) -> MediaFormat? {
        func key(_ f: MediaFormat) -> [Double] {
            let isCompressed = f.id.lowercased().contains("drc") || f.note?.contains("DRC") == true
            return [f.audio.flatMap { families.firstIndex(of: $0) }.map(Double.init) ?? Double(families.count),
                    Double(-f.languagePreference), isCompressed ? 1 : 0, (f.channels ?? 2) > 2 ? 1 : 0,
                    f.transport == .file ? 0 : 1, -(f.bitrate ?? 0), Double(-f.order)]
        }
        return audios.min { key($0).lexicographicallyPrecedes(key($1)) }
    }

    /// The original language matters more than the codec, so other languages are out before codecs are compared.
    private func audio(for video: Codec.Family?) -> MediaFormat? {
        let top = audios.map(\.languagePreference).max()
        let picker = FormatPicker(formats: formats.filter { $0.hasVideo || $0.languagePreference == top }, duration: duration)
        switch video {
        case .vp9, .vp8: return picker.bestAudio([.opus, .vorbis, .aac])
        default: return picker.bestAudio([.aac, .mp3, .opus, .ac3, .eac3])
        }
    }

    private func audioRows() -> [Quality] {
        let source = audio(for: .h264)
        // Without a separate sound track it has to come out of a video, and all of that video must be fetched.
        // A middling one sounds as good as the largest at a fraction of the size.
        let withSound = formats.filter { $0.hasVideo && $0.hasAudio }.sorted { ($0.tier ?? 0, rate($0)) < ($1.tier ?? 0, rate($1)) }
        let loudest = source ?? withSound.first { ($0.tier ?? 0) >= 480 } ?? withSound.last
        guard let base = loudest else { return [] }
        var rows: [Quality] = []
        let size = source?.size(duration: duration).flatMap { $0.bytes > 0 ? $0 : nil }
        if base.audio == .aac || base.audio == nil {
            rows.append(Quality(id: "m4a:\(base.id)", kind: .audio, label: "M4A", container: "m4a", codecs: "AAC",
                                bytes: size?.bytes, isEstimate: size?.isEstimate ?? false))
        }
        let forMP3 = source.flatMap { _ in audio(for: .vp9) } ?? base
        rows.append(Quality(id: "mp3:\(forMP3.id)", kind: .audio, label: "MP3", container: "mp3", codecs: "MP3",
                            bytes: duration.map { Int64(limiting: $0 * Self.mp3BitsPerSecond / 8) }, isEstimate: true))
        return rows
    }

    // MARK: Rows

    private func row(_ video: MediaFormat) -> Quality {
        let sound = video.hasAudio ? nil : audio(for: video.video)
        let sizes = [video, sound].compactMap { $0?.size(duration: duration) }, isComplete = sizes.count == (sound == nil ? 1 : 2)
        let codecs = [video.video.map { _ in Codec(tag: video.videoCodec!).name }, (sound?.audioCodec ?? (video.hasAudio ? video.audioCodec : nil)).map { Codec(tag: $0).name }]
        return Quality(id: [video.id, sound?.id].compactMap { $0 }.joined(separator: "+"), kind: .video, label: label(video), height: video.tier,
                       container: container(video, sound), codecs: codecs.compactMap { $0 }.joined(separator: " + "),
                       bytes: isComplete ? sizes.reduce(0) { $0 + $1.bytes } : nil, isEstimate: sizes.contains { $0.isEstimate },
                       isSilent: !video.hasAudio && sound == nil)
    }

    private func label(_ f: MediaFormat) -> String {
        guard let tier = f.tier else {
            let name = f.id.lowercased()
            if ["hd", "sd"].contains(name) { return name.uppercased() }
            return f.note.flatMap { $0.count <= 20 ? $0 : nil } ?? (f.ext.isEmpty ? "Video" : f.ext.uppercased())
        }
        return "\(tier)p" + ((f.fps ?? 0) > 32 ? "\(Int(limiting: f.fps!.rounded()))" : "") + (f.isHDR ? " HDR" : "")
    }

    private func container(_ video: MediaFormat, _ sound: MediaFormat?) -> String {
        if sound == nil, video.transport == .file { return video.ext.isEmpty || video.ext == "unknown_video" ? "mp4" : video.ext }
        let v = video.video, a = sound == nil ? video.audio : sound?.audio
        if [.vp9, .vp8, .av1].contains(v), [.opus, .vorbis].contains(a) || a == nil && video.ext == "webm" { return "webm" }
        // Facebook's VP9 comes with AAC. Matroska would hold that too, but nothing on a new Mac opens it.
        let mp4Video: [Codec.Family?] = [.h264, .hevc, .av1, .vp9, .dolbyVision, nil], mp4Audio: [Codec.Family?] = [.aac, .mp3, .ac3, .eac3, nil]
        return mp4Video.contains(v) && mp4Audio.contains(a) ? "mp4" : "mkv"
    }
}
