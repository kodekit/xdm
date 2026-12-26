import Foundation

/// Tells the installed browsers where to find `xdm-host`, and that only XDM's own extension may start it.
public enum Browsers {
    public static let hostName = "com.kodekit.xdm"
    /// Follows from the `key` in the extension's manifest.
    public static let extensionID = "calnkgodbbfhkomkpfcnbaoconciehdb"

    /// Every browser built on Chromium looks for the registration in its own folder.
    #if os(macOS)
    static let folders: [(name: String, path: String)] = [
        ("Google Chrome", "Google/Chrome"), ("Google Chrome Beta", "Google/Chrome Beta"), ("Google Chrome Dev", "Google/Chrome Dev"),
        ("Google Chrome Canary", "Google/Chrome Canary"), ("Google Chrome for Testing", "Google/ChromeForTesting"), ("Chromium", "Chromium"),
        ("Microsoft Edge", "Microsoft Edge"), ("Brave", "BraveSoftware/Brave-Browser"), ("Vivaldi", "Vivaldi"),
        ("Opera", "com.operasoftware.Opera"), ("Arc", "Arc/User Data"),
    ]
    static var base: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true) }
    #else
    static let folders: [(name: String, path: String)] = [
        ("Google Chrome", "google-chrome"), ("Google Chrome for Testing", "google-chrome-for-testing"), ("Chromium", "chromium"),
        ("Microsoft Edge", "microsoft-edge"), ("Brave", "BraveSoftware/Brave-Browser"),
    ]
    static var base: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true) }
    #endif

    /// Registers `host` with every browser found and returns their names. Safe to repeat.
    @discardableResult
    public static func register(host: URL, in base: URL? = nil) -> [String] {
        let manifest: [String: Any] = [
            "name": hostName, "description": "Connects the browser to XDM", "path": host.path, "type": "stdio",
            "allowed_origins": ["chrome-extension://\(extensionID)/"],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return [] }
        let base = base ?? Self.base, files = FileManager.default
        return folders.compactMap { browser in
            let folder = base.appendingPathComponent(browser.path, isDirectory: true)
            guard files.fileExists(atPath: folder.path) else { return nil }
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
        for browser in folders {
            try? FileManager.default.removeItem(at: (base ?? Self.base).appendingPathComponent("\(browser.path)/NativeMessagingHosts/\(hostName).json"))
        }
    }
}
