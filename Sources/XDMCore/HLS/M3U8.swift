import Foundation

/// Reads HLS playlists (RFC 8216).
public enum M3U8: Equatable, Sendable {
    case master(Master)
    case media(Media)

    public struct Variant: Equatable, Sendable {
        public var url: URL
        public var bandwidth: Int
        public var averageBandwidth: Int?
        public var width: Int?
        public var height: Int?
        public var frameRate: Double?
        public var codecs: [String]
        public var isHDR: Bool
        public var audioGroup: String?

        public var hasVideo: Bool { height != nil || codecs.contains { Codec(tag: $0).isVideo } || codecs.isEmpty }
    }

    /// An `EXT-X-MEDIA` entry that has a playlist of its own.
    public struct Rendition: Equatable, Sendable {
        public var type: String
        public var group: String
        public var name: String
        public var language: String?
        public var isDefault: Bool
        /// Nil when the rendition is already part of the variant's stream.
        public var url: URL?
    }

    public struct Master: Equatable, Sendable {
        public var variants: [Variant] = []
        public var renditions: [Rendition] = []
        public var usesDRM = false

        /// The sound that belongs to a variant when it is delivered separately.
        public func audio(for variant: Variant) -> Rendition? {
            guard let group = variant.audioGroup else { return nil }
            let candidates = renditions.filter { $0.type == "AUDIO" && $0.group == group }
            guard let best = candidates.first(where: \.isDefault) ?? candidates.first, best.url != nil, best.url != variant.url else { return nil }
            return best
        }
    }

    public struct Key: Hashable, Codable, Sendable {
        public var url: URL
        /// Nil means the segment's sequence number is used.
        public var iv: Data?
    }

    /// Initialization section for fragmented MP4.
    public struct Map: Hashable, Codable, Sendable {
        public var url: URL
        public var range: Range<Int64>?
        public var key: Key?
    }

    public struct Segment: Equatable, Sendable {
        public var url: URL
        public var duration: Double
        public var range: Range<Int64>?
        public var key: Key?
        public var map: Map?
        public var sequence: Int64
        public var startsDiscontinuity = false
    }

    public struct Media: Equatable, Sendable {
        public var segments: [Segment] = []
        public var targetDuration: Double = 6
        /// False for a live stream, whose playlist keeps growing.
        public var isComplete = false
        public var protection: Protection?

        public var duration: Double { segments.reduce(0) { $0 + $1.duration } }
    }

    public enum Protection: Equatable, Sendable {
        /// FairPlay, Widevine or PlayReady: the key only exists inside a protected player.
        case drm
        /// An encryption scheme that is not DRM but is not supported either.
        case unsupported(String)
    }

    public static func looksLikePlaylist(_ data: Data) -> Bool {
        String(decoding: data.prefix(1024), as: UTF8.self).trimmingCharacters(in: ignorable).hasPrefix("#EXTM3U")
    }

