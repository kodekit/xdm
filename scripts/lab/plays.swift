// plays FILE...: whether macOS itself (and so QuickTime Player) can play each file, tested by decoding the beginning
import AVFoundation
for path in CommandLine.arguments.dropFirst() {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path)), name = (path as NSString).lastPathComponent
    let done = DispatchSemaphore(value: 0)
    Task {
        var parts: [String] = []
        do {
            let playable = try await asset.load(.isPlayable), tracks = try await asset.load(.tracks), duration = try await asset.load(.duration).seconds
            for track in tracks where [.video, .audio].contains(track.mediaType) {
                let reader = try AVAssetReader(asset: asset), isVideo = track.mediaType == .video
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: isVideo ? [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA] : [AVFormatIDKey: kAudioFormatLinearPCM])
                guard reader.canAdd(output) else { parts.append("\(track.mediaType.rawValue): cannot read"); continue }
                reader.add(output)
                var n = 0
                if reader.startReading() { while n < 20, output.copyNextSampleBuffer() != nil { n += 1 } }
                parts.append("\(track.mediaType.rawValue): \(n > 0 ? "\(n) decoded" : "FAILS \(reader.error?.localizedDescription ?? "")")")
            }
            print("\(name.padding(toLength: 14, withPad: " ", startingAt: 0)) playable \(playable) \(String(format: "%.1f", duration)) s  \(parts.joined(separator: ", "))")
        } catch { print("\(name.padding(toLength: 14, withPad: " ", startingAt: 0)) NO: \(error.localizedDescription)") }
        done.signal()
    }
    if done.wait(timeout: .now() + 10) == .timedOut { print("\(name) hangs") }
}
