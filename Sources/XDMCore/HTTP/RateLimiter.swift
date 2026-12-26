import Foundation

/// A token bucket shared by every connection. Connections report what they received and then wait
/// as long as they are told to, so that the combined rate settles at the limit.
public final class RateLimiter: @unchecked Sendable {
    private struct State { var rate: Double; var tokens: Double; var last: TimeInterval }
    private let state: Locked<State>

    /// Zero means unlimited.
    public init(bytesPerSecond: Int64 = 0) {
        state = Locked(State(rate: Double(bytesPerSecond), tokens: 0, last: Self.now))
    }

    public var bytesPerSecond: Int64 {
        get { Int64(state.with { $0.rate }) }
        set { state.with { $0 = State(rate: Double(max(0, newValue)), tokens: 0, last: Self.now) } }
    }

    /// Opening many connections only to hold each one back would be pointless under a low limit. It would not even hold,
    /// because the system receives some megabytes on every connection before anyone can say no.
    func connections(atMost count: Int) -> Int {
        let limit = bytesPerSecond
        return limit > 0 ? max(1, min(count, Int(limit / (256 << 10)))) : count
    }

    func note(_ received: Int) { take(received) }

    /// How long until the limit is respected again.
    var pause: TimeInterval { take(0) }

    @discardableResult
    private func take(_ count: Int) -> TimeInterval {
        state.with { s in
            guard s.rate > 0 else { return 0 }
            let now = Self.now
            // At most a quarter second of unused allowance can be saved up, which keeps the rate smooth.
            s.tokens = min(s.rate / 4, s.tokens + (now - s.last) * s.rate) - Double(count)
            s.last = now
            return s.tokens < 0 ? -s.tokens / s.rate : 0
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