    private static let ignorable = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}"))

    /// - Parameter url: the address the playlist finally came from, which relative entries refer to.
    public static func parse(_ text: String, url: URL) throws -> M3U8 {
        guard text.prefix(1024).trimmingCharacters(in: ignorable).hasPrefix("#EXTM3U") else {
            throw XDMError(.invalid, "The server did not return a valid HLS playlist.")
        }
        var parser = Parser(base: url)
        // Swift treats CRLF as one character that `isNewline` matches, so every line ending works here.
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.trimmingCharacters(in: ignorable)
            if !line.isEmpty { try parser.read(line) }
        }
        return parser.isMaster ? .master(parser.master) : .media(parser.media)
    }

    private struct Parser {
        let base: URL
        var master = Master(), media = Media(), isMaster = false
        private var variables: [String: String] = [:]
        private var pendingVariant: [String: String]?
        private var duration: Double?
        private var byteRange: String?
        private var nextOffset: [URL: Int64] = [:]
        private var key: Key?
        /// Set when the segments that follow can only be played by a protected player, or not at all.
        private var obstacle: Protection?
        /// All KEY tags between two segments belong together and replace the earlier ones.
        private var startsKeyGroup = true
        private var map: Map?
        private var sequence: Int64 = 0
        private var discontinuity = false
        private var isGap = false

        init(base: URL) { self.base = base }

        mutating func read(_ line: String) throws {
            guard line.hasPrefix("#") else { return try entry(expand(line)) }
            guard line.hasPrefix("#EXT") else { return } // comment
            let colon = line.firstIndex(of: ":")
            let tag = colon.map { String(line[..<$0]) } ?? line
            let value = colon.map { expand(String(line[line.index(after: $0)...])) } ?? ""

            switch tag {
            case "#EXTINF":
                duration = Self.seconds(value.prefix { $0 != "," }.trimmingCharacters(in: .whitespaces)) ?? 0
            case "#EXT-X-TARGETDURATION":
                media.targetDuration = Self.seconds(value) ?? media.targetDuration
            case "#EXT-X-MEDIA-SEQUENCE":
                sequence = min(max(0, Int64(value) ?? 0), 1 << 50)
            case "#EXT-X-ENDLIST":
                media.isComplete = true
            case "#EXT-X-DISCONTINUITY":
                discontinuity = true
            case "#EXT-X-GAP":
                isGap = true
            case "#EXT-X-BYTERANGE":
                byteRange = value
            case "#EXT-X-KEY":
                try readKey(M3U8.attributes(value))
            case "#EXT-X-SESSION-KEY":
                if M3U8.isDRM(M3U8.attributes(value)) { master.usesDRM = true }
            case "#EXT-X-MAP":
                let a = M3U8.attributes(value)
                guard let url = resolve(a["URI"]) else { return }
                map = Map(url: url, range: a["BYTERANGE"].flatMap { range($0, of: url, continuing: false) }, key: key)
            case "#EXT-X-STREAM-INF":
                isMaster = true
                pendingVariant = M3U8.attributes(value)
            case "#EXT-X-MEDIA":
                isMaster = true
                let a = M3U8.attributes(value)
                master.renditions.append(Rendition(
                    type: a["TYPE"] ?? "", group: a["GROUP-ID"] ?? "", name: a["NAME"] ?? "", language: a["LANGUAGE"],
                    isDefault: a["DEFAULT"] == "YES", url: resolve(a["URI"])))
            case "#EXT-X-DEFINE":
                let a = M3U8.attributes(value)
                if let name = a["NAME"] {
                    variables[name] = a["VALUE"] ?? ""
                } else if let name = a["QUERYPARAM"] {
                    variables[name] = URLComponents(url: base, resolvingAgainstBaseURL: true)?.queryItems?.first { $0.name == name }?.value ?? ""
                }
            default: break
            }
        }

        private mutating func entry(_ line: String) throws {
            guard let url = resolve(line) else { return }
            if let a = pendingVariant {
                pendingVariant = nil
                let size = (a["RESOLUTION"] ?? "").lowercased().split(separator: "x").compactMap { Int($0) }
                master.variants.append(Variant(
                    url: url, bandwidth: a["BANDWIDTH"].flatMap { Int($0) } ?? 0, averageBandwidth: a["AVERAGE-BANDWIDTH"].flatMap { Int($0) },
                    width: size.count == 2 ? size[0] : nil, height: size.count == 2 ? size[1] : nil,
                    frameRate: a["FRAME-RATE"].flatMap { Double($0) },
                    codecs: (a["CODECS"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
                    isHDR: ["PQ", "HLG"].contains(a["VIDEO-RANGE"] ?? ""), audioGroup: a["AUDIO"]))
                return
            }
            // A plain list of addresses, without EXTINF, is still a playlist to some servers.
            let range = byteRange.flatMap { self.range($0, of: url, continuing: true) }
            startsKeyGroup = true
            if key == nil, let obstacle, media.protection != .drm { media.protection = obstacle }
            if !isGap {
                media.segments.append(Segment(url: url, duration: duration ?? 0, range: range, key: key, map: map,
                                              sequence: sequence, startsDiscontinuity: discontinuity))
                discontinuity = false
            }
            sequence += 1
            duration = nil
            byteRange = nil
            isGap = false
        }

        private mutating func readKey(_ a: [String: String]) throws {
            if startsKeyGroup {
                key = nil
                obstacle = nil
                startsKeyGroup = false
            }
            let method = a["METHOD"] ?? "NONE"
            if method == "NONE" { return }
            // Keys for several systems may be listed side by side; an ordinary one among them is enough.
            if M3U8.isDRM(a) { obstacle = .drm; return }
            guard method == "AES-128" else { obstacle = obstacle ?? .unsupported(method); return }
            guard let url = resolve(a["URI"]) else { throw XDMError(.invalid, "The playlist's encryption key has no address.") }
            key = Key(url: url, iv: a["IV"].flatMap(Data.init(hex:)))
        }

        private static func seconds(_ text: String) -> Double? {
            Double(text).flatMap { $0 >= 0 && $0 < 86_400 ? $0 : nil }
        }

        /// Reads `length[@offset]`. Without an offset, a segment follows on from the previous one in the same file.
        private mutating func range(_ text: String, of url: URL, continuing: Bool) -> Range<Int64>? {
            let parts = text.split(separator: "@")
            guard let length = parts.first.flatMap({ Int64($0.trimmingCharacters(in: .whitespaces)) }), length > 0 else { return nil }
            let start = parts.count > 1 ? Int64(parts[1].trimmingCharacters(in: .whitespaces)) ?? 0 : continuing ? nextOffset[url] ?? 0 : 0
            let (end, overflow) = start.addingReportingOverflow(length)
            guard start >= 0, !overflow else { return nil }
            if continuing { nextOffset[url] = end }
            return start..<end
        }

        private func resolve(_ text: String?) -> URL? {
            guard let text, !text.isEmpty else { return nil }
            // Unescaped spaces and the like are common enough to be worth repairing.
            let url = URL(string: text, relativeTo: base) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed)
                .flatMap { URL(string: $0, relativeTo: base) }
            return url?.absoluteURL
        }

        private func expand(_ text: String) -> String {
            guard !variables.isEmpty, text.contains("{$") else { return text }
            return variables.reduce(text) { $0.replacingOccurrences(of: "{$\($1.key)}", with: $1.value) }
        }
    }

    static func isDRM(_ key: [String: String]) -> Bool {
        let method = key["METHOD"] ?? "NONE", format = (key["KEYFORMAT"] ?? "identity").lowercased()
        return method != "NONE" && (format != "identity" || key["URI"]?.lowercased().hasPrefix("skd:") == true)
    }

    /// Splits `A=1,B="x,y",C=z`.
    static func attributes(_ text: String) -> [String: String] {
        var result: [String: String] = [:], name = "", value = "", inValue = false, quoted = false
        func store() {
            let key = name.trimmingCharacters(in: .whitespaces)
            if !key.isEmpty { result[key] = value.trimmingCharacters(in: .whitespaces) }
        }
        for ch in text {
            if ch == "\"" { quoted.toggle(); continue }
            if ch == ",", !quoted { store(); name = ""; value = ""; inValue = false; continue }
            if ch == "=", !inValue { inValue = true; continue }
            if inValue { value.append(ch) } else { name.append(ch) }
        }
        store()
        return result
    }
}

