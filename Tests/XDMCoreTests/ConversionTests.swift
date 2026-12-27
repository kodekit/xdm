import XCTest
@testable import XDMCore

/// Turning finished files into other kinds.
final class ConversionTests: ManagerCase {
    override func tearDown() async throws {
        unsetenv("XDM_FFMPEG_FULL")
        try await super.tearDown()
    }

    private static let film = MediaFile(ffmpeg: """
        Input #0, matroska,webm, from 'film.mkv':
          Duration: 01:02:03.50, start: 0.000000, bitrate: 1045 kb/s
          Stream #0:0(eng): Video: hevc (Main 10), yuv420p10le(tv, bt2020nc/bt2020/smpte2084, progressive), 3840x2160 [SAR 1:1 DAR 16:9], 23.98 fps, 23.98 tbr, 1k tbn (default)
          Stream #0:1(eng): Audio: opus, 48000 Hz, 5.1, fltp (default)
          Stream #0:2(fre): Audio: aac (LC), 44100 Hz, stereo, fltp
          Stream #0:3(eng): Subtitle: ass (ssa) (default)
          Stream #0:4(eng): Subtitle: hdmv_pgs_subtitle (pgssub), 1920x1080
          Stream #0:5: Video: mjpeg (Baseline), yuvj420p(pc, bt470bg/unknown/unknown), 600x900 [SAR 1:1 DAR 2:3], 90k tbr, 90k tbn (attached pic)
        At least one output file must be specified
        """)
    private static let song = MediaFile(ffmpeg: """
          Duration: 00:03:00.00, start: 0.000000, bitrate: 968 kb/s
          Stream #0:0: Audio: flac, 96000 Hz, stereo, s32 (24 bit)
          Stream #0:1: Video: mjpeg (Baseline), yuvj420p(pc), 200x200 [SAR 1:1 DAR 1:1], 90k tbr, 90k tbn (attached pic)
        """)

    func testReadsWhatFFmpegSays() {
        XCTAssertEqual(Self.film.seconds, 3723.5)
        XCTAssertEqual(Self.film.summary, "HEVC 3840 × 2160, 23.98 fps + Opus 48 kHz, 5.1 + AAC 44.1 kHz, stereo")
        XCTAssertEqual(Self.film.codecs, "HEVC + Opus + AAC")
        XCTAssertEqual(Self.film.tracks.map(\.codec), ["hevc", "opus", "aac", "ass", "hdmv_pgs_subtitle", "mjpeg"])
        XCTAssertNil(Self.song.picture, "a cover is no film")
        XCTAssertEqual(Self.song.summary, "FLAC 96 kHz, stereo")
        XCTAssertEqual(MediaFile(ffmpeg: "x.txt: Invalid data found when processing input").tracks, [])
    }

    func testCopiesWhatFits() throws {
        func options(_ format: Conversion, _ file: MediaFile) throws -> String { try format.arguments(for: file).joined(separator: " ") }
        // The picture fits, one of the sounds does not. HEVC needs a name that QuickTime knows.
        let hevc = try options(.hevc, Self.film)
        XCTAssertTrue(hevc.hasPrefix("-map 0:V:0 -map 0:a? -c:a:0 aac -b:a:0 192k -c:a:1 copy -c:v copy -tag:v hvc1 -map 0:s:0 -c:s:0 mov_text"), hevc)
        XCTAssertEqual(try options(.mkv, Self.film), "-map 0:V:0 -map 0:a? -c:a:0 copy -c:a:1 copy -c:v copy -map 0:s:0 -c:s:0 copy -map 0:s:1 -c:s:1 copy -map_metadata 0")
        // HDR is only turned down where there is no room for it.
        XCTAssertTrue(try options(.h264, Self.film).contains("tonemap=hable:desat=0"))
        XCTAssertTrue(try options(.h264, Self.film).contains("format=yuv420p "))
        XCTAssertFalse(try options(.av1, Self.film).contains("tonemap"))
        XCTAssertTrue(try options(.av1, Self.film).contains("format=yuv420p10le"))
        XCTAssertFalse(try options(.ffv1, Self.film).contains("-vf"), "not a dot may change")
        // 24 bits stay 24 bits, and the cover comes along where it can.
        XCTAssertEqual(try options(.wav, Self.song), "-map 0:a:0 -c:a:0 pcm_s24le -map_metadata 0 -rf64 auto")
        XCTAssertEqual(try options(.alac, Self.song), "-map 0:a:0 -c:a:0 alac -map 0:v:0 -c:v copy -disposition:v attached_pic -map_metadata 0 -movflags +faststart")
        XCTAssertTrue(try options(.flac, Self.film).hasPrefix("-map 0:a:0 -c:a:0 flac -filter:a:0 aformat=sample_fmts=s16|s16p"), "lossy sound has no 24 bits")
        XCTAssertThrowsError(try options(.mp4, Self.song)) { XCTAssertEqual($0.localizedDescription, "This file has no picture.") }
        XCTAssertThrowsError(try options(.mp3, MediaFile(ffmpeg: "  Stream #0:0: Video: gif, bgra, 10x10")))
    }

