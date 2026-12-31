import Foundation

/// Lists the files that a web page links to. It reads the page as it is, without running it; for videos and galleries there
/// are yt-dlp and gallery-dl.
public enum Grabber {
    public struct Link: Codable, Equatable, Sendable {
        public var url: URL, name: String
        public var kind: Category { Category(filename: name) }
    }

    /// What `url` links to, or `url` itself if it is a file.
    public static func links(on url: URL) async throws -> [Link] {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw XDMError(.unsupported, "This is not a web address.") }
        if let info = try await Prober.file(at: Lookup(url: url)) { return [Link(url: url, name: info.filename)] }
        do {
            let (data, response) = try await HTTPFetcher(context: HTTPContext()).fetch(url, limit: 16 << 20, timeout: 40)
            return links(in: String(decoding: data, as: UTF8.self), at: response.url ?? url)
        } catch { throw HTTPDownload.describe(error) }
    }

    /// What pages are made of, and what leads to other pages.
    private static let ignored: Set = ["html", "htm", "xhtml", "shtml", "php", "php3", "asp", "aspx", "jsp", "jspx", "cgi", "do", "js", "mjs", "css", "map", "woff", "woff2", "ttf", "otf", "eot",
                                       "ico", "json", "xml", "rss", "atom", "webmanifest"]

    static func links(in page: String, at address: URL) -> [Link] {
        func matches(_ pattern: String) -> [String] {
            guard let expression = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
            return expression.matches(in: page, range: NSRange(page.startIndex..., in: page)).compactMap { match in
                (1..<match.numberOfRanges).lazy.compactMap { Range(match.range(at: $0), in: page) }.first.map { String(page[$0]) }
            }
        }
        let value = #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#
        let base = matches(#"<base\s[^>]*?\bhref"# + value).first.flatMap { URL(string: $0, relativeTo: address)?.absoluteURL } ?? address
        var seen: Set<URL> = [], found: [Link] = []
        for raw in matches(#"(?<![\w-])(?:href|src|data-src|data-original|poster)"# + value) {
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#38;", with: "&")
            guard let relative = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
                  var parts = URLComponents(url: relative.absoluteString.isEmpty ? base : URL(string: relative.absoluteString, relativeTo: base)?.absoluteURL ?? base, resolvingAgainstBaseURL: true),
                  ["http", "https"].contains(parts.scheme?.lowercased() ?? "") else { continue }
            parts.fragment = nil
            guard let url = parts.url, seen.insert(url).inserted else { continue }
            let name = url.lastPathComponent, ext = (name as NSString).pathExtension.lowercased()
            // An ending is short and has a letter, unlike the last part of a version number.
            guard (1...5).contains(ext.count), ext.contains(where: \.isLetter), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }), !ignored.contains(ext) else { continue }
            found.append(Link(url: url, name: Filename.sanitize(name)))
        }
        return found
    }
}

extension Links {
    /// Writes out numbered addresses, such as `photo[001-120].jpg` or `part[a-f].zip`. The width of the first number is kept.
    public static func expand(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { expand(line: String($0)).joined(separator: "\n") }.joined(separator: "\n")
    }

    /// More than anyone would write out, and few enough for the list.
    static let most = 1000

    private static func expand(line: String) -> [String] {
        guard line.contains("://"), let range = line.range(of: #"\[(\d{1,9}-\d{1,9}|[a-z]-[a-z]|[A-Z]-[A-Z])\]"#, options: .regularExpression) else { return [line] }
        let ends = line[range].dropFirst().dropLast().split(separator: "-").map(String.init)
        let values: [String]
        if let from = Int(ends[0]), let to = Int(ends[1]) {
            guard from <= to, to - from < most else { return [line] }
            values = (from...to).map { n in
                let digits = String(n)
                return String(repeating: "0", count: max(0, ends[0].count - digits.count)) + digits
            }
        } else {
            guard let from = ends[0].unicodeScalars.first?.value, let to = ends[1].unicodeScalars.first?.value, from <= to else { return [line] }
            values = (from...to).compactMap(UnicodeScalar.init).map { String($0) }
        }
        var all: [String] = []
        for value in values {
            all += expand(line: line.replacingCharacters(in: range, with: value))
            if all.count > most { return [line] }
        }
        return all
    }
}
