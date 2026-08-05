import Foundation

/// Exponential backoff schedule for repeated refresh failures — FR-3.3 ("repeated failures
/// trigger exponential backoff; endpoint not hammered"). Pure function of the consecutive
/// failure count, no `Timer`/`Date.now` dependency, so it's trivially testable with synthetic
/// failure-count sequences (see `Sources/BackoffStalenessHarness/main.swift`).
///
/// This is intentionally separate from `CircuitBreaker`'s 429 cool-down (`UsageService.swift`):
/// a 429 is a hard, server-told-us-so signal that gets its own fixed >=30-minute cooldown
/// (Phase 0 finding: normal exponential backoff does NOT reliably recover from a 429 for
/// hours — see `CircuitBreaker.defaultCooldown`). `BackoffSchedule` instead covers the softer,
/// more common failure modes — transient network errors, decode errors, momentary DNS
/// hiccups — where doubling the wait and giving up (retrying at the user's chosen interval)
/// once healthy again is the right, gentler behavior. The two mechanisms compose: a 429 trips
/// the harder breaker; anything else advances this schedule.
public enum BackoffSchedule {
    /// Multiplier applied per consecutive failure, before capping.
    public static let multiplier: Double = 2.0

    /// Never wait longer than this between retries, no matter how many consecutive failures —
    /// keeps the app from effectively going silent for hours on a base interval floor of 60s.
    public static let maxInterval: TimeInterval = 30 * 60 // 30 minutes

    /// Returns the delay to wait before the next retry, given the base polling interval the
    /// user configured and how many *consecutive* refresh failures have occurred so far.
    ///
    /// - `failureCount == 0` (last refresh succeeded, or no refresh attempted yet): returns
    ///   `baseInterval` unchanged — normal-cadence polling.
    /// - `failureCount >= 1`: `baseInterval * multiplier^failureCount`, capped at `maxInterval`.
    ///
    /// Monotonic non-decreasing in `failureCount` and never exceeds `maxInterval` — both
    /// properties are the deterministic claims the harness proves (Plan 002 gate rule: backoff
    /// must be observed growing, not just asserted).
    public static func interval(baseInterval: TimeInterval, consecutiveFailures failureCount: Int) -> TimeInterval {
        guard failureCount > 0 else { return baseInterval }
        let grown = baseInterval * pow(multiplier, Double(failureCount))
        return min(grown, maxInterval)
    }
}
