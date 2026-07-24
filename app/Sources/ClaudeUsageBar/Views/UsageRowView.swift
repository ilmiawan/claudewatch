import SwiftUI

/// Reusable row: label + progress bar + percentage + reset countdown.
/// Used for all four dropdown sections (session, weekly-all, Fable, credits) per FR-2.1/2.2.
struct UsageRowView: View {
    let title: String
    let usedPercentage: Double
    /// Optional because the live payload can send `resets_at: null` (confirmed on the Fable
    /// `limits[]` entry) and credits have no reset date at all — see
    /// `.claude/diagnosis/live-usage-payload.md`.
    let resetsAt: Date?
    /// Optional trailing detail shown instead of/alongside the percentage (e.g. "$3.20 / $10 cap" for credits — FR-2.3).
    let detailText: String?
    /// True when this section is the user's chosen primary metric (FR-1.3) — bolded title +
    /// an accent marker so the dropdown visually matches what's driving the menu bar.
    let isEmphasized: Bool

    init(title: String, usedPercentage: Double, resetsAt: Date?, detailText: String? = nil, isEmphasized: Bool = false) {
        self.title = title
        self.usedPercentage = usedPercentage
        self.resetsAt = resetsAt
        self.detailText = detailText
        self.isEmphasized = isEmphasized
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if isEmphasized {
                    Image(systemName: "star.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color.accentColor)
                }
                Text(title)
                    .font(.system(size: 12, weight: isEmphasized ? .bold : .medium))
                Spacer()
                Text(percentageText)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
            }

            ProgressView(value: min(max(usedPercentage, 0), 100), total: 100)
                .progressViewStyle(.linear)
                .tint(isEmphasized ? Color.accentColor : nil)

            HStack {
                if let detailText {
                    Text(detailText)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // TimelineView ticks the countdown every 60s so "Resets in 3h 12m" stays
                // accurate between the (up to 5-min) network refreshes, without a poll.
                TimelineView(.periodic(from: .now, by: 60)) { context in
                    Text(Self.resetText(resetsAt, now: context.date))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
    }

    private var percentageText: String {
        "\(Int(usedPercentage.rounded()))%"
    }

    /// Precise, human-readable time-until-reset built from the payload's `resets_at`.
    /// - `nil` reset date → "No reset date" (Fable `resets_at: null`, credits have none).
    /// - already elapsed → "Resetting…" (a refresh will land the new window shortly).
    /// - < 24h → "Resets in 3h 12m" (or "12m" under an hour).
    /// - < 7d  → "Resets in 2d 4h".
    /// - else  → an absolute date, e.g. "Resets Jul 23".
    static func resetText(_ resetsAt: Date?, now: Date = .now) -> String {
        guard let resetsAt else { return "No reset date" }

        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return "Resetting…" }

        let totalMinutes = Int(remaining / 60)
        let minutes = totalMinutes % 60
        let hours = (totalMinutes / 60) % 24
        let days = totalMinutes / (60 * 24)

        if days >= 7 {
            return "Resets \(resetsAt.formatted(.dateTime.month(.abbreviated).day()))"
        } else if days >= 1 {
            return "Resets in \(days)d \(hours)h"
        } else if hours >= 1 {
            return "Resets in \(hours)h \(minutes)m"
        } else {
            return "Resets in \(minutes)m"
        }
    }
}

/// Placeholder row for a section with no data yet (e.g. not signed in, or the section
/// wasn't present in this response — e.g. Fable/credits weren't derivable from `limits[]`/
/// `spend` on this account, per `.claude/diagnosis/live-usage-payload.md`).
struct UsageRowUnavailableView: View {
    let title: String
    let reason: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
            Text(reason)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
        }
    }
}
