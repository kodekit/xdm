import Foundation

/// The kinds of files that a finished download can be turned into.
public enum Conversion: String, Codable, CaseIterable, Sendable {
    // Another kind of file with the same picture and sound in it. Nothing is lost, and it takes seconds.
    case mp4, mkv, mov
    case h264, hevc, av1, vvc, vp9, vp8, prores, dnxhr, mpeg4, mpeg2, wmv, theora, ffv1
    case mp3, aac, alac, flac, wav, aiff, opus, vorbis, ac3, eac3, dts, truehd, wma, mp2, wavpack, tta

    public enum Group: CaseIterable, Sendable {
        case container, video, sound
        public var name: String {
            switch self {
            case .container: return "Same Picture and Sound in Another File"
            case .video: return "Video"
            case .sound: return "Sound Only"
            }
        }
    }

    /// How to make one half of a file: what may stay as it is, by FFmpeg's names, and how the rest is encoded.
    private struct Encoding {
        var stays: Set<String>
        var make: [String]
        /// What has to happen to the sound before its encoder takes it.
        var filter: String?
    }

    private struct Recipe {
        var name: String, ext: String
        var picture: Encoding?
        var sound: Encoding?
        var options: [String] = []
    }

    private var recipe: Recipe {
        let fast = ["-movflags", "+faststart"], appleSound = Encoding(stays: ["aac", "alac", "ac3", "eac3"], make: ["-c:a", "aac", "-b:a", "192k"])
        let plainSound = Encoding(stays: ["pcm_s16le", "pcm_s24le"], make: ["-c:a", "pcm_s16le"])
        // These encoders only take some rates and arrangements of loudspeakers.
        func opus(_ stays: String...) -> Encoding { Encoding(stays: Set(stays), make: ["-c:a", "libopus", "-b:a", "160k"], filter: "aformat=channel_layouts=7.1|5.1|stereo|mono") }
        func vorbis(_ stays: String...) -> Encoding { Encoding(stays: Set(stays), make: ["-c:a", "libvorbis", "-q:a", "6"]) }
        func mp2(_ stays: String...) -> Encoding { Encoding(stays: Set(stays), make: ["-c:a", "mp2", "-b:a", "256k"], filter: "aformat=sample_rates=48000|44100|32000:channel_layouts=stereo") }
        let wma = Encoding(stays: ["wmav2"], make: ["-c:a", "wmav2", "-b:a", "192k"], filter: "aformat=sample_rates=48000|44100|32000|22050|16000|11025|8000:channel_layouts=stereo")
        func sound(_ name: String, _ ext: String, _ codec: String, _ make: [String], filter: String? = nil, options: [String] = []) -> Recipe {
            Recipe(name: name, ext: ext, sound: Encoding(stays: [codec], make: ["-c:a"] + make, filter: filter), options: options)
        }
        func video(_ name: String, _ ext: String, _ codec: String, _ make: [String], _ sound: Encoding, options: [String] = []) -> Recipe {
            Recipe(name: name, ext: ext, picture: Encoding(stays: [codec], make: ["-c:v"] + make), sound: sound, options: options)
        }
        switch self {
        case .mp4: return Recipe(name: "MP4", ext: "mp4", options: fast)
        case .mkv: return Recipe(name: "MKV", ext: "mkv")
        case .mov: return Recipe(name: "MOV", ext: "mov", options: fast)

        case .h264: return video("MP4 with H.264", "mp4", "h264", ["libx264", "-crf", "20", "-preset", "fast"], appleSound, options: fast)
        case .hevc: return video("MP4 with HEVC (H.265)", "mp4", "hevc", ["libx265", "-crf", "23", "-preset", "veryfast", "-x265-params", "log-level=error"], appleSound, options: fast)
        case .av1: return video("MP4 with AV1", "mp4", "av1", ["libsvtav1", "-crf", "30", "-preset", "8"], appleSound, options: fast)
        case .vvc: return video("MP4 with VVC (H.266)", "mp4", "vvc", ["libvvenc", "-qp", "32", "-preset", "faster"], appleSound, options: fast)
        case .vp9: return video("WebM with VP9", "webm", "vp9", ["libvpx-vp9", "-crf", "32", "-b:v", "0", "-row-mt", "1", "-cpu-used", "4"], opus("opus", "vorbis"))
        case .vp8: return video("WebM with VP8", "webm", "vp8", ["libvpx", "-crf", "10", "-b:v", "6M", "-cpu-used", "4"], vorbis("opus", "vorbis"))
        case .prores: return video("MOV with ProRes 422 HQ", "mov", "prores", ["prores_aw", "-profile:v", "3"], plainSound)
        case .dnxhr: return video("MOV with DNxHR HQ", "mov", "dnxhd", ["dnxhd", "-profile:v", "dnxhr_hq"], plainSound)
        case .mpeg4: return video("AVI with MPEG-4", "avi", "mpeg4", ["mpeg4", "-q:v", "3", "-tag:v", "xvid"], Encoding(stays: ["mp3", "ac3"], make: ["-c:a", "libmp3lame", "-q:a", "2"]))
        case .mpeg2: return video("MPG with MPEG-2", "mpg", "mpeg2video", ["mpeg2video", "-q:v", "3", "-maxrate", "40M", "-bufsize", "8M"], mp2("mp2", "ac3"), options: ["-f", "vob"])
        case .wmv: return video("WMV", "wmv", "wmv2", ["wmv2", "-q:v", "3"], wma)
        case .theora: return video("OGV with Theora", "ogv", "theora", ["libtheora", "-q:v", "8"], vorbis("vorbis"))
        case .ffv1: return video("MKV with FFV1, lossless", "mkv", "ffv1", ["ffv1", "-level", "3", "-slices", "16"], Encoding(stays: ["flac"], make: ["-c:a", "flac"]))

        case .mp3: return sound("MP3", "mp3", "mp3", ["libmp3lame", "-q:a", "2"], options: ["-id3v2_version", "3"])
        case .aac: return sound("M4A with AAC", "m4a", "aac", ["aac", "-b:a", "192k"], options: fast)
        case .alac: return sound("M4A with Apple Lossless", "m4a", "alac", ["alac"], options: fast)
        case .flac: return sound("FLAC", "flac", "flac", ["flac"])
        case .wav: return sound("WAV", "wav", "pcm_s16le", ["pcm_s16le"], options: ["-rf64", "auto"])
        case .aiff: return sound("AIFF", "aiff", "pcm_s16be", ["pcm_s16be"])
        case .opus: return Recipe(name: "Opus", ext: "opus", sound: opus("opus"))
        case .vorbis: return Recipe(name: "OGG with Vorbis", ext: "ogg", sound: vorbis("vorbis"))
        case .ac3: return sound("Dolby Digital (AC-3)", "ac3", "ac3", ["ac3"])
        case .eac3: return sound("Dolby Digital Plus (E-AC-3)", "eac3", "eac3", ["eac3"])
        case .dts: return sound("DTS", "dts", "dts", ["dca", "-strict", "-2"])
        case .truehd: return sound("Dolby TrueHD", "thd", "truehd", ["truehd", "-strict", "-2"])
        case .wma: return Recipe(name: "WMA", ext: "wma", sound: wma)
        case .mp2: return Recipe(name: "MP2", ext: "mp2", sound: mp2("mp2"))
        case .wavpack: return sound("WavPack", "wv", "wavpack", ["wavpack"], filter: "asetnsamples=4096:p=0") // it wants blocks of a certain size
        case .tta: return sound("True Audio (TTA)", "tta", "tta", ["tta"])
        }
    }

