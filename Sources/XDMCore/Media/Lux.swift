import Foundation

/// Lux: strong on Asian sites, and a second opinion on the others.
enum Lux {
    private struct Answer: Decodable {
        struct Part: Decodable { var url: String, size: Int64?, ext: String? }
        struct Stream: Decodable { var quality: String?, parts: [Part]?, size: Int64?, ext: String?, NeedMux: Bool? }
        var site: String?, title: String?, type: String?, streams: [String: Stream]?
    }

    static func read(_ errand: Errand) async throws -> Errand.Findings {
        let result = try await errand.run(["-j"] + errand.options + [errand.url.absoluteString])
        guard let start = result.output.firstIndex(of: UInt8(ascii: "[")), result.output.starts(with: [UInt8(ascii: "[")]) || result.output[start - 1] == 10,
              let answer = (try? JSONDecoder().decode([Answer].self, from: result.output[start...]))?.first else { throw problem(errand, result) }
        // Whatever it does not know it takes for a file and downloads as it is.
        if answer.site == "Universal", answer.type?.hasPrefix("text/") != false || answer.type == "video/html" { throw errand.unknownSite }

        // The page itself goes along as the referrer, the way Lux does it.
        let headers = ["Referer": errand.url.absoluteString], streams = (answer.streams ?? [:]).filter { $0.value.parts?.isEmpty == false }
        let title = Filename.shorten(answer.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", to: 150)
        let info = MediaInfo(url: errand.url, title: title, site: Prober.site(errand.url))
        if let pictures = streams.values.first, answer.type == "image" || pictures.parts!.allSatisfy({ Quality.isPicture($0.ext ?? "") }) {
            let files = pictures.parts!.enumerated().compactMap { n, part in
                URL(string: part.url).map { MediaFormat(file: $0, number: n + 1, name: nil, ext: part.ext ?? "", size: part.size, headers: headers) }
            }
            guard !files.isEmpty else { throw errand.nothingFound }
            return .init(info: info, formats: files)
        }

        let ranked = streams.sorted { a, b in
            let (x, y) = (ToolStream.height(in: a.value.quality ?? "") ?? 0, ToolStream.height(in: b.value.quality ?? "") ?? 0)
            return (x, a.value.size ?? 0, a.key) < (y, b.value.size ?? 0, b.key)
        }
        let formats = ToolStream.formats(ranked.compactMap { id, stream in
            let parts = stream.parts!, links = parts.compactMap { URL(string: $0.url) }, isSplit = stream.NeedMux == true && parts.count == 2
            guard links.count == parts.count else { return nil }
            let ext = isSplit ? parts[0].ext : stream.ext.flatMap { $0.isEmpty ? nil : $0 } ?? parts[0].ext
            var found = ToolStream(id: id, text: stream.quality ?? "", ext: ext ?? "mp4", size: stream.size, picture: isSplit ? [links[0]] : links, sound: isSplit ? [links[1]] : [])
            if isSplit { (found.pictureSize, found.soundSize) = (parts[0].size.flatMap { $0 > 0 ? $0 : nil }, parts[1].size.flatMap { $0 > 0 ? $0 : nil }) }
            return found
        }, headers: headers)
        guard !formats.isEmpty else { throw errand.nothingFound }
        return .init(info: info, formats: formats)
    }

    static func download(_ errand: Errand, _ order: Errand.Order) async throws {
        var arguments = ["-o", order.folder.path, "-n", "\(order.connections)", "-O", order.name]
        if let id = FormatPicker.ids(order.choice.id).first, !id.isEmpty, !order.isWhole { arguments += ["-f", id.replacingOccurrences(of: ToolStream.soundMark, with: "")] }
        let result = try await errand.run(arguments + errand.options + [errand.url.absoluteString])
        guard result.status == 0, !Errand.files(in: order.folder).isEmpty else { throw problem(errand, result) }
    }

    /// Lux prints what went wrong, followed by the path it took through its own code.
    private static func problem(_ errand: Errand, _ result: Subprocess.Result) -> XDMError {
        let lines = result.text.split(whereSeparator: \.isNewline).map(String.init)
        guard let start = lines.firstIndex(where: { $0.hasPrefix("Downloading ") && $0.hasSuffix("error:") }), start + 1 < lines.count else {
            return errand.problem(result.errors.split(whereSeparator: \.isNewline).last.map(String.init) ?? "It printed nothing.")
        }
        return errand.problem(lines[start + 1])
    }
}
