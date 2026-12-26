// A hand on the mouse and an eye on what is on the screen, for the experiments on the Mac test machine.
//   hand where "Google Chrome" "Developer mode"     prints the middle of the first element with that text
//   hand read "Google Chrome" "Address and search bar"    prints all its texts
//   hand tree Finder                                prints what can be seen, for finding out why something was not found
//   hand move X Y · hand click X Y · hand drag X1 Y1 X2 Y2
import AppKit
import ApplicationServices

let words = Array(CommandLine.arguments.dropFirst()), numbers = words.dropFirst().compactMap(Double.init)

func get(_ element: AXUIElement, _ name: String) -> AnyObject? {
    var value: AnyObject?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}
func frame(_ element: AXUIElement) -> CGRect? {
    guard let p = get(element, "AXPosition"), let s = get(element, "AXSize") else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p as! AXValue, .cgPoint, &point); AXValueGetValue(s as! AXValue, .cgSize, &size)
    return CGRect(origin: point, size: size)
}
func texts(_ element: AXUIElement) -> [String] {
    ["AXTitle", "AXDescription", "AXValue", "AXFilename", "AXHelp"].compactMap { get(element, $0) as? String }.filter { !$0.isEmpty }
}
/// Everything on the screen of one program, nearest first.
func walk(_ start: AXUIElement, limit: Int = 6000, _ visit: (AXUIElement, Int) -> Bool) {
    var queue = [(start, 0)], seen = 0
    while !queue.isEmpty, seen < limit {
        let (element, depth) = queue.removeFirst(); seen += 1
        if visit(element, depth) { return }
        for child in get(element, "AXChildren") as? [AXUIElement] ?? [] { queue.append((child, depth + 1)) }
    }
}
func program(_ name: String) -> AXUIElement {
    if !AXIsProcessTrusted() { fputs("(no permission to look at other programs)\n", stderr) }
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name || $0.executableURL?.lastPathComponent == name }) else { print("no such program: \(name)"); exit(1) }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    for key in ["AXManualAccessibility", "AXEnhancedUserInterface"] { AXUIElementSetAttributeValue(element, key as CFString, kCFBooleanTrue) }
    return element
}
var last = CGPoint.zero
func mouse(_ type: CGEventType, _ x: Double, _ y: Double, clicks: Int64 = 1) {
    let event = CGEvent(mouseEventSource: CGEventSource(stateID: .hidSystemState), mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)!
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    event.setIntegerValueField(.mouseEventDeltaX, value: Int64(x - last.x)); event.setIntegerValueField(.mouseEventDeltaY, value: Int64(y - last.y))
    event.post(tap: .cghidEventTap); last = CGPoint(x: x, y: y); usleep(12_000)
}

switch words.first {
case "where":
    let app = program(words[1]), end = Date() + 8
    while Date() < end {
        var found: CGRect?
        walk(app) { element, _ in
            guard texts(element).contains(words[2]), let f = frame(element), f.width > 2, f.height > 2 else { return false }
            if words.count > 3, get(element, "AXRole") as? String != words[3] { return false }
            found = f; return true
        }
        if let f = found { print(Int(f.midX), Int(f.midY)); exit(0) }
        usleep(300_000)
    }
    print("not found: \(words[2])"); exit(1)
case "read":
    walk(program(words[1])) { element, _ in
        let t = texts(element); guard t.contains(words[2]) else { return false }
        print(t.joined(separator: " | ")); return true
    }
case "tree":
    walk(program(words[1]), limit: 1500) { element, depth in
        let t = texts(element).joined(separator: " | ").prefix(90)
        if !t.isEmpty { print(String(repeating: " ", count: depth), get(element, "AXRole") as? String ?? "?", frame(element).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "", t) }
        return false
    }
case "move": for i in 0...8 { mouse(.mouseMoved, numbers[0] - 24 + Double(i) * 3, numbers[1]); usleep(25_000) }
case "click":
    mouse(.mouseMoved, numbers[0], numbers[1]); usleep(120_000)
    mouse(.leftMouseDown, numbers[0], numbers[1]); usleep(60_000); mouse(.leftMouseUp, numbers[0], numbers[1])
case "drag":
    let (x1, y1, x2, y2) = (numbers[0], numbers[1], numbers[2], numbers[3])
    mouse(.mouseMoved, x1, y1); usleep(200_000); mouse(.leftMouseDown, x1, y1); usleep(300_000)
    for i in 1...60 { mouse(.leftMouseDragged, x1 + (x2 - x1) * Double(i) / 60, y1 + (y2 - y1) * Double(i) / 60) }
    for i in 0...10 { mouse(.leftMouseDragged, x2 + Double(i % 2), y2); usleep(60_000) }
    mouse(.leftMouseUp, x2, y2)
default: print("?"); exit(2)
}
