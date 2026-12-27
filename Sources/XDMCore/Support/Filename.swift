import Foundation

public enum Filename {
    /// Makes a string safe to use as a single path component on APFS.
    public static func sanitize(_ raw: String, fallback: String = "download", limit: Int = 200) -> String {
        var name = String(raw.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == ":" || scalar == "\\" { return "-" }
            return CharacterSet.controlCharacters.contains(scalar) ? " " : Character(scalar)
        })
        name = name.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        // A dot in front would hide the file. One at the end would meet the one of the extension.
        let outside = CharacterSet(charactersIn: ". ")
        name = name.trimmingCharacters(in: outside)
        if name.isEmpty { return fallback }

        // The usual limit leaves room under the 255 bytes of the file system for " (12)" and temporary suffixes.
        guard name.utf8.count > limit else { return name }
        let ext = (name as NSString).pathExtension
        let keep = ext.isEmpty || ext.utf8.count > 12 ? "" : "." + ext
        var stem = keep.isEmpty ? name : String(name.dropLast(keep.count))
        while stem.utf8.count + keep.utf8.count > limit { stem.removeLast() }
        return stem.trimmingCharacters(in: outside) + keep
    }

    /// Cuts a long text off at `limit` characters.
    static func shorten(_ text: String, to limit: Int) -> String {
        text.count > limit ? text.prefix(limit).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    /// `get.php` is the program that hands a file out, not the file.
    private static let programs: Set<String> = ["php", "asp", "aspx", "ashx", "jsp", "cgi", "do", "action"]

    /// Picks a name the way a browser does: `Content-Disposition`, then the URL, then a default,
    /// adding an extension from the MIME type when there is none.
    public static func suggested(disposition: String?, url: URL, mimeType: String?) -> String {
        let given = disposition.flatMap(fromDisposition), last = url.lastPathComponent
        let result = sanitize(given ?? (last == "/" || last.isEmpty ? "download" : last.removingPercentEncoding ?? last))
        let current = (result as NSString).pathExtension
        guard current.isEmpty || given == nil && programs.contains(current.lowercased()), let ext = fileExtension(forMIME: mimeType) else { return result }
        return (current.isEmpty ? result : (result as NSString).deletingPathExtension) + "." + ext
    }

    /// RFC 6266 / 5987, including the common malformed variants.
    static func fromDisposition(_ header: String) -> String? {
        var plain: String?
        for parameter in splitParameters(header).dropFirst() {
            guard let eq = parameter.firstIndex(of: "=") else { continue }
            let key = parameter[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            var value = parameter[parameter.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
                    .replacingOccurrences(of: "\\\\", with: "\\")
            }
            if key == "filename*" {
                let parts = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                if parts.count == 3, let decoded = String(parts[2]).removingPercentEncoding, !decoded.isEmpty { return decoded }
            } else if key == "filename", !value.isEmpty {
                // Servers often put raw UTF-8 here, which HTTP stacks surface as Latin-1.
                let repaired = value.data(using: .isoLatin1).flatMap { String(data: $0, encoding: .utf8) } ?? value
                plain = repaired.contains("%") ? (repaired.removingPercentEncoding ?? repaired) : repaired
            }
        }
        return plain
    }

    private static func splitParameters(_ header: String) -> [String] {
        var parts = [""], quoted = false, escaped = false
        for ch in header {
            if ch == "\"" && !escaped { quoted.toggle() }
            escaped = ch == "\\" && !escaped
            if ch == ";" && !quoted { parts.append("") } else { parts[parts.count - 1].append(ch) }
        }
        return parts
    }

    /// Returns a URL in `folder` that does not collide with an existing file or a name already reserved.
    public static func unique(_ name: String, in folder: URL, reserved: Set<String> = []) -> URL {
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        var candidate = folder.appendingPathComponent(name)
        var n = 1
        while FileManager.default.fileExists(atPath: candidate.path) || reserved.contains(candidate.path) {
            candidate = folder.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    static func fileExtension(forMIME mime: String?) -> String? {
        guard let mime = mime?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() else { return nil }
        let table = [
            "video/mp4": "mp4", "video/webm": "webm", "video/x-matroska": "mkv", "video/quicktime": "mov", "video/mp2t": "ts",
            "video/x-flv": "flv", "audio/mpeg": "mp3", "audio/mp4": "m4a", "audio/x-m4a": "m4a", "audio/aac": "aac",
            "audio/ogg": "ogg", "audio/webm": "webm", "audio/flac": "flac", "audio/wav": "wav", "audio/x-wav": "wav",
            "application/pdf": "pdf", "application/zip": "zip", "application/x-zip-compressed": "zip",
            "application/x-7z-compressed": "7z", "application/vnd.rar": "rar", "application/x-rar-compressed": "rar",
            "application/gzip": "gz", "application/x-gzip": "gz", "application/x-apple-diskimage": "dmg",
            "application/x-xar": "pkg", "application/json": "json", "application/epub+zip": "epub",
            "image/jpeg": "jpg", "image/png": "png", "image/gif": "gif", "image/webp": "webp", "image/svg+xml": "svg",
            "text/plain": "txt", "text/html": "html", "text/csv": "csv", "text/vtt": "vtt",
        ]
        return table[mime]
    }
}

/// The sidebar groups, decided by file extension.
public enum Category: String, Codable, CaseIterable, Sendable {
    case video, music, pictures, documents, programs, archives, other

    private static let table: [Category: Set<String>] = [
        .video: ["mp4", "m4v", "mkv", "webm", "mov", "avi", "flv", "f4v", "wmv", "asf", "mpg", "mpeg", "vob", "3gp", "3g2", "ts", "mts", "m2ts", "ogv", "mxf", "rm", "rmvb"],
        .music: ["mp3", "m4a", "aac", "flac", "wav", "ogg", "oga", "opus", "wma", "aiff", "aif", "caf", "m4b", "m4r", "mka", "weba", "ac3", "eac3", "ac4", "dts", "thd", "mp2", "wv", "tta", "ape", "amr", "spx"],
        .pictures: ["jpg", "jpeg", "jfif", "png", "gif", "webp", "avif", "heic", "heif", "jxl", "bmp", "tif", "tiff", "svg", "ico", "psd"],
        .documents: ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "epub", "csv", "pages", "numbers", "key", "srt", "vtt"],
        .programs: ["dmg", "pkg", "app", "exe", "msi", "deb", "rpm", "apk", "jar", "iso", "xip"],
        .archives: ["zip", "rar", "7z", "gz", "tar", "tgz", "bz2", "xz", "zst"],
    ]

    public init(filename: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        self = Self.table.first { $0.value.contains(ext) }?.key ?? .other
    }
}
