import Foundation

/// Non-secret preferences persisted via UserDefaults — polling interval, launch-at-login
/// toggle. NEVER used for the OAuth token itself (that's `KeychainStore`'s job).
final class PreferencesStore {
    static let shared = PreferencesStore()

    private enum Keys {
        static let pollingIntervalMinutes = "pollingIntervalMinutes"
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
}
