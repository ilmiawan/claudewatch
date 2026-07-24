import Foundation
import ClaudeUsageBarCore

/// Per-metric notification enable/disable — FR-4.2. Codable so it round-trips through
/// `PreferencesStore` as a single JSON blob (simpler than four separate UserDefaults keys,
/// and keeps `PrimaryMetric`-keyed lookups in one place).
struct NotificationSettings: Codable, Equatable {
    var enabledMetrics: Set<PrimaryMetric>
    /// FR-4.1: percentage thresholds shared across all metrics. Editable in Preferences,
    /// default 80/95/100.
    var thresholds: [NotificationThreshold]
    /// FR-4.4: optional "back to 0%" notification when a window resets. OFF by default.
    var resetNotificationEnabled: Bool

    static let `default` = NotificationSettings(
        enabledMetrics: Set(PrimaryMetric.allCases), // all four ON by default — most useful default, user can opt out per metric
        thresholds: NotificationThresholds.defaults,
        resetNotificationEnabled: false
    )

    func isEnabled(for metric: PrimaryMetric) -> Bool {
        enabledMetrics.contains(metric)
    }
}
