import Foundation

/// Short, locale-independent text for sizes, speeds and times.
public enum Format {
    public static func bytes(_ count: Int64) -> String {
        if count < 1000 { return "\(max(0, count)) B" }
        var value = Double(count), unit = 0
        let units = ["B", "KB", "MB", "GB", "TB"]
        while value >= 999.5 && unit < units.count - 1 { value /= 1000; unit += 1 }
        return String(format: value >= 100 || unit == 1 ? "%.0f %@" : value >= 10 ? "%.1f %@" : "%.2f %@", value, units[unit])
    }

    public static func speed(_ bytesPerSecond: Double) -> String {
        bytesPerSecond < 1 ? "" : bytes(Int64(limiting: bytesPerSecond)) + "/s"
    }

    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 360_000 else { return "" }
        let s = Int(seconds.rounded())
        if s < 60 { return "\(s)s" }
        if s < 3600 { return "\(s / 60)m \(s % 60)s" }
        return "\(s / 3600)h \(s % 3600 / 60)m"
    }

    /// For a column of times: 00:01:05.
    public static func countdown(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < 360_000 else { return "" }
        let s = Int(seconds.rounded(.up))
        return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }

    /// Clock style, for media lengths: 1:02:03.
    public static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "" }
        let s = Int(limiting: seconds.rounded())
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }
}

extension FixedWidthInteger {
    /// For numbers that websites supply. The usual conversion ends the program when one of them is absurd.
    public init(limiting value: Double) {
        self.init(clamping: value.isNaN ? 0 : Int64(Swift.min(Swift.max(value, -1e15), 1e15)))
    }
}
