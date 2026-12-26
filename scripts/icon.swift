// Draws the app's icon in every size macOS asks for.   icon.swift DRAWING.svg FOLDER.iconset
import AppKit

let drawing = NSImage(contentsOfFile: CommandLine.arguments[1])!, folder = URL(fileURLWithPath: CommandLine.arguments[2])
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let side = size * scale
        let picture = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
        drawing.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        let file = folder.appendingPathComponent("icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png")
        try picture.representation(using: .png, properties: [:])!.write(to: file)
    }
}
