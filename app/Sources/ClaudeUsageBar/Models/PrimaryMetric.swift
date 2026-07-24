import Foundation

/// Which metric drives the menu bar display (percentage + color) and which dropdown
/// section is visually emphasized — FR-1.3. User-configurable in Preferences.
enum PrimaryMetric: String, CaseIterable, Identifiable, Codable {
    case session
    case weeklyAll
    case fable
    case credits

    var id: String { rawValue }

    static let `default`: PrimaryMetric = .session

    var label: String {
        switch self {
        case .session: return "Session (5h)"
        case .weeklyAll: return "Weekly (all models)"
        case .fable: return "Fable"
        case .credits: return "Credits"
        }
    }

    /// Extracts this metric's usage window from a snapshot, if present. Fable/credits can be
    /// `nil` on accounts where the live payload doesn't derive them (see UsageSnapshot docs) —
    /// callers should fall back to the session window's percentage when this is `nil`, so the
    /// menu bar never shows a blank/undefined color-band state.
    func window(in snapshot: UsageSnapshot) -> UsageWindow? {
        switch self {
        case .session:
            return snapshot.session
        case .weeklyAll:
            return snapshot.weekly
        case .fable:
            return snapshot.fable
        case .credits:
            guard let credits = snapshot.credits else { return nil }
            return UsageWindow(usedPercentage: credits.usedPercentage, resetsAt: nil)
        }
    }
}
