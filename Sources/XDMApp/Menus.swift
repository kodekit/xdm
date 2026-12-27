import AppKit
import XDMCore

@MainActor
enum MainMenu {
    static func make(_ list: ListController, show: @escaping (Screen) -> Void, runCommand: @escaping () -> Void) -> NSMenu {
        func command(_ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command, to target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title), item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            for item in items { menu.addItem(item) }
            item.submenu = menu
            return item
        }
        let convert = NSMenuItem(title: "Convert To", action: nil, keyEquivalent: "")
        convert.submenu = list.conversionMenu()
        let services = submenu("Services", []), delete = String(UnicodeScalar(UInt8(NSBackspaceCharacter)))
        let bar = NSMenu()
        bar.addItem(submenu("XDM", [
            NSMenuItem("About XDM") { about() }, .separator(), NSMenuItem("Settings…", key: ",") { show(.settings(.general)) }, .separator(), services, .separator(),
            command("Hide XDM", #selector(NSApplication.hide(_:)), "h"), command("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
            command("Show All", #selector(NSApplication.unhideAllApplications(_:))), .separator(), command("Quit XDM", #selector(NSApplication.terminate(_:)), "q"),
        ]))
        bar.addItem(submenu("File", [
            command("Add Download…", #selector(ListController.addDownload(_:)), "n", to: list), .separator(),
            command("Open", #selector(ListController.openSelected(_:)), "o", to: list), command("Show in Finder", #selector(ListController.revealSelected(_:)), "r", to: list), convert, .separator(),
            command("Properties", #selector(ListController.showProperties(_:)), "i", to: list), .separator(),
            command("Move File to Trash", #selector(ListController.trashSelected(_:)), delete, to: list), command("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ]))
        bar.addItem(submenu("Edit", [
            command("Undo", Selector(("undo:")), "z"), command("Redo", Selector(("redo:")), "z", [.command, .shift]), .separator(),
            command("Cut", #selector(NSText.cut(_:)), "x"), command("Copy", #selector(NSText.copy(_:)), "c"), command("Paste", #selector(NSText.paste(_:)), "v"),
            command("Select All", #selector(NSText.selectAll(_:)), "a"),
        ]))
        bar.addItem(submenu("Downloads", [
            command("Resume", #selector(ListController.resumeSelected(_:)), to: list), command("Pause", #selector(ListController.pauseSelected(_:)), to: list),
            command("Download Again", #selector(ListController.restartSelected(_:)), to: list), .separator(),
            command("Resume All", #selector(ListController.resumeAll(_:)), to: list), command("Pause All", #selector(ListController.pauseAll(_:)), ".", to: list), .separator(),
            command("Open Web Page", #selector(ListController.openPage(_:)), to: list), command("Get New Link from Web Page", #selector(ListController.fetchLink(_:)), to: list), .separator(),
            command("Remove from List", #selector(ListController.removeSelected(_:)), to: list),
            command("Clear Finished", #selector(ListController.clearFinished(_:)), "k", to: list),
        ]))
        bar.addItem(submenu("View", [command("Show or Hide Sidebar", #selector(NSSplitViewController.toggleSidebar(_:)), "s", [.command, .control])]))
        bar.addItem(submenu("Tools", [
            NSMenuItem("Run a Command…", key: "t", runCommand), .separator(),
            NSMenuItem("Tools and Formats…") { show(.settings(.tools)) }, NSMenuItem("Sign-ins…") { show(.settings(.signIns)) },
        ]))
        let window = submenu("Window", [
            command("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"), command("Zoom", #selector(NSWindow.performZoom(_:))), .separator(),
            NSMenuItem("Downloads", key: "0") { show(.list) }, .separator(), command("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))),
        ])
        bar.addItem(window)
        let help = submenu("Help", [NSMenuItem("Set Up Browser…") { show(.settings(.browser)) }])
        bar.addItem(help)
        NSApp.servicesMenu = services.submenu
        NSApp.windowsMenu = window.submenu
        NSApp.helpMenu = help.submenu
        return bar
    }

    private static func about() {
        let credits = NSMutableAttributedString(string: "Websites are read by yt-dlp (public domain), Lux (MIT), you-get (MIT) and gallery-dl (GPL 2).\nFFmpeg (LGPL 2.1) and LAME (LGPL 2) join and convert files.",
                                                attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
        let centered = NSMutableParagraphStyle()
        centered.alignment = .center
        credits.addAttribute(.paragraphStyle, value: centered, range: NSRange(location: 0, length: credits.length))
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }
}