    public var name: String { recipe.name }
    public var ext: String { recipe.ext }
    public var group: Group { recipe.picture != nil ? .video : recipe.sound != nil ? .sound : .container }

    /// What makes sense for a file, going by its name.
    public static func choices(for file: URL) -> [(group: Group, formats: [Conversion])] {
        let isMusic = Category(filename: file.lastPathComponent) == .music, ext = file.pathExtension.lowercased()
        return Group.allCases.filter { !isMusic || $0 == .sound }.map { group in
            (group, allCases.filter { $0.group == group && !(group == .container && $0.ext == ext) })
        }
    }

    /// The small FFmpeg inside XDM is enough, unless the file has something unusual in it.
    fileprivate var isSimple: Bool { group == .container || [.mp3, .aac, .flac, .wav].contains(self) }
    /// Nothing of the sound is lost.
    private var isLossless: Bool { [.alac, .flac, .truehd, .wavpack, .tta, .ffv1].contains(self) }
    /// Can hold more than 8 bits for each dot of the picture, and the brightness of HDR.
    private var isDeep: Bool { [.hevc, .av1, .vvc, .prores].contains(self) }

    /// Makes HDR look right where there is only room for normal brightness.
    private static let dimming = "zscale=t=linear:npl=100,format=gbrpf32le,zscale=p=bt709,tonemap=hable:desat=0,zscale=t=bt709:m=bt709:r=tv"

