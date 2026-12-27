import Foundation
import XDMCore

// xdm: the download engine on the command line.

let usage = """
usage: xdm look <link> [-w <tool>]     show what a link offers
       xdm get <link> [options]        download it here and now
       xdm add <link> ...              hand links to the running app
       xdm convert <file> <format>     make another kind of file out of it, next to it
       xdm run <tool> [arguments]      run yt-dlp, lux, you-get or gallery-dl by hand
       xdm tools                       show what is installed
       xdm tools install <name> ...    also: remove, and update, for all if none is named

options for get:
  -q, --quality <1080|720|best|audio|m4a|mp3|all>   or what `look` shows in brackets (default: best)
  -w, --with <tool>                       who reads the page (default: yt-dlp)
  -o, --to <folder>                       default: the current folder
  -n, --name <name>                       default: the name the site gives
  -c, --connections <1-32>                default: 8
  -l, --limit <bytes per second>          default: none
  -r, --referer <page>                    the page the link is on
      --options "<options>"               let the tool do the download, with these options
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
        func column(_ text: String, _ width: Int) -> String { text.count < width ? text.padding(toLength: width, withPad: " ", startingAt: 0) : text + " " }
        for q in m.qualities {
            let size = q.bytes.map { (q.isEstimate ? "~" : "") + Format.bytes($0) } ?? "", details = [q.codecs, q.name ?? "", q.isSilent ? "no sound" : ""].filter { !$0.isEmpty }
            print("  \(q.isTrack ? "-" : q.isAlternate ? "·" : " ") " + column(q.label, 12) + column(q.container.uppercased(), 6) + column(size, 10) + details.joined(separator: " · ") + "  [\(q.id)]")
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

func tool(_ name: String) -> Tool {
    guard let tool = Tool(rawValue: name.lowercased()) else { fail("Unknown tool: \(name). There are \(Tool.allCases.map(\.rawValue).joined(separator: ", ")).") }
    return tool
}

/// Shows on one line how far something is, as long as somebody is watching.
@Sendable func progress(_ line: String) {
    if isatty(2) == 1 { FileHandle.standardError.write(Data("\r\u{1B}[K\(line)".utf8)) }
}

/// Control-C asks for an orderly end, because the tools and FFmpeg would not hear of it.
func onInterruption(_ body: @escaping @Sendable () -> Void) -> [DispatchSourceSignal] {
    [SIGINT, SIGTERM, SIGHUP].map { number in
        signal(number, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: number)
        source.setEventHandler(handler: body)
        source.resume()
        return source
    }
}

/// Reports what gets installed along the way.
func watchInstallations() -> Task<Void, Error> {
    Task {
        while true {
            if let (package, done) = Toolbox.shared.installing.first { progress("Installing \(package.name)… \(Int(done * 100)) %") }
            try await Task.sleep(nanoseconds: 300_000_000)
        }
    }
}

switch command {
case "look", "get":
    let quality = option("-q", "--quality") ?? "best", folder = URL(fileURLWithPath: option("-o", "--to") ?? ".", isDirectory: true).standardizedFileURL
    let name = option("-n", "--name"), referer = option("-r", "--referer"), options = option("--options"), with = option("-w", "--with").map(tool)
    var settings = Settings()
    settings.folder = folder
    if let c = option("-c", "--connections").flatMap({ Int($0) }) { settings.connections = max(1, min(32, c)) }
    if let l = option("-l", "--limit").flatMap({ Int64($0) }) { settings.speedLimit = l }
    guard arguments.count == 1, let url = URL(string: arguments[0]), url.scheme != nil else { fail(usage) }
    var lookup = Lookup(url: url, tool: with)
    if let referer { lookup.context.headers["Referer"] = referer; lookup.page = URL(string: referer) }
    let store = FileManager.default.temporaryDirectory.appendingPathComponent("xdm-\(UUID().uuidString).json")
    let manager = DownloadManager(settings: settings, store: store)
    do {
        let watch = watchInstallations(), found = try await manager.look(lookup, options: options ?? "")
        watch.cancel()
        progress("")
        if command == "look" { show(found); exit(0) }
        var rows: [Quality] = []
        if case .media(let info) = found { rows = info.qualities }
        let want: Want, word = quality.lowercased(), height = Int(word.hasSuffix("p") ? String(word.dropLast()) : word).flatMap { $0 >= 100 ? $0 : nil }
        if word == "best" {
            want = Want(rows.first?.kind == .all ? .all : .video)
        } else if let height, rows.isEmpty || rows.contains(where: { $0.height == height }) || !rows.contains(where: { $0.id == quality }) {
            want = Want(height: height)
        } else if let exact = rows.first(where: { $0.id == quality }) {
            want = Want(exact.kind == .all ? .all : exact.kind == .file ? .file : exact.kind == .audio ? .audio : .video, id: exact.id)
        } else if let kind = Want.Kind(rawValue: word), kind != .file {
            want = Want(kind)
        } else { fail("Unknown quality: \(quality)") }
        var item: Item
        switch found {
        case .file(let info): item = Item(url: url, title: info.filename, folder: folder, context: lookup.context)
        case .media(let info): item = Item(url: url, source: .media(want), title: info.title, folder: folder, context: lookup.context)
        }
        item.name = name
        item.page = lookup.page
        (item.tool, item.options) = (with, options)
        await manager.add(item)
        // Ends a recording, which is kept. Of any other download nothing stays behind.
        let interruptions = onInterruption {
            Task {
                let items = manager.snapshot.items, recording = items.filter { $0.isLive && $0.state == .downloading }
                if !recording.isEmpty { return await manager.pause(recording.map(\.id)) }
                await manager.remove(items.map(\.id))
                try? FileManager.default.removeItem(at: store)
                exit(130)
            }
        }
        defer { interruptions.forEach { $0.cancel() } }
        while true {
            try await Task.sleep(nanoseconds: 300_000_000)
            let now = manager.snapshot
            if let (id, a) = now.activities.first, let item = now.items.first(where: { $0.id == id }) {
                let share = a.fraction.map { String(format: "%5.1f%%", $0 * 100) } ?? "      "
                let line = item.state == .finishing ? "Finishing…" : item.state == .looking ? "Looking…"
                    : "\(share)  \(Format.bytes(a.received))  \(Format.speed(a.speed))  \(a.connections) connections  \(a.secondsLeft.map(Format.duration) ?? "")"
                progress(line)
            }
            guard now.items.allSatisfy({ !$0.state.isActive && $0.state != .queued }) else { continue }
            progress("")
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
case "convert":
    guard let file = arguments.first.map({ URL(fileURLWithPath: $0).standardizedFileURL }), let format = arguments.dropFirst().first.flatMap({ Conversion(rawValue: $0.lowercased()) }) else {
        fail("usage: xdm convert <file> <format>\n" + Conversion.allCases.map { "  " + $0.rawValue.padding(toLength: 10, withPad: " ", startingAt: 0) + $0.name }.joined(separator: "\n"))
    }
    let folder = file.deletingLastPathComponent(), work = folder.appendingPathComponent(".xdm-\(UUID().uuidString)", isDirectory: true)
    let job = Task {
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let watch = watchInstallations()
        let done = try await Toolbox.shared.convert(file, to: format, in: work) { progress("Converting… \(Int($0 * 100)) %") }
        watch.cancel()
        let target = Filename.unique(file.deletingPathExtension().lastPathComponent + "." + format.ext, in: folder)
        try FileManager.default.moveItem(at: done, to: target)
        return target
    }
    let interruptions = onInterruption { job.cancel() }
    defer { interruptions.forEach { $0.cancel() } }
    switch await job.result {
    case .success(let target):
        progress("")
        print(target.path)
    case .failure(let error):
        progress("")
        fail(error is CancellationError ? "Stopped." : error.localizedDescription)
    }
case "run":
    guard let name = arguments.first else { fail(usage) }
    do {
        let watch = watchInstallations(), tool = tool(name), command = try await Toolbox.shared.command(for: tool, channel: Settings.load().ytdlpChannel)
        watch.cancel()
        progress("")
        command.replaceThisProcess(with: Array(arguments.dropFirst()))
        fail("\(tool.name) could not be started.")
    } catch { fail(error.localizedDescription) }
case "tools", "update":
    let action = command == "update" ? "update" : arguments.isEmpty ? "list" : arguments.removeFirst(), toolbox = Toolbox.shared
    let packages = arguments.map { name -> Package in
        guard let package = Package(rawValue: name.lowercased()) else { fail("Unknown: \(name). There are \(Package.allCases.map(\.rawValue).joined(separator: ", ")).") }
        return package
    }
    do {
        let watch = watchInstallations(), channel = Settings.load().ytdlpChannel
        switch action {
        case "install" where !packages.isEmpty: for package in packages { try await toolbox.install(package, channel) }
        case "remove" where !packages.isEmpty: for package in packages { try await toolbox.remove(package) }
        case "update": for package in packages.isEmpty ? Package.allCases.filter({ toolbox.version(of: $0) != nil }) : packages { try await toolbox.update(package, channel, force: true) }
        case "list": break
        default: fail(usage)
        }
        watch.cancel()
        progress("")
        for package in Package.allCases {
            let version = toolbox.version(of: package) ?? "-", size = toolbox.size(of: package).map(Format.bytes) ?? ""
            print(package.name.padding(toLength: 12, withPad: " ", startingAt: 0) + version.padding(toLength: 28, withPad: " ", startingAt: 0) + size.padding(toLength: 10, withPad: " ", startingAt: 0) + package.summary)
        }
    } catch { fail(error.localizedDescription) }
default: print(usage)
}
