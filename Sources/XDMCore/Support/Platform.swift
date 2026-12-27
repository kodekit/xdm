import Foundation
#if canImport(FoundationNetworking)
@_exported import FoundationNetworking
#endif

/// A value guarded by a lock. Closures must not call back into the same instance.
public final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    public init(_ value: Value) { self.value = value }

    @discardableResult
    public func with<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        lock.lock()
        defer { lock.unlock() }
        return try body(&value)
    }

    public var current: Value { with { $0 } }
}

/// Runs `body` and gives back what Foundation keeps around for it. Threads of our own have nobody else to do that.
@discardableResult
public func pooled<Result>(_ body: () throws -> Result) rethrows -> Result {
    #if canImport(ObjectiveC)
    return try autoreleasepool(invoking: body)
    #else
    return try body()
    #endif
}

/// Gives memory that is not in use any more back to the system, which `free` alone does not do.
public func releaseFreeMemory() {
    #if canImport(Darwin)
    malloc_zone_pressure_relief(nil, 0)
    #endif
}

/// Troubleshooting output, printed when `XDM_DEBUG` is set. Never contains cookies or query strings,
/// because people paste logs into bug reports.
enum Log {
    static let isEnabled = ProcessInfo.processInfo.environment["XDM_DEBUG"] != nil

    static func debug(_ message: @autoclosure () -> String) {
        guard isEnabled else { return }
        FileHandle.standardError.write(Data("[xdm] \(message())\n".utf8))
    }

    static func name(_ url: URL) -> String { "\(url.host ?? "")\(url.path)" }
}

/// Where XDM keeps its own files. `XDM_HOME` overrides the location so tests never touch a real profile.
public enum Paths {
    public static var home: URL {
        if let override = ProcessInfo.processInfo.environment["XDM_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #if os(macOS)
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        #else
        let base = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/share", isDirectory: true)
        #endif
        return base.appendingPathComponent("XDM", isDirectory: true)
    }

    public static var socket: URL { home.appendingPathComponent("xdm.sock") }
    public static var store: URL { home.appendingPathComponent("downloads.json") }
    public static var settings: URL { home.appendingPathComponent("settings.json") }
    public static var parts: URL { home.appendingPathComponent("parts", isDirectory: true) }
    public static var tools: URL { home.appendingPathComponent("tools", isDirectory: true) }
    public static var cache: URL { home.appendingPathComponent("cache", isDirectory: true) }

    public static var defaultDownloads: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads", isDirectory: true)
    }

    /// Creates a directory only the current user can read. Cookies and signed URLs end up in here.
    public static func ensurePrivateDirectory(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Writes atomically, then narrows permissions to the owner.
    public static func writePrivate(_ data: Data, to url: URL) throws {
        try ensurePrivateDirectory(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Errors with text that can be shown to the user as is.
public struct XDMError: LocalizedError, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case http, expired, network, disk, drm, unsupported, extractor, needsLogin, missingTool, invalid
    }
    public let kind: Kind
    public let message: String
    public init(_ kind: Kind, _ message: String) {
        self.kind = kind
        self.message = message
    }
    public var errorDescription: String? { message }
}
