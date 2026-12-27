import Foundation

/// Turns what a program prints for a terminal into text for a window. A line that is written again replaces itself, as
/// progress does, and colours are left out.
public struct Printout: Sendable {
    /// The beginning of a letter whose end has not arrived yet.
    private var rest = Data()
    /// How much of the last line is shown already, in UTF-16 units.
    private var shown = 0
    private var isReturning = false
    private enum Escape { case none, begun, sequence, title }
    private var escape = Escape.none

    public init() {}

    /// - Returns: how many UTF-16 units to take off the end of what is shown, and what to put there instead.
    public mutating func add(_ data: Data) -> (drop: Int, text: String) {
        var bytes = rest + data, drop = 0, out = "", lineStart: String.Index?
        let whole = Self.wholeLetters(bytes)
        rest = Data(bytes.suffix(from: bytes.startIndex + whole))
        bytes = Data(bytes.prefix(whole))
        for c in String(decoding: bytes, as: UTF8.self).unicodeScalars {
            switch escape {
            case .begun: escape = c == "[" ? .sequence : c == "]" ? .title : .none; continue
            case .sequence: if ("@"..."~").contains(c) { escape = .none }; continue
            case .title: if c == "\u{7}" || c == "\\" { escape = .none }; continue
            case .none: break
            }
            switch c {
            case "\u{1B}": escape = .begun
            case "\r": isReturning = true
            case "\n":
                isReturning = false
                out.unicodeScalars.append(c)
                lineStart = out.endIndex
            case "\t", " "...:
                if isReturning {
                    isReturning = false
                    if let lineStart { out.removeSubrange(lineStart...) } else { (drop, shown, out) = (drop + shown, 0, "") }
                }
                out.unicodeScalars.append(c)
            default: break
            }
        }
        shown = lineStart.map { out[$0...].utf16.count } ?? shown + out.utf16.count
        return (drop, out)
    }

    /// The number of bytes that hold complete letters.
    private static func wholeLetters(_ bytes: Data) -> Int {
        for (back, byte) in bytes.suffix(3).reversed().enumerated() where byte & 0xC0 != 0x80 {
            let length = byte >= 0xF0 ? 4 : byte >= 0xE0 ? 3 : byte >= 0xC0 ? 2 : 1
            return length > back + 1 ? bytes.count - back - 1 : bytes.count
        }
        return bytes.count
    }
}
