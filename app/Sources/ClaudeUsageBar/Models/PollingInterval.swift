import Foundation

/// User-configurable refresh cadence — FR-3.1. Choices are 1/5/15/30 minutes; default 5.
/// The 60s floor from Phase 0 (`.claude/diagnosis/data-source-spike.md` §4) is enforced by
/// only ever exposing these four cases — there is deliberately no free-form "custom seconds"
/// entry point, so the UI cannot construct a sub-60s interval.
enum PollingInterval: Int, CaseIterable, Identifiable, Codable {
    case oneMinute = 1
    case fiveMinutes = 5
    case fifteenMinutes = 15
    case thirtyMinutes = 30

    var id: Int { rawValue }

    static let `default`: PollingInterval = .fiveMinutes

    var seconds: TimeInterval { TimeInterval(rawValue * 60) }

    var label: String {
        switch self {
        case .oneMinute: return "1 minute"
        case .fiveMinutes: return "5 minutes"
        case .fifteenMinutes: return "15 minutes"
        case .thirtyMinutes: return "30 minutes"
        }
    }
}
