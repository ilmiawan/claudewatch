import SwiftUI

/// Threshold-based color band for the menu bar icon/text — FR-1.2.
/// neutral < 60%, amber 60–84%, red >= 85%.
enum UsageColorBand: Equatable {
    case neutral
    case amber
    case red

    /// Pure function of a 0...100 percentage — kept free of any view/state so it's trivially
    /// testable and reused by both the menu bar label and (if needed later) other UI.
    static func forPercentage(_ percentage: Double) -> UsageColorBand {
        switch percentage {
        case ..<60:
            return .neutral
        case 60..<85:
            return .amber
        default:
            return .red
        }
    }

    /// `nil` means "use the system default" (neutral has no special tint, matching Phase 1's
    /// look so this increment doesn't change the neutral-state appearance).
    var color: Color? {
        switch self {
        case .neutral: return nil
        case .amber: return .orange
        case .red: return .red
        }
    }
}
