import Foundation

/// A single percentage threshold that can trigger a notification — FR-4.1.
/// Stored as an `Int` (whole percentage points, 1...100) since the UI edits whole numbers
/// and the usage payload's percentages are compared post-rounding-free (`>=` on the raw
/// `Double`, see `NotificationDedupEngine`).
public typealias NotificationThreshold = Int

/// `public`: exercised directly by the `NotificationDedupHarness` executable target (see
/// `NotificationDedupEngine`'s doc comment for why that's a plain executable rather than an
/// XCTest/Swift-Testing target in this environment).
public enum NotificationThresholds {
    /// FR-4.1 default thresholds. Order matters for display only; dedup logic sorts
    /// defensively wherever it matters (see `NotificationDedupEngine`).
    public static let defaults: [NotificationThreshold] = [80, 95, 100]

    /// Keeps user-edited threshold lists sane: dedupes, drops out-of-range values, sorts
    /// ascending. Applied on every write so `PreferencesStore` never persists garbage that
    /// could make the dedup engine loop strangely or show a nonsensical preferences list.
    public static func sanitize(_ raw: [Int]) -> [NotificationThreshold] {
        let cleaned = Set(raw.filter { (1...100).contains($0) }).sorted()
        return cleaned.isEmpty ? defaults : cleaned
    }
}
