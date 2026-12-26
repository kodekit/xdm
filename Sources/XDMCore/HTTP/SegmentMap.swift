import Foundation

/// Which bytes of a file are done, and who is fetching the rest.
///
/// Work is divided on demand, the way IDM does it: whenever a connection has nothing to do it
/// takes over the second half of the range that would finish last. Fast connections therefore
/// keep helping slow ones, and the download never waits on a single straggler.
public struct SegmentMap: Codable, Equatable, Sendable {
    public struct Segment: Codable, Equatable, Sendable {
        /// Never changes, so it doubles as the segment's identity.
        public let start: Int64
        /// Exclusive.
        public internal(set) var end: Int64
        /// The next byte to be written.
        public internal(set) var position: Int64
        public internal(set) var active = false

        public var remaining: Int64 { end - position }
        public var isComplete: Bool { position >= end }

        private enum CodingKeys: String, CodingKey { case start, end, position }
    }

    /// Split points are aligned so that writes from neighbouring connections do not share a page.
    static let alignment: Int64 = 64 << 10

    public let total: Int64
    /// Sorted, and always covers `0..<total` without gaps.
    public private(set) var segments: [Segment]

    public init(total: Int64) {
        self.total = total
        segments = total > 0 ? [Segment(start: 0, end: total, position: 0)] : []
    }

    public var received: Int64 { segments.reduce(0) { $0 + $1.position - $1.start } }
    public var isComplete: Bool { segments.allSatisfy(\.isComplete) }

    public subscript(start: Int64) -> Segment? { index(start).map { segments[$0] } }

    /// Hands out work: an abandoned range if there is one, otherwise half of the active range that has
    /// the longest to go. Returns nil when nothing left is worth another connection.
    ///
    /// - Parameter secondsLeft: how long an active range will still take at its connection's speed.
    public mutating func claim(secondsLeft: (Segment) -> Double) -> Segment? {
        if let i = segments.firstIndex(where: { !$0.active && !$0.isComplete }) {
            segments[i].active = true
            return segments[i]
        }
        // Below a second the time to set up a request would eat the gain.
        var slowest: Int?, longest = 1.0
        for i in segments.indices where segments[i].active && segments[i].remaining >= 2 * Self.alignment {
            let time = secondsLeft(segments[i])
            if time >= longest { (slowest, longest) = (i, time) }
        }
        guard let i = slowest else { return nil }
        let victim = segments[i]
        let middle = (victim.position + victim.remaining / 2) / Self.alignment * Self.alignment
        guard middle > victim.position, middle < victim.end else { return nil }
        segments[i].end = middle
        let half = Segment(start: middle, end: victim.end, position: middle, active: true)
        segments.insert(half, at: i + 1)
        return half
    }

    /// Records `count` bytes written at the segment's position.
    public mutating func advance(_ start: Int64, by count: Int64) {
        guard let i = index(start) else { return }
        segments[i].position = min(segments[i].end, segments[i].position + count)
    }

    /// Returns a range to the pool. Finished neighbours are folded together to keep the map small.
    public mutating func release(_ start: Int64) {
        guard let i = index(start) else { return }
        segments[i].active = false
        if segments[i].position == start, i > 0 {
            // Never started: undo the split, since the connection before it is already heading here.
            segments[i - 1].end = segments[i].end
            segments.remove(at: i)
            return
        }
        guard segments[i].isComplete else { return }
        if i + 1 < segments.count, !segments[i + 1].active, segments[i + 1].isComplete { merge(i, i + 1) }
        if i > 0, !segments[i - 1].active, segments[i - 1].isComplete { merge(i - 1, i) }
    }

    public mutating func releaseAll() {
        for i in segments.indices { segments[i].active = false }
    }

    /// True if a map read back from disk is internally consistent.
    public var isValid: Bool {
        var next: Int64 = 0
        for s in segments {
            guard s.start == next, s.end > s.start, s.position >= s.start, s.position <= s.end else { return false }
            next = s.end
        }
        return next == total
    }

    private mutating func merge(_ a: Int, _ b: Int) {
        segments[a].end = segments[b].end
        segments[a].position = segments[b].end
        segments.remove(at: b)
    }

    private func index(_ start: Int64) -> Int? { segments.firstIndex { $0.start == start } }
}