/// What a codec tag such as `avc1.640028` stands for.
public struct Codec: Equatable, Sendable {
    public let tag: String
    public init(tag: String) { self.tag = tag.lowercased() }

    public enum Family: String, Sendable {
        case h264, hevc, vvc, av1, vp9, vp8, dolbyVision, mpeg4, mpeg2, theora, prores
        case aac, opus, vorbis, mp3, mp2, ac3, eac3, ac4, dts, truehd, flac, alac, pcm, other
    }

    public var family: Family {
        let prefixes: [(String, Family)] = [
            ("avc", .h264), ("h264", .h264), ("hvc1", .hevc), ("hev1", .hevc), ("hevc", .hevc), ("h265", .hevc),
            ("vvc", .vvc), ("vvi1", .vvc), ("h266", .vvc), ("dvh1", .dolbyVision), ("dvhe", .dolbyVision), ("av01", .av1), ("av1", .av1), ("vp09", .vp9), ("vp9", .vp9), ("vp08", .vp8), ("vp8", .vp8),
            ("mp4a.40.34", .mp3), ("mp4a.6b", .mp3), ("mp4a.69", .mp3), ("mp4a", .aac), ("aac", .aac), ("opus", .opus), ("vorbis", .vorbis),
            ("mp3", .mp3), ("mp2", .mp2), ("ec-3", .eac3), ("eac3", .eac3), ("ac-3", .ac3), ("ac3", .ac3), ("ac-4", .ac4), ("flac", .flac), ("alac", .alac),
            ("dts", .dts), ("mlpa", .truehd), ("truehd", .truehd), ("pcm", .pcm), ("lpcm", .pcm),
            ("mp4v", .mpeg4), ("mpeg4", .mpeg4), ("xvid", .mpeg4), ("divx", .mpeg4), ("mpeg2", .mpeg2), ("theora", .theora), ("prores", .prores),
        ]
        return prefixes.first { tag.hasPrefix($0.0) }?.1 ?? .other
    }

    public var isVideo: Bool { [.h264, .hevc, .vvc, .av1, .vp9, .vp8, .dolbyVision, .mpeg4, .mpeg2, .theora, .prores].contains(family) }

    public var name: String {
        switch family {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        case .av1: return "AV1"
        case .vp9: return "VP9"
        case .vp8: return "VP8"
        case .dolbyVision: return "Dolby Vision"
        case .aac: return "AAC"
        case .opus: return "Opus"
        case .vorbis: return "Vorbis"
        case .mp3: return "MP3"
        case .ac3: return "Dolby Digital"
        case .eac3: return "Dolby Digital+"
        case .flac: return "FLAC"
        case .vvc: return "H.266"
        case .mpeg4: return "MPEG-4"
        case .mpeg2: return "MPEG-2"
        case .theora: return "Theora"
        case .prores: return "ProRes"
        case .mp2: return "MP2"
        case .ac4: return "Dolby AC-4"
        case .dts: return "DTS"
        case .truehd: return "Dolby TrueHD"
        case .alac: return "Apple Lossless"
        case .pcm: return "PCM"
        case .other: return tag.uppercased()
        }
    }
}

extension Data {
    /// Reads `0x…` or plain hexadecimal, left-padded with zeros to 16 bytes as an IV requires.
    init?(hex text: String) {
        var digits = text.lowercased()
        if digits.hasPrefix("0x") { digits.removeFirst(2) }
        guard !digits.isEmpty, digits.count <= 32, digits.allSatisfy(\.isHexDigit) else { return nil }
        digits = String(repeating: "0", count: 32 - digits.count) + digits
        var bytes: [UInt8] = [], index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            bytes.append(UInt8(digits[index..<next], radix: 16)!)
            index = next
        }
        self.init(bytes)
    }

    /// A segment's sequence number as the IV used when the playlist gives none.
    init(sequenceIV sequence: Int64) {
        self.init(count: 8)
        Swift.withUnsafeBytes(of: sequence.bigEndian) { append(contentsOf: $0) }
    }
}