    /// Tells FFmpeg to make this out of `file`. What fits already is copied, because every new encoding costs quality.
    func arguments(for file: MediaFile) throws -> [String] {
        let recipe = recipe
        func sound(_ tracks: [MediaFile.Track]) -> [String] {
            tracks.enumerated().flatMap { n, track -> [String] in
                guard let new = recipe.sound, !new.stays.contains(track.codec) else { return ["-c:a:\(n)", "copy"] }
                // The decoders of lossy sound calculate with more digits than there ever were.
                let filters = [isLossless && !track.isDeep ? "aformat=sample_fmts=s16|s16p" : nil, new.filter].compactMap { $0 }
                return (new.make + (filters.isEmpty ? [] : ["-filter:a", filters.joined(separator: ",")])).map {
                    $0.hasSuffix(":a") ? "\($0):\(n)" : track.isDeep ? $0.replacingOccurrences(of: "pcm_s16", with: "pcm_s24") : $0
                }
            }
        }
        var a: [String]
        if group == .sound {
            guard let first = file.sounds.first else { throw XDMError(.unsupported, "This file has no sound.") }
            a = ["-map", "0:a:0"] + sound([first])
            if ["mp3", "m4a", "flac"].contains(recipe.ext), let cover = file.tracks.filter({ $0.kind == .video }).firstIndex(where: \.isCover) {
                a += ["-map", "0:v:\(cover)", "-c:v", "copy", "-disposition:v", "attached_pic"]
            }
        } else {
            guard let picture = file.picture else { throw XDMError(.unsupported, "This file has no picture.") }
            a = ["-map", "0:V:0", "-map", "0:a?"] + sound(file.sounds)
            if let new = recipe.picture, !new.stays.contains(picture.codec) {
                a += new.make + (self == .hevc ? ["-tag:v", "hvc1"] : [])
                if self != .ffv1 { // which keeps every dot as it is, while the others divide the picture into squares of two by two
                    let dots = self == .prores ? "yuv422p10le" : self == .dnxhr ? "yuv422p" : isDeep && picture.isDeep ? "yuv420p10le" : "yuv420p"
                    a += ["-vf", (picture.isHDR && !isDeep ? Self.dimming + "," : "") + "pad=ceil(iw/2)*2:ceil(ih/2)*2,format=" + dots]
                }
            } else {
                a += ["-c:v", "copy"]
                if picture.codec == "hevc", ["mp4", "mov"].contains(recipe.ext) { a += ["-tag:v", "hvc1"] } // QuickTime insists on this name
            }
            a += subtitles(file)
        }
        return a + ["-map_metadata", "0"] + recipe.options
    }

    /// Text fits into most containers in one form or another, pictures of text only into Matroska.
    private func subtitles(_ file: MediaFile) -> [String] {
        guard let codec = ["mp4": "mov_text", "mov": "mov_text", "mkv": "copy", "webm": "webvtt"][recipe.ext] else { return [] }
        let texts = ["subrip", "ass", "ssa", "webvtt", "mov_text", "text"], pictures = ["hdmv_pgs_subtitle", "dvd_subtitle", "dvb_subtitle"]
        return file.tracks.filter { $0.kind == .text }.enumerated().filter { texts.contains($1.codec) || codec == "copy" && pictures.contains($1.codec) }.enumerated().flatMap { n, track in
            ["-map", "0:s:\(track.offset)", "-c:s:\(n)", codec == "copy" && track.element.codec == "mov_text" ? "srt" : codec]
        }
    }
}

/// What FFmpeg says about a file.
public struct MediaFile: Equatable, Sendable {
    public enum Kind: String, Sendable { case video = "Video", sound = "Audio", text = "Subtitle" }

