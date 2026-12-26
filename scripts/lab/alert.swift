// How long until a question is on the screen? With the icon macOS finds for the app, or with one read from a file.
import AppKit
setvbuf(stdout, nil, _IONBF, 0)
NSApplication.shared.setActivationPolicy(.regular)
let start = Date(), alert = NSAlert()
alert.messageText = "A question"
if CommandLine.arguments.count > 1 { alert.icon = NSImage(contentsOfFile: CommandLine.arguments[1]) }
print(String(format: "made after %.2f s", Date().timeIntervalSince(start)))
let timer = Timer(timeInterval: 0.02, repeats: true) { _ in
    guard alert.window.isVisible else { return }
    print(String(format: "on the screen after %.2f s", Date().timeIntervalSince(start)))
    exit(0)
}
RunLoop.main.add(timer, forMode: .common)
RunLoop.main.add(timer, forMode: .modalPanel)
alert.runModal()
