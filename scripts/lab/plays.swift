// Can macOS itself play these files? Asks the framework that QuickTime Player and Quick Look use, and takes a frame out.
import AppKit
import AVFoundation

for path in CommandLine.arguments.dropFirst() {
    let asset = AVURLAsset(url: URL(fileURLWithPath: path)), name = (path as NSString).lastPathComponent
    let playable = (try? await asset.load(.isPlayable)) ?? false, tracks = (try? await asset.load(.tracks)) ?? []
    var kinds: [String] = []
    for track in tracks {
        let code = try? await track.load(.formatDescriptions).first.map { CMFormatDescriptionGetMediaSubType($0) }
        let text = code.map { c in String([24, 16, 8, 0].map { Character(UnicodeScalar(UInt8(c >> $0 & 0xff))) }) } ?? "?"
        kinds.append("\(track.mediaType.rawValue):\(text):\((try? await track.load(.isDecodable)) == true ? "decodable" : "not decodable")")
    }
    let generator = AVAssetImageGenerator(asset: asset)
    let frame: String
    do { let image = try await generator.image(at: CMTime(seconds: 1, preferredTimescale: 600)).image; frame = "frame \(image.width)x\(image.height)" } catch { frame = "no frame (\((error as NSError).code))" }
    let opens = NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: path))?.deletingPathExtension().lastPathComponent ?? "nothing"
    print("\(name): \(playable ? "playable" : "not playable"), \(frame), \(kinds.joined(separator: " ")), opens with \(opens)")
}
