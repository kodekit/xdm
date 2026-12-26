// Does macOS still draw icons, those of file types and those of apps? Everything that is drawn is looked at.
import AppKit
import UniformTypeIdentifiers
setvbuf(stdout, nil, _IONBF, 0)
var icons: [(String, () -> NSImage)] = ["zip", "mp4"].map { type in (type, { NSWorkspace.shared.icon(for: UTType(filenameExtension: type) ?? .data) }) }
for path in CommandLine.arguments.dropFirst() where FileManager.default.fileExists(atPath: path) {
    icons.append((URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent, { NSWorkspace.shared.icon(forFile: path) }))
}
var good = 0
for (name, find) in icons {
    let start = Date(), icon = find()
    for size in [32, 128, 256] {
        let map = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: map)
        icon.draw(in: NSRect(x: 0, y: 0, width: size, height: size)); NSGraphicsContext.restoreGraphicsState()
        let bytes = UnsafeBufferPointer(start: map.bitmapData!, count: map.bytesPerRow * size), colours = Set(stride(from: 0, to: bytes.count, by: 36).map { bytes[$0] }).count
        if colours > 3 { good += 1 }
        print(name, size, String(format: "%.2f s", Date().timeIntervalSince(start)), colours > 3 ? "drawn" : "EMPTY")
    }
}
print(good == icons.count * 3 ? "all icons are there" : "\(good) of \(icons.count * 3)")
