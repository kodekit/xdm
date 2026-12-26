import Foundation

/// Tells the installed browsers where to find `xdm-host`, and that only XDM's own extension may start it.
public enum Browsers {
    public static let hostName = "com.kodekit.xdm"
    /// Follows from the `key` in the extension's manifest.
    public static let extensionID = "calnkgodbbfhkomkpfcnbaoconciehdb"

    /// Every browser built on Chromium looks for the registration in its own folder.
    public struct Browser { public let name: String, bundle: String, folder: String }
    #if os(macOS)
    public static let known = [
        Browser(name: "Google Chrome", bundle: "com.google.Chrome", folder: "Google/Chrome"),
        Browser(name: "Google Chrome Beta", bundle: "com.google.Chrome.beta", folder: "Google/Chrome Beta"),
        Browser(name: "Google Chrome Dev", bundle: "com.google.Chrome.dev", folder: "Google/Chrome Dev"),
        Browser(name: "Google Chrome Canary", bundle: "com.google.Chrome.canary", folder: "Google/Chrome Canary"),
        Browser(name: "Google Chrome for Testing", bundle: "com.google.chrome.for.testing", folder: "Google/ChromeForTesting"),
        Browser(name: "Chromium", bundle: "org.chromium.Chromium", folder: "Chromium"),
        Browser(name: "Microsoft Edge", bundle: "com.microsoft.edgemac", folder: "Microsoft Edge"),
        Browser(name: "Brave", bundle: "com.brave.Browser", folder: "BraveSoftware/Brave-Browser"),
        Browser(name: "Vivaldi", bundle: "com.vivaldi.Vivaldi", folder: "Vivaldi"),
        Browser(name: "Opera", bundle: "com.operasoftware.Opera", folder: "com.operasoftware.Opera"),
        Browser(name: "Arc", bundle: "company.thebrowser.Browser", folder: "Arc/User Data"),
    ]
    static var base: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true) }
    #else
    public static let known = [
        Browser(name: "Google Chrome", bundle: "", folder: "google-chrome"),
        Browser(name: "Google Chrome for Testing", bundle: "", folder: "google-chrome-for-testing"),
        Browser(name: "Chromium", bundle: "", folder: "chromium"),
        Browser(name: "Microsoft Edge", bundle: "", folder: "microsoft-edge"),
        Browser(name: "Brave", bundle: "", folder: "BraveSoftware/Brave-Browser"),
    ]
    static var base: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true) }
    #endif

    /// Registers `host` with every browser that has been used here, and with those in `installed`, which may not
    /// have been started yet. Returns their names. Safe to repeat.
    @discardableResult
    public static func register(host: URL, installed: [String] = [], in base: URL? = nil) -> [String] {
        let manifest: [String: Any] = [
            "name": hostName, "description": "Connects the browser to XDM", "path": host.path, "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return [] }
        let base = base ?? Self.base, files = FileManager.default
        return known.compactMap { browser in
            let folder = base.appendingPathComponent(browser.folder, isDirectory: true)
            guard installed.contains(browser.name) || files.fileExists(atPath: folder.path) else { return nil }
            let target = folder.appendingPathComponent("NativeMessagingHosts/\(hostName).json")
            if (try? Data(contentsOf: target)) == data { return browser.name }
            do {
                try files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic)
                return browser.name
            } catch { return nil }
        }
    }

    /// Puts the extension where the browser can load it from and keeps that copy current.
    /// Returns false if there was nothing to do.
    @discardableResult
    public static func copyExtension(from source: URL, to target: URL) throws -> Bool {
        let files = FileManager.default
        func contents(_ folder: URL) -> [String: Data] {
            (files.subpaths(atPath: folder.path) ?? []).reduce(into: [:]) { found, path in
                let file = folder.appendingPathComponent(path)
                var isFolder: ObjCBool = false
                if files.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue { found[path] = try? Data(contentsOf: file) }
            }
        }
        let new = contents(source), old = contents(target)
        guard new["manifest.json"] != nil, new != old else { return false }
        for (path, data) in new where old[path] != data {
            let file = target.appendingPathComponent(path)
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
        }
        for path in old.keys where new[path] == nil { try? files.removeItem(at: target.appendingPathComponent(path)) }
        return true
    }

    public static func unregister(in base: URL? = nil) {
        for browser in known {
            try? FileManager.default.removeItem(at: (base ?? Self.base).appendingPathComponent("\(browser.folder)/NativeMessagingHosts/\(hostName).json"))
        }
    }
}
