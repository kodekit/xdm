import Foundation

/// Reads picture size and codecs from the first bytes of an MP4 file, for servers that only call a file "HD".
struct MP4Header: Equatable {
    var width: Int?
    var height: Int?
    var codecs: [String] = []
    var duration: Double?

    /// Nil unless the index is at the front and `head` covers it.
    init?(_ head: Data) {
        let bytes = [UInt8](head)
        guard let moov = Self.boxes(bytes, 0..<bytes.count).first(where: { $0.type == "moov" }), moov.isComplete else { return nil }
        let contents = Self.boxes(bytes, moov.body)
        if let movie = contents.first(where: { $0.type == "mvhd" }), movie.body.count >= 32 {
            let at = movie.body.lowerBound, isLong = bytes[at] == 1
            func number(_ offset: Int, _ size: Int) -> Double { bytes[at + offset..<at + offset + size].reduce(0) { $0 * 256 + Double($1) } }
            let scale = number(isLong ? 20 : 12, 4), length = isLong ? number(24, 8) : number(16, 4)
            if scale > 0, length > 0, length / scale < 1e6 { duration = length / scale } // all ones stand for "unknown"
        }
        for track in contents where track.type == "trak" {
            let parts = Self.boxes(bytes, track.body)
            guard let media = parts.first(where: { $0.type == "mdia" }) else { continue }
            let codec = Self.boxes(bytes, media.body).first { $0.type == "minf" }
                .flatMap { info in Self.boxes(bytes, info.body).first { $0.type == "stbl" } }
                .flatMap { table in Self.boxes(bytes, table.body).first { $0.type == "stsd" } }
                .flatMap { d in d.body.count >= 16 ? String(decoding: bytes[d.body.lowerBound + 12..<d.body.lowerBound + 16], as: UTF8.self) : nil }
            if let codec { codecs.append(codec) }
            // The last eight bytes of a track header are width and height as 16.16 fixed point.
            if let header = parts.first(where: { $0.type == "tkhd" }), header.body.count >= 8 {
                let at = header.body.upperBound - 8
                let w = Int(bytes[at]) << 8 | Int(bytes[at + 1]), h = Int(bytes[at + 4]) << 8 | Int(bytes[at + 5])
                if w > 0, h > 0, width == nil { (width, height) = (w, h) }
            }
        }
        if codecs.isEmpty { return nil }
    }

    private struct Box { let type: String; let body: Range<Int>; let isComplete: Bool }

    private static func boxes(_ b: [UInt8], _ range: Range<Int>) -> [Box] {
        var found: [Box] = [], at = range.lowerBound
        while at + 8 <= range.upperBound {
            var size = b[at..<at + 4].reduce(0) { $0 << 8 | Int($1) }, header = 8
            let type = String(decoding: b[at + 4..<at + 8], as: UTF8.self)
            if size == 1, at + 16 <= range.upperBound {
                size = b[at + 8..<at + 16].reduce(0) { ($0 & 0xff_ffff_ffff) << 8 | Int($1) }
                header = 16
            }
            if size == 0 { size = range.upperBound - at }
            guard size >= header else { break }
            let end = min(at + size, range.upperBound)
            found.append(Box(type: type, body: at + header..<max(at + header, end), isComplete: at + size <= range.upperBound))
            at += size
        }
        return found
    }
}