    func testChoices() {
        let film = Conversion.choices(for: URL(fileURLWithPath: "/a/film.MP4")), song = Conversion.choices(for: URL(fileURLWithPath: "/a/song.flac"))
        XCTAssertEqual(film.map(\.group), [.container, .video, .sound])
        XCTAssertEqual(film[0].formats, [.mkv, .mov])
        XCTAssertEqual(song.map(\.group), [.sound])
        XCTAssertEqual(Set(Conversion.allCases.map(\.name)).count, Conversion.allCases.count)
        for format in Conversion.allCases { XCTAssertNotEqual(Category(filename: "x." + format.ext), .other, format.ext) }
    }

    private func add(_ name: String) async throws -> Item {
        server.file("/" + name, try Data(contentsOf: fixture("media/" + name)))
        await manager.add(item("/" + name))
        let done = try await result()
        XCTAssertEqual(done.state, .completed, done.error ?? "")
        return done
    }

    func testAFinishedDownload() async throws {
        await manager.update { $0.usesCategoryFolders = true }
        let clip = try await add("clip.mp4")
        XCTAssertTrue(clip.isConvertible)
        await manager.convert([clip.id], to: .mp3)
        try await wait { $0.count == 2 && [.completed, .failed].contains($0[0].state) }
        let song = manager.snapshot.items[0]
        XCTAssertEqual(song.file, downloads.appendingPathComponent("Videos/clip.mp3"), song.error ?? "")
        XCTAssertEqual(song.category, .music)
        XCTAssertTrue(song.summary().hasSuffix("Made from “clip.mp4”"), song.summary())
        let contents = try await manager.prober.toolbox.contents(of: song.file!)
        XCTAssertEqual(contents.codecs, "MP3")
        XCTAssertEqual(contents.seconds!, 6, accuracy: 0.1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: clip.file!.path), "the original stays")
        XCTAssertEqual(leftovers(), [])
        // Twice does not overwrite anything, and what cannot be converted is left alone.
        await manager.convert([clip.id, song.id], to: .mp3)
        try await wait { $0.count == 4 && $0.allSatisfy { $0.state == .completed } }
        XCTAssertEqual(manager.snapshot.items.prefix(2).map { $0.file!.lastPathComponent }.sorted(), ["clip (1).mp3", "clip (2).mp3"])
        await manager.add(item("/missing.mp4"))
        try await wait { $0[0].state == .failed }
        await manager.convert([manager.snapshot.items[0].id], to: .mp3)
        XCTAssertEqual(manager.snapshot.items.count, 5)
    }

    func testWhatDoesNotFit() async throws {
        let clip = try await add("clip.webm")
        await manager.convert([clip.id], to: .mov)
        try await wait { $0.count == 2 && $0[0].state == .failed }
        XCTAssertTrue(manager.snapshot.items[0].error!.hasPrefix("An MOV file cannot hold VP9"), manager.snapshot.items[0].error!)
        // Trying again after the file is gone.
        try FileManager.default.removeItem(at: clip.file!)
        await manager.resume([manager.snapshot.items[0].id])
        try await wait { $0[0].error?.contains("is not there any more") == true }
    }

    func testProgressAndPause() async throws {
        let clip = try await add("clip.mp4"), slow = scratch["slow/ffmpeg"], calls = scratch["calls"]
        try FileManager.default.createDirectory(at: slow.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("""
            #!/bin/sh
            case "$*" in *-progress*) ;; *) printf '  Duration: 00:01:00.00, x\\n  Stream #0:0: Video: h264, yuv420p, 10x10\\n' >&2; exit 1;; esac
            echo $$ >> '\(calls.path)'
            echo out_time_us=30000000
            if [ $(wc -l < '\(calls.path)') = 1 ]; then exec sleep 30; fi
            for last; do :; done; echo done > "$last"
            """.utf8).write(to: slow)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: slow.path)
        setenv("XDM_FFMPEG_FULL", slow.path, 1)
        await manager.convert([clip.id], to: .hevc)
        let id = manager.snapshot.items[0].id
        while manager.snapshot.activities[id]?.finishing != 0.5 || manager.snapshot.activities[id]?.secondsLeft == nil { try await Task.sleep(nanoseconds: 20_000_000) }
        let summary = manager.snapshot.items[0].summary(manager.snapshot.activities[id])
        XCTAssertTrue(summary.hasPrefix("Converting to MP4 with HEVC (H.265) · 50 % · ") && summary.hasSuffix(" left"), summary)
        await manager.pause([id])
        try await wait { $0[0].state == .paused }
        let process = pid_t(try String(contentsOf: calls, encoding: .utf8).trimmingCharacters(in: .newlines))!
        while kill(process, 0) == 0 { try await Task.sleep(nanoseconds: 20_000_000) }
        await manager.resume([id])
        try await wait { $0[0].state == .completed }
        XCTAssertEqual(manager.snapshot.items[0].file?.lastPathComponent, "clip (1).mp4")
    }

    /// Every format with the complete FFmpeg, if there is one: `XDM_FFMPEG_FULL=… swift test`.
    func testEveryFormat() async throws {
        guard let complete = Self.complete else { throw XCTSkip("needs the complete FFmpeg") }
        setenv("XDM_FFMPEG_FULL", complete, 1)
        // DNxHR does not go below 256 × 120.
        let source = scratch["source.mkv"], made = try await Subprocess.run(URL(fileURLWithPath: complete), [
            "-v", "error", "-nostdin", "-i", fixture("media/clip.mp4").path, "-vf", "scale=320:180", "-c:v", "libx264", "-c:a", "libopus", source.path])
        XCTAssertEqual(made.status, 0, made.errors)
        let toolbox = Toolbox(home: scratch["tools"]), names: [Conversion: String] = [
            .mp4: "H.264 + Opus", .mkv: "H.264 + Opus", .mov: "H.264 + AAC", .h264: "H.264 + AAC", .hevc: "HEVC + AAC", .av1: "AV1 + AAC", .vvc: "H.266 + AAC", .vp9: "VP9 + Opus", .vp8: "VP8 + Opus",
            .prores: "ProRes + PCM", .dnxhr: "DNXHD + PCM", .mpeg4: "MPEG-4 + MP3", .mpeg2: "MPEG-2 + MP2", .wmv: "WMV2 + WMAV2", .theora: "Theora + Vorbis", .ffv1: "FFV1 + FLAC", .mp3: "MP3", .aac: "AAC", .alac: "Apple Lossless",
            .flac: "FLAC", .wav: "PCM", .aiff: "PCM", .opus: "Opus", .vorbis: "Vorbis", .ac3: "Dolby Digital", .eac3: "Dolby Digital+", .dts: "DTS", .truehd: "Dolby TrueHD", .wma: "WMAV2", .mp2: "MP2", .wavpack: "WAVPACK", .tta: "TTA"]
        // MOV has no place for Opus, so that one starts from the original.
        let results = try await withThrowingTaskGroup(of: (Conversion, URL, MediaFile).self) { group in
            var open = Conversion.allCases[...], all: [(Conversion, URL, MediaFile)] = []
            func next() {
                guard let format = open.popFirst() else { return }
                let folder = scratch["out-" + format.rawValue]
                group.addTask {
                    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                    let file = try await toolbox.convert(format == .mov ? fixture("media/clip.mp4") : source, to: format, in: folder) { _ in }
                    return (format, file, try await toolbox.contents(of: file))
                }
            }
            for _ in 0..<4 { next() }
            while let one = try await group.next() { all.append(one); next() }
            return all
        }
        XCTAssertEqual(results.count, 32)
        for (format, file, contents) in results {
            XCTAssertEqual(contents.codecs, names[format], format.rawValue)
            XCTAssertEqual(file.pathExtension, format.ext)
            if format != .truehd { XCTAssertEqual(contents.seconds ?? 0, 6, accuracy: 0.2, format.rawValue) } // has no place for its length
        }
    }
    private static let complete = ProcessInfo.processInfo.environment["XDM_FFMPEG_FULL"]
}
