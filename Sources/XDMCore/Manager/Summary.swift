import Foundation

extension Item {
    /// What is going on, in one line.
    public func summary(_ activity: Activity? = nil) -> String {
        func join(_ parts: String?...) -> String { parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ") }
        switch state {
        case .queued: return join("Waiting", total.map(Format.bytes))
        case .looking: return "Getting details…"
        case .downloading:
            guard let a = activity else { return "Starting…" }
            if isLive || a.recorded != nil { return join("Recording", a.recorded.map(Format.clock), Format.bytes(a.received), Format.speed(a.speed)) }
            if let files = a.files, a.total == nil { return join("\(files) \(files == 1 ? "file" : "files")", Format.bytes(a.received), Format.speed(a.speed)) }
            let isMoving = a.speed >= 1
            return join(amount(a.received, a.total, isEstimate: a.isEstimate), a.fraction.map { "\(Int($0 * 100)) %" }, isMoving ? Format.speed(a.speed) : "Waiting for the server",
                        isMoving ? a.secondsLeft.map { Format.duration($0) + " left" } : nil, a.connections > 1 ? "\(a.connections) connections" : nil)
        case .finishing:
            let done = activity?.finishing.map { $0 > 0 ? "\(Int($0 * 100)) %" : "" }
            if case .conversion(let format) = source { return join("Converting to \(format.name)", done, activity?.secondsLeft.map { Format.duration($0) + " left" }) }
            return join(quality?.kind == .audio ? "Converting the sound" : "Putting the video together", done)
        case .paused: return join("Paused", received > 0 ? amount(received, total, isEstimate: false) : total.map(Format.bytes))
        case .completed:
            if case .conversion = source { return join(total.map(Format.bytes), "Made from “\(url.lastPathComponent)”") }
            return join(total.map(Format.bytes), quality?.label, site.map(Prober.site), note)
        case .failed: return error ?? "The download failed."
        }
    }

    private func amount(_ received: Int64, _ total: Int64?, isEstimate: Bool) -> String {
        guard let total, total > 0 else { return Format.bytes(received) }
        return "\(Format.bytes(received)) of \(isEstimate ? "about " : "")\(Format.bytes(max(total, received)))"
    }
}

public enum Links {
    /// The web addresses in a piece of text, in order and without repeats.
    public static func find(in text: String) -> [URL] {
        guard let pattern = try? NSRegularExpression(pattern: #"(?:https?://|(?<![\w.@/])www\.)[^\s<>"“”]+"#, options: .caseInsensitive) else { return [] }
        var seen: Set<URL> = []
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard var link = Range(match.range, in: text).map({ String(text[$0]) }) else { return nil }
            // Punctuation of the sentence around it. A closing bracket stays if the address opened one.
            while let last = link.last, ".,;:!?'’)]}".contains(last) {
                if last == ")", link.filter({ $0 == "(" }).count >= link.filter({ $0 == ")" }).count { break }
                link.removeLast()
            }
            if link.lowercased().hasPrefix("www.") { link = "https://" + link }
            let allowed = CharacterSet(charactersIn: "!#$%&'()*+,-./:;=?@[]_~").union(.alphanumerics.intersection(CharacterSet(charactersIn: "\0"..."\u{7F}")))
            guard let url = URL(string: link) ?? link.addingPercentEncoding(withAllowedCharacters: allowed).flatMap(URL.init(string:)),
                  url.host?.isEmpty == false, seen.insert(url).inserted else { return nil }
            return url
        }
    }
}
