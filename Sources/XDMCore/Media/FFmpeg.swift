import Foundation

/// Joins, repackages and converts what the engines downloaded. Video is never re-encoded.
struct FFmpeg {
    enum Output: Equatable {
        /// Copies picture and sound into `container`.
        case video(container: String)
        /// Copies the sound.
        case sound(container: String)
        case mp3
    }

    let program: URL

    /// Writes `target`, or a Matroska file of the same name if the codecs do not fit the container that was asked for.
    /// - Parameters:
    ///   - tracks: the picture, or everything, first; separate sound second.
    ///   - codecs: what is inside, as far as that is known.
    ///   - onProgress: seconds written so far.
    /// - Returns: the file written and how many seconds it plays.
    func run(_ tracks: [StreamDownload.Track], to target: URL, as output: Output, codecs: [Codec.Family] = [], metadata: [String: String] = [:],
             onProgress: (@Sendable (Double) -> Void)? = nil) async throws -> (file: URL, seconds: Double) {
        do {
            return (target, try await write(tracks, to: target, output, codecs, metadata, onProgress))
        } catch let error as XDMError {
            let other: Output
            switch output {
            case .video(let container) where container != "mkv": other = .video(container: "mkv")
            case .sound(let container) where container != "mka": other = .sound(container: "mka")
            default: throw error
            }
            guard error.kind == .invalid else { throw error }
            let fallback = target.deletingPathExtension().appendingPathExtension(other == .video(container: "mkv") ? "mkv" : "mka")
            guard let seconds = try? await write(tracks, to: fallback, other, codecs, metadata, onProgress) else { throw error }
            return (fallback, seconds)
        }
    }

    private func write(_ tracks: [StreamDownload.Track], to target: URL, _ output: Output, _ codecs: [Codec.Family],
                       _ metadata: [String: String], _ onProgress: (@Sendable (Double) -> Void)?) async throws -> Double {
        var arguments = ["-hide_banner", "-nostdin", "-y", "-loglevel", "error", "-nostats", "-progress", "pipe:1"]
        var separateSound = false
        if tracks.count == 2, tracks.allSatisfy(\.isPlaylist) {
            // Opened as one stream so that the common clock of picture and sound is kept.
            arguments += Self.playlistOptions + ["-i", try Self.master(tracks[0].inputs[0], tracks[1].inputs[0]).path]
        } else {
            for track in tracks { arguments += try Self.input(track) }
            separateSound = tracks.count == 2
        }

        let sound = separateSound ? "1:a:0" : "0:a:0"
        switch output {
        case .video(let container):
            arguments += ["-map", "0:v:0?", "-map", separateSound ? sound : sound + "?", "-c", "copy"]
            if codecs.contains(.hevc), ["mp4", "mov"].contains(container) { arguments += ["-tag:v", "hvc1"] } // QuickTime insists on this name
            if ["mp4", "mov"].contains(container) { arguments += ["-movflags", "+faststart"] }
        case .sound(let container):
            arguments += ["-map", sound, "-c", "copy"]
            if container == "m4a" { arguments += ["-movflags", "+faststart", "-f", codecs.contains(.ac3) || codecs.contains(.eac3) ? "mp4" : "ipod"] }
            if container == "mka" { arguments += ["-f", "matroska"] }
        case .mp3:
            arguments += ["-map", sound, "-c:a", "libmp3lame", "-q:a", "2", "-id3v2_version", "3"]
        }
        for (key, value) in metadata.sorted(by: { $0.key < $1.key }) where !value.isEmpty { arguments += ["-metadata", "\(key)=\(value)"] }
        arguments.append(target.path)

        let seconds = Locked(0.0)
        let result = try await Subprocess.run(program, arguments) { line in
            guard line.hasPrefix("out_time_us="), let time = Double(line.dropFirst(12)) else { return }
            seconds.with { $0 = max($0, time / 1e6) }
            onProgress?(time / 1e6)
        }
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: target)
            let reason = result.errors.split(whereSeparator: \.isNewline).last.map(String.init) ?? "FFmpeg stopped (\(result.status))"
            throw reason.contains("No space left") ? XDMError(.disk, "The disk is full.") : XDMError(.invalid, "The downloaded parts could not be put together: \(reason)")
        }
        return seconds.current
    }

    /// The local playlist only names files in its own folder, so FFmpeg's extension checks have nothing to protect.
    private static let playlistOptions = ["-protocol_whitelist", "file,crypto,data", "-allowed_extensions", "ALL", "-extension_picky", "0", "-fflags", "+genpts"]

    private static func input(_ track: StreamDownload.Track) throws -> [String] {
        if track.isPlaylist { return playlistOptions + ["-i", track.inputs[0].path] }
        guard track.inputs.count > 1 else { return ["-i", track.inputs[0].path] }
        let list = track.inputs[0].deletingLastPathComponent().appendingPathComponent("runs.ffconcat")
        try Data(("ffconcat version 1.0\n" + track.inputs.map { "file '\($0.lastPathComponent)'\n" }.joined()).utf8).write(to: list)
        return ["-f", "concat", "-safe", "0", "-i", list.path]
    }

    private static func master(_ video: URL, _ audio: URL) throws -> URL {
        let url = video.deletingLastPathComponent().appendingPathComponent("both.m3u8")
        let text = """
        #EXTM3U
        #EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="sound",NAME="sound",DEFAULT=YES,AUTOSELECT=YES,URI="\(audio.path)"
        #EXT-X-STREAM-INF:BANDWIDTH=1000000,AUDIO="sound"
        \(video.path)

        """
        try Data(text.utf8).write(to: url)
        return url
    }
}