    public struct Track: Equatable, Sendable {
        public var kind: Kind
        /// FFmpeg's name for the encoding, such as `h264`.
        public var codec: String
        /// Whatever else it says: `yuv420p(tv, bt709), 1920x1080, 952 kb/s, 29.97 fps`
        var details: String
        var isCover: Bool { kind == .video && details.contains("(attached pic)") }
        var isHDR: Bool { details.contains("smpte2084") || details.contains("arib-std-b67") }
        /// More than the usual 8 bits for a dot of the picture, or 16 for a moment of the sound.
        var isDeep: Bool { details.range(of: kind == .video ? #"p1[0-6][lb]e"# : #"\((24|32) bit\)"#, options: .regularExpression) != nil || kind == .sound && codec.contains("24") }

        private func part(_ pattern: String) -> String? { details.range(of: pattern, options: .regularExpression).map { String(details[$0]) } }

        /// `H.264 1920 × 1080, 29.97 fps`
        public var summary: String {
            let name = Codec(tag: codec).name
            switch kind {
            case .video: return name + (part(#"\d{2,5}x\d{2,5}"#).map { " " + $0.replacingOccurrences(of: "x", with: " × ") } ?? "") + (part(#"[\d.]+ fps"#).map { ", " + $0 } ?? "")
            case .sound: return name + (part(#"\d+(?= Hz)"#).flatMap { Double($0) }.map { String(format: " %g kHz", $0 / 1000) } ?? "") + (part(#"(?<=Hz, )[^,(]+"#).map { ", " + $0 } ?? "")
            case .text: return name
            }
        }
    }

    public var seconds: Double?
    public var tracks: [Track] = []

    public var picture: Track? { tracks.first { $0.kind == .video && !$0.isCover } }
    public var sounds: [Track] { tracks.filter { $0.kind == .sound } }
    private var heard: [Track] { [picture].compactMap { $0 } + sounds }
    public var summary: String { heard.prefix(4).map(\.summary).joined(separator: " + ") }
    /// `H.264 + AAC`
    var codecs: String { heard.map { Codec(tag: $0.codec).name }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " + ") }

    init(ffmpeg text: String) {
        for line in text.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if line.hasPrefix("Duration: ") {
                let clock = line.dropFirst(10).prefix { $0 != "," }.split(separator: ":").compactMap { Double($0) }
                if clock.count == 3 { seconds = clock[0] * 3600 + clock[1] * 60 + clock[2] }
            } else if line.hasPrefix("Stream #0:") {
                for kind in [Kind.video, .sound, .text] {
                    guard let start = line.range(of: ": \(kind.rawValue): ") else { continue }
                    let codec = line[start.upperBound...].prefix { $0.isLetter || $0.isNumber || $0 == "_" }
                    tracks.append(Track(kind: kind, codec: String(codec), details: String(line[start.upperBound...].dropFirst(codec.count))))
                }
            }
        }
    }

    static func read(_ file: URL, with ffmpeg: URL) async throws -> MediaFile {
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw XDMError(.disk, "“\(file.lastPathComponent)” is not there any more.") }
        return MediaFile(ffmpeg: try await Subprocess.run(ffmpeg, ["-hide_banner", "-nostdin", "-i", file.path]).errors)
    }
}

extension Toolbox {
    /// What is in a file, as far as the FFmpeg at hand understands it.
    public nonisolated func contents(of file: URL) async throws -> MediaFile { try await MediaFile.read(file, with: ffmpeg ?? Helpers.requireFFmpeg()) }

    /// FFmpeg did not get to the end. Another one may.
    private struct Stuck: Error { var reason: String }

    /// Turns `file` into `format`. The complete FFmpeg is installed for it if the small one is not enough.
    public func convert(_ file: URL, to format: Conversion, in folder: URL, onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        if ffmpeg == nil, format.isSimple {
            do { return try await convert(file, to: format, in: folder, with: Helpers.requireFFmpeg(), onProgress) } catch let stuck as Stuck { Log.debug("Small FFmpeg: \(stuck.reason)") }
        }
        do { return try await convert(file, to: format, in: folder, with: completeFFmpeg(), onProgress) } catch let stuck as Stuck {
            throw XDMError(.invalid, "The file could not be converted: \(stuck.reason)")
        }
    }

    private func convert(_ file: URL, to format: Conversion, in folder: URL, with ffmpeg: URL, _ onProgress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let contents = try await MediaFile.read(file, with: ffmpeg)
        guard !contents.tracks.isEmpty else { throw Stuck(reason: "It has no picture or sound that FFmpeg understands.") }
        // It gets all the power that nobody else wants.
        let target = folder.appendingPathComponent("converted." + format.ext), arguments = [
            "-n", "10", ffmpeg.path, "-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-nostats", "-progress", "pipe:1", "-i", file.path] + (try format.arguments(for: contents)) + [target.path]
        let result = try await Subprocess.run(URL(fileURLWithPath: "/usr/bin/nice"), arguments, environment: ["SVT_LOG": "1"]) { line in
            guard line.hasPrefix("out_time_us="), let done = Double(line.dropFirst(12)), let whole = contents.seconds, whole > 0 else { return }
            onProgress(max(0, min(1, done / 1e6 / whole)))
        }
        if result.status == 0 { return target }
        try? FileManager.default.removeItem(at: target)
        func says(_ texts: String...) -> Bool { texts.contains { result.errors.contains($0) } }
        if says("No space left") { throw XDMError.disk(ENOSPC) }
        if format.group == .container, says("not currently supported", "only supported in", "are supported for", "Could not find tag") {
            throw XDMError(.unsupported, "An \(format.name) file cannot hold \(contents.codecs). Please choose one of the formats under “\(Conversion.Group.video.name)”.")
        }
        // [libx264 @ 0x55ca] width not divisible by 2 (161x90)
        let reason = result.errors.split(whereSeparator: \.isNewline).first.map { $0.replacingOccurrences(of: #"^\[[^\]]*\] "#, with: "", options: .regularExpression) }
        throw Stuck(reason: reason ?? "FFmpeg stopped (\(result.status)).")
    }
}
