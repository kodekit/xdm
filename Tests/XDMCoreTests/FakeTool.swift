import XCTest
@testable import XDMCore

/// A stand-in for one of the tools, whose answer each test decides.
final class FakeTool {
    let folder: URL

    init(_ scratch: Scratch, _ tool: Tool = .ytdlp) {
        folder = scratch["fake-" + tool.rawValue]
        try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let program = folder.appendingPathComponent(tool.rawValue), script = """
        #!/bin/sh
        D='\(folder.path)'
        echo "$@" >> "$D/calls"
        previous=; before=; session=; out=; item=
        for a in "$@"; do
          case "$previous" in --cookies|-c) session="$a";; --paths) out="${a#home:}";; -o|-d) out="$a";; --playlist-items) item="$a";; esac
          [ "$before" = --print-to-file ] && echo '{}' > "$a"
          before="$previous"; previous="$a"
        done
        if [ -n "$session" ]; then ls -l "$session" | cut -c1-10 >> "$D/sessions"; cat "$session" >> "$D/sessions"; fi
        . "$D/answer"
        """
        try! Data(script.utf8).write(to: program)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        setenv("XDM_" + tool.rawValue.uppercased().filter(\.isLetter), program.path, 1)
        setenv("XDM_HOME", scratch["home"].path, 1)
    }

    /// Shell code. `$session` is the cookie file and `$out` the folder for downloads, if they were given.
    func answer(_ code: String) { try! Data(code.utf8).write(to: folder.appendingPathComponent("answer")) }

    /// Something to print, which shell code finds under `$D/name`.
    func save(_ text: String, as name: String = "text") { try! Data(text.utf8).write(to: folder.appendingPathComponent(name)) }

    func answer(text: String) {
        save(text)
        answer("if [ -n \"$item\" ]; then sed -n \"${item}p\" \"$D/text\"; else cat \"$D/text\"; fi")
    }

    /// What yt-dlp has to say about a page, as a description in its own format.
    func answer(json: [String: Any]) { answer(text: Self.lines(json)) }

    /// yt-dlp prints a line like this for every video, because XDM asks it to.
    static func lines(_ page: [String: Any]) -> String {
        let entries = page["entries"] as? [[String: Any]]
        return (entries ?? [page]).enumerated().map { n, video in
            var info = video.filter { !["formats", "description", "thumbnails"].contains($0.key) }
            if entries != nil { (info["playlist_title"], info["playlist_index"]) = (page["title"], n + 1) }
            let line: [String: Any] = ["info": info, "about": video["description"] ?? NSNull(), "picture": NSNull(), "formats": video["formats"] ?? NSNull()]
            return "XDM\u{1}" + String(decoding: try! JSONSerialization.data(withJSONObject: line), as: UTF8.self) + "\n"
        }.joined()
    }

    private func read(_ name: String) -> String { (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)) ?? "" }
    var calls: [String] { read("calls").split(separator: "\n").map(String.init) }
    var sessions: String { read("sessions") }
    var running: [pid_t] { read("running").split(separator: "\n").compactMap { pid_t($0) } }
}

func fixture(_ name: String) -> URL { Bundle.module.resourceURL!.appendingPathComponent("Fixtures").appendingPathComponent(name) }

func fixtureJSON(_ name: String, host: String = "example.com") throws -> [String: Any] {
    let text = try String(contentsOf: fixture(name), encoding: .utf8).replacingOccurrences(of: "http://HOST/", with: "http://\(host)/")
    return try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
}

/// The error that `body` ends with, if it is one of XDM's own.
func problem(_ body: () async throws -> Void) async -> XDMError? {
    do { try await body(); return nil } catch { return error as? XDMError }
}
