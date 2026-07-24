import Foundation

/// Non-secret preferences persisted via UserDefaults — polling interval, launch-at-login
/// toggle, primary metric selection (FR-1.3), icon-only mode (FR-1.4), notification settings
/// (FR-4.1/4.2/4.4). NEVER used for the OAuth token itself (that's `KeychainStore`'s job).
final class PreferencesStore {
    static let shared = PreferencesStore()

    private enum Keys {
        static let pollingIntervalMinutes = "pollingIntervalMinutes"
        static let primaryMetric = "primaryMetric"
        static let iconOnlyMode = "iconOnlyMode"
        static let notificationSettings = "notificationSettings"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var pollingInterval: PollingInterval {
        get {
            let raw = defaults.integer(forKey: Keys.pollingIntervalMinutes)
            return PollingInterval(rawValue: raw) ?? .default
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.pollingIntervalMinutes)
        }
    }

    /// FR-1.3: which metric drives the menu bar display + dropdown emphasis.
    var primaryMetric: PrimaryMetric {
        get {
            guard let raw = defaults.string(forKey: Keys.primaryMetric),
                  let metric = PrimaryMetric(rawValue: raw) else {
                return .default
            }
            return metric
        }
        set {
            defaults.set(newValue.rawValue, forKey: Keys.primaryMetric)
        }
    }

    /// FR-1.4: hide the percentage/countdown text in the menu bar, icon only.
    var iconOnlyMode: Bool {
        get { defaults.bool(forKey: Keys.iconOnlyMode) }
        set { defaults.set(newValue, forKey: Keys.iconOnlyMode) }
    }

    /// FR-4.1/4.2/4.4: thresholds, per-metric toggles, reset-notification opt-in. Stored as a
    /// single JSON blob (simplest way to persist the `Set<PrimaryMetric>` + `[Int]` combo
    /// without inventing four more UserDefaults keys) and decoded defensively — any decode
    /// failure (e.g. a future format change) falls back to `.default` rather than crashing.
    var notificationSettings: NotificationSettings {
        get {
            guard let data = defaults.data(forKey: Keys.notificationSettings),
                  let decoded = try? JSONDecoder().decode(NotificationSettings.self, from: data) else {
                return .default
            }
            return decoded
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Keys.notificationSettings)
        }
    }
}
