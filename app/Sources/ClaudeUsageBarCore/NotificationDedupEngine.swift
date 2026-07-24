import Foundation

/// Decides which threshold-crossing notifications should fire for a single metric on a
/// single refresh — FR-4.1/FR-4.2/FR-4.3 — and whether a reset notification should fire —
/// FR-4.4. Pure state machine, no `UNUserNotificationCenter` dependency, so it's trivially
/// testable with synthetic percentage/reset-window sequences (see
/// `Sources/NotificationDedupHarness/main.swift`, the deterministic proof for FR-4.3 required
/// by Plan 002's gate rule — run via `swift run NotificationDedupHarness`). `public` so that
/// standalone harness target — a plain executable, not a test target, since neither XCTest nor
/// Swift Testing is available in this Command-Line-Tools-only environment — can import and
/// drive it as an ordinary library dependency.
///
/// ## Dedup model (FR-4.3: one notification per threshold per reset window)
///
/// For each metric, we track:
///   - `firedThresholds`: the set of thresholds already notified in the *current* window.
///   - `windowIdentity`: an opaque token identifying "the current window" for that metric.
///
/// `windowIdentity` is derived from `resetsAt` when present (a new `resets_at` timestamp
/// means the previous window closed and a new one opened — the server told us so directly).
/// When `resetsAt` is `nil` (e.g. Fable's `resets_at: null`, or credits which has no reset
/// date at all — see `UsageSnapshot` docs), there is no reliable "new window" signal from the
/// server at all. In that case we fall back to a percentage-drop heuristic: if the *new*
/// percentage is lower than the highest threshold we'd already fired, the window must have
/// reset (usage cannot decrease within a window), so we clear the fired-set. This keeps the
/// engine correct (no missed re-notification after a real reset) without ever needing a
/// second "did the window change" data source.
public struct NotificationDedupEngine {

    /// Per-metric dedup state. `Codable` so `AppModel` can choose to persist it if desired;
    /// see the engine's persistence note in the increment report — current wiring keeps this
    /// in-memory only (`AppModel`-owned), which is intentionally acceptable given polls repeat
    /// every 1-30 minutes and a relaunch naturally re-syncs against fresh server data.
    public struct MetricState: Codable, Equatable {
        public var firedThresholds: Set<NotificationThreshold> = []
        /// The `resetsAt` timestamp (as epoch seconds) this state was computed against, or
        /// `nil` if the metric has never had a reset date. Used to detect "new window opened".
        public var lastResetsAt: TimeInterval?
        /// The highest percentage observed since the fired-set was last cleared — used for the
        /// no-`resetsAt` fallback heuristic described above.
        public var highWaterPercentage: Double = 0

        public init(firedThresholds: Set<NotificationThreshold> = [], lastResetsAt: TimeInterval? = nil, highWaterPercentage: Double = 0) {
            self.firedThresholds = firedThresholds
            self.lastResetsAt = lastResetsAt
            self.highWaterPercentage = highWaterPercentage
        }
    }

    /// Result of evaluating one refresh for one metric.
    public struct Evaluation: Equatable {
        /// Thresholds that should notify *this* call (already deduped — never repeats within
        /// a window). Usually 0 or 1 element; can be >1 if a single refresh jumps across
        /// multiple thresholds at once (e.g. offline for a while, usage jumped 70% -> 97%).
        public var crossedThresholds: [NotificationThreshold] = []
        /// True if this call detected a window reset (percentage dropped back down / new
        /// `resets_at`) and a reset notification should fire — only meaningful when the
        /// caller has reset-notifications enabled (FR-4.4 is opt-in).
        public var didReset: Bool = false
    }

    /// Evaluates one metric's new snapshot against its previous state and the configured
    /// thresholds, returning both the newly-crossed thresholds (already deduped) and the
    /// updated state to store back.
    ///
    /// - Parameters:
    ///   - percentage: the metric's current `usedPercentage` (0...100).
    ///   - resetsAt: the metric's current reset timestamp, if any.
    ///   - thresholds: the configured threshold list (e.g. [80, 95, 100]).
    ///   - state: the metric's previous dedup state (pass `MetricState()` for "never seen").
    /// - Returns: the newly-crossed thresholds (to notify) plus the state to persist for next time.
    public static func evaluate(
        percentage: Double,
        resetsAt: Date?,
        thresholds: [NotificationThreshold],
        previous state: MetricState
    ) -> (Evaluation, MetricState) {
        var newState = state
        var evaluation = Evaluation()

        let resetsAtEpoch = resetsAt?.timeIntervalSince1970
        let windowChangedByResetsAt = resetsAtEpoch != nil && resetsAtEpoch != state.lastResetsAt
        // Fallback heuristic only applies when there's no resets_at signal at all to trust —
        // if resets_at IS present, it is authoritative and we never second-guess it with the
        // percentage heuristic (avoids false "reset" on a single noisy/out-of-order sample).
        let windowChangedByPercentageDrop = resetsAtEpoch == nil
            && percentage < state.highWaterPercentage
            && !state.firedThresholds.isEmpty

        if windowChangedByResetsAt || windowChangedByPercentageDrop {
            // New window: clear fired-thresholds so this window's crossings can notify again,
            // and optionally surface a reset event (FR-4.4) — but only if we'd actually
            // notified something in the window that just closed (don't fire "back to 0%" on
            // app's very first-ever observation of a metric).
            if !state.firedThresholds.isEmpty {
                evaluation.didReset = true
            }
            newState.firedThresholds = []
            newState.highWaterPercentage = 0
        }

        newState.lastResetsAt = resetsAtEpoch
        newState.highWaterPercentage = max(newState.highWaterPercentage, percentage)

        for threshold in thresholds.sorted() {
            guard percentage >= Double(threshold) else { continue }
            guard !newState.firedThresholds.contains(threshold) else { continue }
            newState.firedThresholds.insert(threshold)
            evaluation.crossedThresholds.append(threshold)
        }

        return (evaluation, newState)
    }
}
