import Foundation

/// The sign-ins XDM may use, one for each site. They stay on this Mac, in a file only its user can read.
///
/// The file is read when it is needed and not kept in memory. The app, its window and the command line share it.
public enum SignIns {
    public struct Entry: Codable, Equatable, Sendable {
        /// Such as `instagram.com`. Stands for everything below it, too.
        public var site: String
        /// Empty if the browser's own are to be used.
        public var cookies: [CookieRecord]
        /// Which browser it is from, if it came from one. Some sites only accept a session from the browser it was started in.
        public var userAgent: String?
        /// Use it for every request. Otherwise it is only handed over once the site insists.
        public var isAlways: Bool
        public var saved = Date()

        public init(site: String, cookies: [CookieRecord] = [], userAgent: String? = nil, isAlways: Bool = false) {
            (self.site, self.cookies, self.userAgent, self.isAlways) = (site, cookies, userAgent, isAlways)
        }

        /// When the first of the cookies that matter for long runs out.
        public var expires: Date? {
            let soon = Date().addingTimeInterval(86_400).timeIntervalSince1970
            return cookies.compactMap(\.expires).filter { $0 > soon }.min().map { Date(timeIntervalSince1970: $0) }
        }
    }

    private static let lock = NSLock()
    private static var file: URL { Paths.home.appendingPathComponent("sign-ins.json") }

    public static var all: [Entry] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Entry].self, from: $0) } ?? []
    }

    public static func entry(for url: URL) -> Entry? {
        guard let host = url.host?.lowercased() else { return nil }
        return all.filter { host == $0.site || host.hasSuffix("." + $0.site) }.max { $0.site.count < $1.site.count }
    }

    /// Adds an entry or replaces the one for the same site.
    public static func save(_ entry: Entry) throws { try change { $0 = $0.filter { $0.site != entry.site } + [entry] } }

    /// Sites replace their cookies all the time. If the browser's are kept for the site of `url`, these newer ones go along.
    static func refresh(_ cookies: [CookieRecord], for url: URL) throws {
        guard var entry = entry(for: url), entry.userAgent != nil, !entry.cookies.isEmpty else { return }
        let newer = cookies.filter { $0.domain == entry.site || $0.domain.hasSuffix("." + entry.site) }, merged = CookieJar(entry.cookies).merging(CookieJar(newer)).cookies
        guard !newer.isEmpty, !newer.allSatisfy(entry.cookies.contains) else { return }
        (entry.cookies, entry.saved) = (merged, Date())
        try save(entry)
    }

    public static func remove(_ site: String) throws { try change { $0.removeAll { $0.site == site } } }

    private static func change(_ body: (inout [Entry]) -> Void) throws {
        lock.lock()
        defer { lock.unlock() }
        try Paths.ensurePrivateDirectory(Paths.home)
        // The programs that share the file take turns.
        let turn = open(Paths.home.appendingPathComponent("sign-ins.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { if turn >= 0 { close(turn) } }
        if turn >= 0 { while flock(turn, LOCK_EX) != 0, errno == EINTR {} }
        var entries = all
        body(&entries)
        try Paths.writePrivate(JSONEncoder().encode(entries.sorted { $0.site < $1.site }), to: file)
    }

    /// Hands all of them to a command the user typed.
    /// - Returns: what to put in front of the arguments. `file` has to be deleted afterwards.
    public static func arguments(for tool: Tool, _ arguments: [String]) throws -> (arguments: [String], file: URL?) {
        var jar = CookieJar(all.flatMap(\.cookies))
        // lux sends whatever it gets to every server, so it only gets what is meant for the page.
        if tool == .lux {
            guard let link = arguments.last(where: { $0.hasPrefix("http") }).flatMap({ URL(string: $0) }), let entry = entry(for: link) else { return ([], nil) }
            jar = CookieJar(entry.cookies)
            return try hand(jar.header(for: link) ?? "", to: "-c")
        }
        return try hand(jar.netscapeFile(), to: tool == .youget ? "-c" : "--cookies")
    }

    private static func hand(_ text: String, to option: String) throws -> ([String], URL?) {
        guard !text.isEmpty else { return ([], nil) }
        let file = Paths.cache.appendingPathComponent("session-\(UUID().uuidString).txt")
        try Paths.writePrivate(Data(text.utf8), to: file)
        return ([option, file.path], file)
    }

    /// The part of an address that belongs to one owner: `instagram.com` for `www.instagram.com`, `bbc.co.uk` for `news.bbc.co.uk`.
    public static func site(of host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count > 2, Int(labels.last!) == nil else { return labels.joined(separator: ".") }
        let isShared = labels.last!.count == 2 && ["co", "com", "net", "org", "gov", "edu", "ac", "ne", "or", "go"].contains(labels[labels.count - 2])
        return labels.suffix(isShared ? 3 : 2).joined(separator: ".")
    }

    /// Reads cookies in any of the forms browsers and their extensions give them: a cookies.txt file, a JSON list, or
    /// the text of a `Cookie` header, which is taken to be for `site`.
    public static func cookies(in text: String, for site: String) -> [CookieRecord] {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var found: [CookieRecord]
        if text.hasPrefix("[") || text.hasPrefix("{") {
            let decoder = JSONDecoder(), data = Data(text.utf8)
            found = (try? decoder.decode([CookieRecord].self, from: data)) ?? (try? decoder.decode([String: [CookieRecord]].self, from: data))?["cookies"] ?? []
        } else {
            found = text.split(whereSeparator: \.isNewline).compactMap { CookieRecord(netscape: String($0)) }
            if found.isEmpty, let url = URL(string: "https://\(site)/") {
                var jar = CookieJar()
                let header = text.lowercased().hasPrefix("cookie:") ? String(text.dropFirst(7)) : text
                jar.add(header: header, for: url)
                found = jar.cookies.map { cookie in
                    var cookie = cookie
                    cookie.hostOnly = false
                    return cookie
                }
            }
        }
        // Exports often hold the cookies of every site there is.
        return found.filter { $0.domain == site || $0.domain.hasSuffix("." + site) }
    }
}

extension CookieRecord {
    /// One line of a cookies.txt file.
    init?(netscape line: String) {
        let hidden = "#HttpOnly_"
        let fields = (line.hasPrefix(hidden) ? String(line.dropFirst(hidden.count)) : line).components(separatedBy: "\t")
        guard fields.count >= 7, !fields[0].hasPrefix("#"), !fields[0].isEmpty, !fields[5].isEmpty else { return nil }
        let expires = Double(fields[4]).flatMap { $0 > 0 ? $0 : nil }
        self.init(name: fields[5], value: fields[6].trimmingCharacters(in: .whitespaces), domain: fields[0], path: fields[2], secure: fields[3] == "TRUE",
                  hostOnly: fields[1] != "TRUE" && !fields[0].hasPrefix("."), expires: expires)
    }
}
