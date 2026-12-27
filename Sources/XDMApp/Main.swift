import AppKit
import XDMCore

/// One app, two programs; see Window.swift in XDMCore. Whoever opens XDM gets the one in the background, which starts the other.
@main @MainActor
enum Main {
    private static let delegate: NSObject & NSApplicationDelegate = CommandLine.arguments.contains(WindowProcess.flag) ? Front() : Agent()

    static func main() {
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }
}
