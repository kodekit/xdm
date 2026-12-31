import Foundation

/// Downloads that belong together, with a limit and hours of their own.
public struct DownloadQueue: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    /// How many of its downloads may run at the same time. 0 leaves that to the limit for everything.
    public var maximumActive: Int
    public var schedule: Schedule

    public init(id: UUID = UUID(), name: String, maximumActive: Int = 0, schedule: Schedule = Schedule()) {
        (self.id, self.name, self.maximumActive, self.schedule) = (id, name, maximumActive, schedule)
    }

    /// The one that is always there. Everything without another queue belongs to it.
    public static let main = DownloadQueue(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, name: "Main queue")
}

/// The hours in which a queue may download, by the clock of this Mac.
public struct Schedule: Codable, Equatable, Sendable {
    public var isOn = false
    /// Minutes since midnight. A stop that is not after the start lies on the next day.
    public var start = 23 * 60, stop = 7 * 60
    /// On which days it starts. 1 is Sunday, as in `Calendar`.
    public var days = Set(1...7)

    public init(isOn: Bool = false, start: Int = 23 * 60, stop: Int = 7 * 60, days: Set<Int> = Set(1...7)) {
        (self.isOn, self.start, self.stop, self.days) = (isOn, start, stop, days)
    }

    public func isOpen(at date: Date = Date(), in calendar: Calendar = .current) -> Bool {
        guard isOn else { return true }
        let now = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        let today = now.weekday!, yesterday = (today + 5) % 7 + 1, minute = now.hour! * 60 + now.minute!
        if start < stop { return days.contains(today) && minute >= start && minute < stop }
        return days.contains(today) && minute >= start || days.contains(yesterday) && minute < stop
    }

    /// When it opens the next time. Nil if it never does.
    public func opening(after date: Date = Date(), in calendar: Calendar = .current) -> Date? {
        let midnight = calendar.startOfDay(for: date)
        return (0...7).lazy.compactMap { calendar.date(byAdding: .day, value: $0, to: midnight) }
            .filter { days.contains(calendar.component(.weekday, from: $0)) }
            .compactMap { calendar.date(bySettingHour: start / 60, minute: start % 60, second: 0, of: $0) }
            .first { $0 > date }
    }
}

extension Settings {
    public func queue(_ id: UUID?) -> DownloadQueue { queues.first { $0.id == id } ?? queues.first ?? .main }
    public func queue(of item: Item) -> DownloadQueue { queue(item.queue) }
}

/// What has happened to each download, in one small file each. Nothing of it is kept in memory. Never holds addresses or cookies.
public enum Journal {
    static var folder: URL { Paths.home.appendingPathComponent("logs", isDirectory: true) }
    private static func file(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".log") }
    private static let limit = 64 << 10

    static func note(_ id: UUID, _ text: String) {
        pooled {
            var now = time(nil), parts = tm(), stamp = [CChar](repeating: 0, count: 24)
            localtime_r(&now, &parts)
            strftime(&stamp, stamp.count, "%Y-%m-%d %H:%M:%S", &parts)
            try? Paths.ensurePrivateDirectory(folder)
            guard let out = fopen(file(id).path, "a") else { return }
            defer { fclose(out) }
            fseek(out, 0, SEEK_END)
            // A download that fails again and again must not fill the disk.
            if ftell(out) < limit { fputs(String(cString: stamp) + "  " + text.replacingOccurrences(of: "\n", with: " ") + "\n", out) }
        }
    }
    static func remove(_ id: UUID) { try? FileManager.default.removeItem(at: file(id)) }
    static func removeAll(except known: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasSuffix(".log") && !known.contains(String(name.dropLast(4))) {
            let file = folder.appendingPathComponent(name)
            // Something may be added while this looks around.
            guard let touched = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date, touched < Date().addingTimeInterval(-60) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    public static func read(_ id: UUID) -> String { (try? String(contentsOf: file(id), encoding: .utf8)) ?? "" }
}

/// Sums over the finished downloads that are on the list.
public struct Statistics: Equatable, Sendable {
    public struct Sum: Equatable, Sendable { public var count = 0; public var bytes: Int64 = 0 }
    public private(set) var today = Sum(), week = Sum(), all = Sum(), failed = 0
    public private(set) var kinds: [Category: Sum] = [:]

    public init(_ items: [Item], now: Date = Date(), calendar: Calendar = .current) {
        let midnight = calendar.startOfDay(for: now), weekAgo = calendar.date(byAdding: .day, value: -6, to: midnight) ?? midnight
        func add(_ item: Item, to sum: inout Sum) { sum.count += 1; sum.bytes += item.total ?? 0 }
        for item in items {
            if item.state == .failed { failed += 1 }
            guard item.state == .completed else { continue }
            add(item, to: &all)
            add(item, to: &kinds[item.category, default: Sum()])
            guard let finished = item.finished else { continue }
            if finished >= midnight { add(item, to: &today) }
            if finished >= weekAgo { add(item, to: &week) }
        }
    }
}
