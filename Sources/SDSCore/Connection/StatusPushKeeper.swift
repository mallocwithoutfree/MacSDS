/// Keeps `PSI` status pushes coming.
///
/// Found on the test SDS100 (firmware 1.26.01, USB), 2026-12-17: the scanner stops pushing on its own
/// about three minutes after `PSI,500` (341 documents in 178 s, nobody touching it), and `PSI,500`
/// again starts it at once. So the caller asks again on a fixed schedule (`renewEvery`), and at once
/// when pushes have been quiet for `quietLimit`. A quiet stretch gets one request per `quietLimit`, not
/// one per tick.
///
/// Pure bookkeeping: the caller reports requests and pushes and asks `due(at:)` on a timer.
public struct StatusPushKeeper: Sendable, Equatable {
    public enum Reason: Sendable, Equatable {
        /// The schedule: renew before the scanner's own timer runs out.
        case renew
        /// No push for `quietLimit` since the last push or request.
        case quiet
    }

    public var renewEvery: Duration?
    public var quietLimit: Duration
    public private(set) var lastRequest: ContinuousClock.Instant?
    public private(set) var lastPush: ContinuousClock.Instant?
    /// How many requests were made because pushes had stopped (for diagnostics).
    public private(set) var quietRequests = 0

    /// - Parameters:
    ///   - renewEvery: well inside the SDS100's three minutes, or nil to only re-ask when pushes stop.
    ///   - quietLimit: pushes come every ~525 ms at `PSI,500`; three seconds is six missed pushes.
    public init(renewEvery: Duration? = .seconds(60), quietLimit: Duration = .seconds(3)) {
        precondition((renewEvery.map { $0 > .zero } ?? true) && quietLimit > .zero)
        self.renewEvery = renewEvery
        self.quietLimit = quietLimit
    }

    public mutating func requested(at now: ContinuousClock.Instant) {
        lastRequest = now
    }

    public mutating func pushed(at now: ContinuousClock.Instant) {
        lastPush = now
    }

    /// Whether to send `PSI,<interval>` now, and why. Nil before the first request: starting the
    /// pushes is the caller's job.
    public func due(at now: ContinuousClock.Instant) -> Reason? {
        guard let lastRequest else { return nil }
        if let renewEvery, now - lastRequest >= renewEvery { return .renew }
        let lastSign = max(lastRequest, lastPush ?? lastRequest)
        if now - lastSign >= quietLimit { return .quiet }
        return nil
    }

    /// Records a request made for `reason` (the same as `requested(at:)`, plus the count).
    public mutating func requested(at now: ContinuousClock.Instant, for reason: Reason) {
        if reason == .quiet { quietRequests += 1 }
        requested(at: now)
    }
}
