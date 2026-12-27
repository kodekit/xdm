// A program can also be given by its process id.
// A hand on the mouse and an eye on what is on the screen, for the experiments on the Mac test machine.
//   hand where "Google Chrome" "Developer mode"     prints the middle of the first element with that text
//   hand read "Google Chrome" "Address and search bar"    prints all its texts
//   hand tree Finder                                prints what can be seen, for finding out why something was not found
//   hand press NotificationCenter Allow [XDM]       uses a button, or what an element offers under that name, if XDM is mentioned there
//   hand move X Y · hand click X Y · hand drop X Y
//   hand drag X1 Y1 X2 Y2 PROGRAM TEXT             lets go as soon as the program shows this text, or gives up properly
//   hand window XDM                                 prints the number of its largest window, for screencapture -l
//   hand display 960 540 2                          a screen of that many points with so many pixels per point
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
    if let pid = pid_t(name) { return AXUIElementCreateApplication(pid) }
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name || $0.executableURL?.lastPathComponent == name }) else { print("no such program: \(name)"); exit(1) }
    let element = AXUIElementCreateApplication(app.processIdentifier)
    for key in ["AXManualAccessibility", "AXEnhancedUserInterface"] { AXUIElementSetAttributeValue(element, key as CFString, kCFBooleanTrue) }
    return element
}
var last = CGPoint.zero
let source = CGEventSource(stateID: .hidSystemState)
func mouse(_ type: CGEventType, _ x: Double, _ y: Double, clicks: Int64 = 1) {
    let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: CGPoint(x: x, y: y), mouseButton: .left)!
    event.setIntegerValueField(.mouseEventClickState, value: clicks)
    event.setIntegerValueField(.mouseEventDeltaX, value: Int64(x - last.x)); event.setIntegerValueField(.mouseEventDeltaY, value: Int64(y - last.y))
    event.post(tap: .cghidEventTap); last = CGPoint(x: x, y: y); usleep(12_000)
}

switch words.first {
case "where":
    let app = program(words[1]), end = Date() + (Double(ProcessInfo.processInfo.environment["PATIENCE"] ?? "") ?? 8)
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
        print(t.joined(separator: " | "), get(element, "AXValue") as? Int ?? ""); return true
    }
case "tree":
    walk(program(words[1]), limit: 1500) { element, depth in
        let t = texts(element).joined(separator: " | ").prefix(90)
        var list: CFArray?
        let offers = AXUIElementCopyActionNames(element, &list) == .success ? (list as? [String] ?? []).filter { $0.hasPrefix("Name:") }.map { $0.dropFirst(5).prefix { $0 != "\n" } } : []
        if !t.isEmpty || !offers.isEmpty { print(String(repeating: " ", count: depth), offers.isEmpty ? "" : "offers \(offers.joined(separator: ", ")):", get(element, "AXRole") as? String ?? "?", frame(element).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "", t) }
        return false
    }
case "move": for i in 0...8 { mouse(.mouseMoved, numbers[0] - 24 + Double(i) * 3, numbers[1]); usleep(25_000) }
case "click":
    mouse(.mouseMoved, numbers[0], numbers[1]); usleep(120_000)
    mouse(.leftMouseDown, numbers[0], numbers[1]); usleep(60_000); mouse(.leftMouseUp, numbers[0], numbers[1])
