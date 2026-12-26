import Foundation
import XDMCore

// xdm: the download engine on the command line.

let usage = """
usage: xdm look <link>                 show what a link offers
       xdm get <link> [options]        download it here and now
       xdm add <link> ...              hand links to the running app
       xdm update                      install or update yt-dlp

options for get:
  -q, --quality <1080|720|best|m4a|mp3>   for videos (default: best)
  -o, --to <folder>                       default: the current folder
  -n, --name <name>                       default: the name the site gives
  -c, --connections <1-32>                default: 8
  -l, --limit <bytes per second>          default: none
  -r, --referer <page>                    the page the link is on
      --options "<yt-dlp options>"        let yt-dlp do the download, with these options
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func show(_ found: Found) {
    switch found {
    case .file(let f):
        print("File: \(f.filename)  \(f.total.map(Format.bytes) ?? "unknown size")\(f.resumable ? "" : "  (cannot be resumed)")")
    case .media(let m):
        print("\(m.title)\n\(m.site)\(m.uploader.map { " · \($0)" } ?? "")\(m.duration.map { " · " + Format.clock($0) } ?? "")\(m.isLive ? " · live" : "")")
        for q in m.qualities {
            let size = q.bytes.map { (q.isEstimate ? "~" : "") + Format.bytes($0) } ?? ""
            print("  \(q.isAlternate ? "·" : " ") \(q.label.padding(toLength: 12, withPad: " ", startingAt: 0))\(q.container.uppercased().padding(toLength: 6, withPad: " ", startingAt: 0))"
                + "\(size.padding(toLength: 10, withPad: " ", startingAt: 0))\(q.codecs)\(q.isSilent ? " (no sound)" : "")  [\(q.id)]")
        }
        for (n, e) in m.entries.enumerated() { print("  \(n + 1). \(e.title)\(e.duration.map { "  " + Format.clock($0) } ?? "")") }
    }
}

var arguments = Array(CommandLine.arguments.dropFirst())
guard let command = arguments.first else { print(usage); exit(0) }
arguments.removeFirst()

func option(_ names: String...) -> String? {
    guard let i = arguments.firstIndex(where: names.contains), i + 1 < arguments.count else { return nil }
    let value = arguments[i + 1]
    arguments.removeSubrange(i...i + 1)
    return value
}

switch command {
case "look", "get":
    let quality = option("-q", "--quality") ?? "best", folder = URL(fileURLWithPath: option("-o", "--to") ?? ".", isDirectory: true).standardizedFileURL
    let name = option("-n", "--name"), referer = option("-r", "--referer"), ytdlp = option("--options")
    var settings = Settings()
    settings.folder = folder
    if let c = option("-c", "--connections").flatMap({ Int($0) }) { settings.connections = max(1, min(32, c)) }
    if let l = option("-l", "--limit").flatMap({ Int64($0) }) { settings.speedLimit = l }
    guard arguments.count == 1, let url = URL(string: arguments[0]), url.scheme != nil else { fail(usage) }
    var lookup = Lookup(url: url)
    if let referer { lookup.context.headers["Referer"] = referer; lookup.page = URL(string: referer) }
    let store = FileManager.default.temporaryDirectory.appendingPathComponent("xdm-\(UUID().uuidString).json")
    let manager = DownloadManager(settings: settings, store: store)
    do {
        let found = try await manager.prober.look(lookup)
        if command == "look" { show(found); exit(0) }
        let want: Want
        switch quality.lowercased() {
        case "best": want = Want()
        case "mp3": want = Want(.mp3)
        case "m4a": want = Want(.m4a)
        default:
            guard let height = Int(quality.lowercased().replacingOccurrences(of: "p", with: "")) else { fail("Unknown quality: \(quality)") }
            want = Want(height: height)
        }
        var item: Item
        switch found {
        case .file(let info): item = Item(url: url, title: info.filename, folder: folder, context: lookup.context)
        case .media(let info): item = Item(url: url, source: .media(want), title: info.title, folder: folder, context: lookup.context)
        }
        item.name = name
        item.page = lookup.page
        item.ytdlpOptions = ytdlp
        await manager.add(item)
        // Control-C ends a recording, which is kept. Of any other download nothing stays behind.
        let interruptions = [SIGINT, SIGTERM, SIGHUP].map { number -> DispatchSourceSignal in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number)
            source.setEventHandler {
                Task {
                    let items = manager.snapshot.items, recording = items.filter { $0.isLive && $0.state == .downloading }
                    if !recording.isEmpty { return await manager.pause(recording.map(\.id)) }
                    await manager.remove(items.map(\.id))
                    try? FileManager.default.removeItem(at: store)
                    exit(130)
                }
            }
            source.resume()
            return source
        }
        defer { interruptions.forEach { $0.cancel() } }
        while true {
            try await Task.sleep(nanoseconds: 300_000_000)
            let now = manager.snapshot
            if let (id, a) = now.activities.first, let item = now.items.first(where: { $0.id == id }) {
                let share = a.fraction.map { String(format: "%5.1f%%", $0 * 100) } ?? "      "
                let line = item.state == .finishing ? "Finishing…" : item.state == .looking ? "Looking…"
                    : "\(share)  \(Format.bytes(a.received))  \(Format.speed(a.speed))  \(a.connections) connections  \(a.secondsLeft.map(Format.duration) ?? "")"
                FileHandle.standardError.write(Data("\r\u{1B}[K\(line)".utf8))
            }
            guard now.items.allSatisfy({ !$0.state.isActive && $0.state != .queued }) else { continue }
            FileHandle.standardError.write(Data("\r\u{1B}[K".utf8))
            for item in now.items.reversed() {
                if let file = item.file { print(file.path); item.note.map { print("Note: \($0)") } } else { print("Failed: \(item.title): \(item.error ?? "")") }
            }
            try? FileManager.default.removeItem(at: store)
            exit(now.items.contains { $0.state == .failed } ? 1 : 0)
        }
    } catch { fail(error.localizedDescription) }
case "add":
    do {
        guard let app = try BridgeClient() else { fail("XDM is not running.") }
        guard !arguments.isEmpty else { fail(usage) }
        for link in arguments {
            guard let url = URL(string: link), url.scheme != nil else { fail("Not a link: \(link)") }
            let reply = try app.send(BridgeRequest(.add, url: url))
            if let error = reply.error { fail(error.message) }
        }
    } catch { fail(error.localizedDescription) }
case "serve": // the app without its window, for tests
    do {
        let manager = DownloadManager()
        let server = BridgeServer { await manager.answer($0) }
        try server.start()
        signal(SIGTERM, SIG_IGN)
        let stop = DispatchSource.makeSignalSource(signal: SIGTERM)
        stop.setEventHandler {
            Task { server.stop(); await manager.shutDown(); exit(0) }
        }
        stop.resume()
        while true { try await Task.sleep(nanoseconds: 1_000_000_000_000) }
    } catch { fail(error.localizedDescription) }
case "update":
    do {
        let changed = try await YTDLPInstaller.shared.update(force: true)
        print("yt-dlp \(YTDLPInstaller.shared.version ?? "?")\(changed ? " installed" : " is up to date")")
    } catch { fail(error.localizedDescription) }
default: print(usage)
}
