// How long does macOS take for the icon of a file type?
import AppKit
import UniformTypeIdentifiers
setvbuf(stdout, nil, _IONBF, 0)
for type in ["gz", "mp4", "zip", "pkg", "m4a", "mkv", "pdf"] {
    let start = Date(), icon = NSWorkspace.shared.icon(for: UTType(filenameExtension: type) ?? .data), got = Date()
    let image = NSImage(size: NSSize(width: 32, height: 32)); image.lockFocus(); icon.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32)); image.unlockFocus()
    print(type, String(format: "found in %.2f s, drawn in %.2f s", got.timeIntervalSince(start), Date().timeIntervalSince(got)))
}
