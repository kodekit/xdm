import Foundation

/// you-get: videos, sound and pictures, mostly from Chinese sites.
enum YouGet {
    static func read(_ errand: Errand) async throws -> Errand.Findings {
        let result = try await errand.run(["--json", "--debug"] + errand.options + [errand.url.absoluteString])
        let answers = objects(in: result.text)
        guard let first = answers.first else { throw problem(errand, result) }

        let extra = first["extra"] as? [String: Any]
        var headers = ["Referer": extra?["referer"] as? String ?? errand.url.absoluteString]
        if let agent = extra?["ua"] as? String { headers["User-Agent"] = agent }
        func text(_ value: Any?) -> String? { (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? (value as? NSNumber)?.stringValue }
        let info = MediaInfo(url: errand.url, title: Filename.shorten(text(first["title"]) ?? "", to: 150), site: Prober.site(errand.url))

        let streams = answers.map { answer -> [ToolStream] in
            (answer["streams"] as? [String: [String: Any]] ?? [:]).compactMap { id, stream in
                // What it does not know it takes for a file, even if it is a web page.
                guard let ext = text(stream["container"]), !ext.isEmpty, !["html", "htm"].contains(ext) else { return nil }
                // Either one list of parts, or one with the picture's and one with the sound's.
                let sources = stream["src"] as? [Any] ?? (stream["src"] as? String).map { [$0] } ?? []
                let lists = sources.contains { $0 is [Any] } ? sources.map { ($0 as? [Any])?.compactMap { $0 as? String } ?? [$0 as? String].compactMap { $0 } } : [sources.compactMap { $0 as? String }]
                let links = lists.map { $0.compactMap { URL(lenient: $0) } }
                guard let picture = links.first, !picture.isEmpty else { return nil }
                let names = ["quality", "video_profile", "type"].compactMap { text(stream[$0]) }.filter { $0 != "__default__" }
                return ToolStream(id: id, text: names.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: " "), ext: ext,
                                  size: (stream["size"] as? NSNumber)?.int64Value, picture: picture, sound: links.count > 1 ? links[1] : [])
            }
        }
        if answers.count > 1 || streams[0].contains(where: { Quality.isPicture($0.ext) }) {
            // Every picture of a post comes as an answer of its own.
            let files = streams.compactMap(\.first).flatMap { stream in stream.picture.map { (stream, $0) } }.enumerated().map { n, file in
                MediaFormat(file: file.1, number: n + 1, name: nil, ext: file.0.ext, size: file.0.picture.count == 1 ? file.0.size : nil, headers: headers)
            }
            guard !files.isEmpty else { throw errand.nothingFound }
            return .init(info: info, formats: files)
        }
        let ranked = streams[0].sorted { (ToolStream.height(in: $0.text + " " + $0.id) ?? 0, $0.size ?? 0, $0.id) < (ToolStream.height(in: $1.text + " " + $1.id) ?? 0, $1.size ?? 0, $1.id) }
        let formats = ToolStream.formats(ranked, headers: headers)
        guard !formats.isEmpty else { throw errand.nothingFound }
        return .init(info: info, formats: formats)
    }

    static func download(_ errand: Errand, _ order: Errand.Order) async throws {
        var arguments = ["--debug", "--no-caption", "-o", order.folder.path]
        if !order.isWhole {
            arguments += ["-O", order.name]
            if let id = FormatPicker.ids(order.choice.id).first, !id.isEmpty, id != "__default__" { arguments += ["-F", id.replacingOccurrences(of: ToolStream.soundMark, with: "")] }
        }
        let result = try await errand.run(arguments + errand.options + [errand.url.absoluteString])
        guard result.status == 0, !Errand.files(in: order.folder).isEmpty else { throw problem(errand, result) }
    }

    /// The objects it prints, one after the other and with other lines in between. A size it does not know is infinite.
    static func objects(in text: String) -> [[String: Any]] {
        var objects: [[String: Any]] = [], open: [Substring]?
        for line in text.split(whereSeparator: \.isNewline) {
            if line == "{" { open = [] }
            open?.append(line)
            guard line == "}", let lines = open else { continue }
            open = nil
            let json = lines.joined(separator: "\n").replacingOccurrences(of: #"(?<=": )-?(Infinity|NaN)(?=,?\n)"#, with: "null", options: .regularExpression)
            if let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] { objects.append(object) }
        }
        return objects
    }

    /// With `--debug` the last line names the error: `KeyError: 'items'`.
    private static func problem(_ errand: Errand, _ result: Subprocess.Result) -> XDMError {
        let plain = result.errors.replacingOccurrences(of: "\u{1b}\\[[0-9;]*m", with: "", options: .regularExpression)
        let last = plain.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty && !$0.hasPrefix("[DEBUG]") } ?? "It printed nothing."
        if last.contains("NotImplementedError") || last.contains("KeyError") || last.contains("AssertionError") || last.contains("IndexError") { return errand.nothingFound }
        return errand.problem(last.replacingOccurrences(of: #"^(urllib\.error\.|you-get: )"#, with: "", options: .regularExpression))
    }
}