case "drag":
    let (x1, y1, x2, y2) = (numbers[0], numbers[1], numbers[2], numbers[3])
    func hold(_ seconds: Double, _ x: Double, _ y: Double) {
        let end = Date() + seconds; var i = 0
        while Date() < end { mouse(.leftMouseDragged, x + Double(i % 2), y); usleep(30_000); i += 1 }
    }
    mouse(.mouseMoved, x1, y1); usleep(300_000); mouse(.leftMouseDown, x1, y1); usleep(500_000)
    // The Finder needs a while to begin a drag here. Letting go before it has begun leaves the thing hanging in the air.
    for i in 1...6 { mouse(.leftMouseDragged, x1 + Double(i) * 2, y1 + Double(i) * 2); usleep(40_000) }
    /// Pictures of dragged things are windows on a level of their own.
    func inTheAir() -> Int { (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter { $0["kCGWindowLayer"] as? Int == Int(CGWindowLevelForKey(.draggingWindow)) }.count }
    let begin = Date()
    func note(_ text: String) { print(String(format: "%.1f s: %@", Date().timeIntervalSince(begin), text)) }
    hold(1, x1 + 12, y1 + 12)
    while inTheAir() == 0, Date().timeIntervalSince(begin) < 10 { hold(0.3, x1 + 12, y1 + 12) }
    note("in the air: \(inTheAir())")
    for i in 1...40 { mouse(.leftMouseDragged, x1 + (x2 - x1) * Double(i) / 40, y1 + (y2 - y1) * Double(i) / 40); usleep(20_000) }
    nonisolated(unsafe) var isNoticed = false
    let app = program(words[5]), text = words[6]
    Thread.detachNewThread { while !isNoticed { walk(app) { element, _ in if texts(element).contains(text) { isNoticed = true }; return isNoticed }; usleep(200_000) } }
    while !isNoticed, Date().timeIntervalSince(begin) < 30 { hold(0.3, x2, y2) }
    note(isNoticed ? "the program shows: \(text)" : "the program has not noticed anything")
    if isNoticed { hold(0.6, x2, y2) } else {
        for down in [true, false] { CGEvent(keyboardEventSource: source, virtualKey: 53, keyDown: down)?.post(tap: .cghidEventTap); usleep(80_000) }
    }
    mouse(.leftMouseUp, x2, y2); usleep(1_500_000)
    note("still in the air: \(inTheAir())")
    exit(isNoticed ? 0 : 1)
case "drop": mouse(.leftMouseUp, numbers[0], numbers[1]); usleep(300_000)
case "press":
    var known: Set<String> = [], isDone = false
    walk(program(words[1])) { element, _ in
        var list: CFArray?
        guard AXUIElementCopyActionNames(element, &list) == .success, let names = list as? [String] else { return false }
        known.formUnion(names)
        if words.count > 3, !texts(element).joined(separator: " ").contains(words[3]) { return false }
        guard let action = names.first(where: { $0.contains("Name:\(words[2])\n") }) ?? (texts(element).contains(words[2]) && names.contains("AXPress") ? "AXPress" : nil) else { return false }
        isDone = AXUIElementPerformAction(element, action as CFString) == .success; if words.count > 3 { print("in: \(texts(element).joined(separator: " | "))") }; return true
    }
    print(isDone ? "pressed: \(words[2])" : "not pressed: \(words[2]); there is: \(known.sorted())"); exit(isDone ? 0 : 1)
case "window":
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    let own = all.compactMap { w -> (Int, Double)? in
        guard w["kCGWindowOwnerName"] as? String == words[1], w["kCGWindowLayer"] as? Int == 0, let n = w["kCGWindowNumber"] as? Int, let b = w["kCGWindowBounds"] as? [String: Double] else { return nil }
        return (n, b["Width"]! * b["Height"]!)
    }
    print(own.max { $0.1 < $1.1 }?.0 ?? 0)
case "display":
    let screen = CGMainDisplayID(), modes = CGDisplayCopyAllDisplayModes(screen, [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue!] as CFDictionary) as! [CGDisplayMode]
    print("has:", Set(modes.map { "\($0.width)x\($0.height)@\($0.pixelWidth / max($0.width, 1))" }).sorted().joined(separator: " "))
    guard let mode = modes.first(where: { Double($0.width) == numbers[0] && Double($0.height) == numbers[1] && Double($0.pixelWidth) == numbers[0] * numbers[2] }) else { print("no such mode"); exit(1) }
    var change: CGDisplayConfigRef?
    CGBeginDisplayConfiguration(&change); CGConfigureDisplayWithDisplayMode(change, screen, mode, nil)
    print("changed:", CGCompleteDisplayConfiguration(change, .forSession) == .success)
default: print("?"); exit(2)
}
