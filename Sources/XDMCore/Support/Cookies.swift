import Foundation

/// One browser cookie, in the shape `chrome.cookies` reports it.
public struct CookieRecord: Codable, Equatable, Sendable {
    public var name: String
    public var value: String
    public var domain: String
    public var path: String
    public var secure: Bool
    public var hostOnly: Bool
    public var expires: Double?

    public init(name: String, value: String, domain: String, path: String = "/",
                secure: Bool = false, hostOnly: Bool = false, expires: Double? = nil) {
        self.name = name
        self.value = value
        self.domain = domain.hasPrefix(".") ? String(domain.dropFirst()).lowercased() : domain.lowercased()
        self.path = path.isEmpty ? "/" : path
        self.secure = secure
        self.hostOnly = hostOnly
        self.expires = expires
    }

    private enum Keys: String, CodingKey { case name, value, domain, path, secure, hostOnly, expires, expirationDate }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(name: try c.decode(String.self, forKey: .name),
                  value: try c.decodeIfPresent(String.self, forKey: .value) ?? "",
                  domain: try c.decode(String.self, forKey: .domain),
                  path: try c.decodeIfPresent(String.self, forKey: .path) ?? "/",
                  secure: try c.decodeIfPresent(Bool.self, forKey: .secure) ?? false,
                  hostOnly: try c.decodeIfPresent(Bool.self, forKey: .hostOnly) ?? false,
                  expires: try c.decodeIfPresent(Double.self, forKey: .expires)
                      ?? c.decodeIfPresent(Double.self, forKey: .expirationDate))
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(name, forKey: .name)
        try c.encode(value, forKey: .value)
        try c.encode(domain, forKey: .domain)
        try c.encode(path, forKey: .path)
        try c.encode(secure, forKey: .secure)
        try c.encode(hostOnly, forKey: .hostOnly)
        try c.encodeIfPresent(expires, forKey: .expires)
    }

    func belongs(to url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == domain || !hostOnly && host.hasSuffix("." + domain)
    }

    func matches(_ url: URL, now: Date) -> Bool {
        guard belongs(to: url) else { return false }
        if secure && url.scheme?.lowercased() != "https" { return false }
        if let expires, expires > 0, expires < now.timeIntervalSince1970 { return false }
        let requestPath = url.path.isEmpty ? "/" : url.path
        guard requestPath.hasPrefix(path) else { return false }
        return requestPath.count == path.count || path.hasSuffix("/")
            || requestPath.dropFirst(path.count).hasPrefix("/")
    }
}

/// A small, explicit cookie jar. XDM builds the `Cookie` header itself for every request and
/// every redirect hop, so a session cookie can never follow a redirect to another site.
public struct CookieJar: Codable, Equatable, Sendable {
    public private(set) var cookies: [CookieRecord]

    public init(_ cookies: [CookieRecord] = []) {
        self.cookies = []
        cookies.forEach { set($0) }
    }

    public var isEmpty: Bool { cookies.isEmpty }

    public mutating func set(_ cookie: CookieRecord) {
        cookies.removeAll { $0.name == cookie.name && $0.domain == cookie.domain && $0.path == cookie.path }
        cookies.append(cookie)
    }

    /// Adds a raw `Cookie` header captured from the browser, valid only for the host it was sent to.
    public mutating func add(header: String, for url: URL) {
        guard let host = url.host else { return }
        for pair in header.split(separator: ";") {
            guard let (name, value) = Self.split(pair) else { continue }
            set(CookieRecord(name: name, value: value, domain: host, hostOnly: true))
        }
    }

    /// Reads the `cookies` field yt-dlp attaches to a format: `a=1; Domain=.x.com; Path=/; Secure; b=2; ...`.
    public mutating func add(ytdlp text: String) {
        let attributes: Set<String> = ["domain", "path", "expires", "version"]
        var open: CookieRecord?
        func close() { if let done = open, !done.domain.isEmpty { set(done) } }
        for part in text.split(separator: ";") {
            guard let (name, value) = Self.split(part) else {
                if part.trimmingCharacters(in: .whitespaces).lowercased() == "secure" { open?.secure = true }
                continue
            }
            guard attributes.contains(name.lowercased()), var cookie = open else {
                close()
                open = CookieRecord(name: name, value: value.trimmingCharacters(in: ["\""]), domain: "")
                continue
            }
            switch name.lowercased() {
            case "domain":
                cookie.hostOnly = !value.hasPrefix(".")
                cookie.domain = (value.hasPrefix(".") ? String(value.dropFirst()) : value).lowercased()
            case "path": cookie.path = value
            case "expires": cookie.expires = Double(value)
            default: break
            }
            open = cookie
        }
        close()
    }

    /// Absorbs `Set-Cookie` headers seen on a redirect or response.
    mutating func absorb(_ response: HTTPURLResponse) {
        guard let url = response.url else { return }
        var fields: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String { fields[key] = value }
        }
        guard fields.keys.contains(where: { $0.lowercased() == "set-cookie" }) else { return }
        for c in HTTPCookie.cookies(withResponseHeaderFields: fields, for: url) {
            let cookie = CookieRecord(name: c.name, value: c.value, domain: c.domain, path: c.path, secure: c.isSecure,
                                      hostOnly: !c.domain.hasPrefix("."), expires: c.expiresDate?.timeIntervalSince1970)
            if cookie.belongs(to: url) { set(cookie) } // no site may set cookies for another one
        }
    }

    public func header(for url: URL, now: Date = Date()) -> String? {
        let matching = cookies.filter { $0.matches(url, now: now) }
            .sorted { $0.path.count > $1.path.count }
        return matching.isEmpty ? nil : matching.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
    }

    /// The other cookies win where both have one.
    func merging(_ other: CookieJar) -> CookieJar { CookieJar(cookies + other.cookies) }

    /// The cookies.txt format that all the tools read.
    public func netscapeFile() -> String {
        var lines = ["# Netscape HTTP Cookie File", ""]
        for c in cookies {
            let clean = { (s: String) in s.replacingOccurrences(of: "\t", with: " ").replacingOccurrences(of: "\n", with: "") }
            lines.append([
                c.hostOnly ? c.domain : "." + c.domain, c.hostOnly ? "FALSE" : "TRUE", c.path, c.secure ? "TRUE" : "FALSE",
                // A cookie without an end would be over for you-get, so it gets a late one.
                String(c.expires.flatMap { $0 > 0 ? Int(exactly: $0.rounded()) : nil } ?? 2_147_483_647), clean(c.name), clean(c.value),
            ].joined(separator: "\t"))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func split<S: StringProtocol>(_ pair: S) -> (String, String)? {
        guard let eq = pair.firstIndex(of: "=") else { return nil }
        let name = pair[..<eq].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : (name, pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces))
    }
}
