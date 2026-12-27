// A small window with something to drag, instead of the Finder. Says what becomes of the drag.
//   dragsource PATH
import AppKit

func say(_ text: String) { print("   source: \(text)"); fflush(stdout) }

final class Thing: NSView, NSDraggingSource {
    var file = URL(fileURLWithPath: "/"), isDragging = false, moves = 0
    override func draw(_ dirtyRect: NSRect) { NSColor.systemBlue.setFill(); bounds.fill() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { say("mouse down") }
    override func mouseDragged(with event: NSEvent) {
        guard !isDragging else { return }
        isDragging = true; moves = 0
        let item = NSDraggingItem(pasteboardWriter: file as NSURL)
        item.setDraggingFrame(NSRect(x: 70, y: 70, width: 60, height: 60), contents: NSImage(size: NSSize(width: 60, height: 60), flipped: false) { NSColor.systemOrange.setFill(); $0.fill(); return true })
        say("the drag begins"); beginDraggingSession(with: [item], event: event, source: self)
    }
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { [.copy, .link, .generic] }
    func draggingSession(_ session: NSDraggingSession, movedTo point: NSPoint) { moves += 1 }
    func draggingSession(_ session: NSDraggingSession, endedAt point: NSPoint, operation: NSDragOperation) {
        say("ended at \(Int(point.x)),\(Int(point.y)) after \(moves) moves: \(operation.isEmpty ? "nobody took it" : "taken (operation \(operation.rawValue))")"); isDragging = false
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let screen = NSScreen.main!.frame, window = NSWindow(contentRect: NSRect(x: 100, y: screen.height - 400, width: 200, height: 200), styleMask: [.titled], backing: .buffered, defer: false)
let thing = Thing(frame: NSRect(x: 0, y: 0, width: 200, height: 200)); thing.file = URL(fileURLWithPath: CommandLine.arguments[1])
window.contentView = thing; window.level = .floating; window.title = "source"; window.orderFrontRegardless()
say("offers \(thing.file.path); its middle is at 200 300")
DispatchQueue.main.asyncAfter(deadline: .now() + 100) { say("end"); exit(0) }
app.run()
