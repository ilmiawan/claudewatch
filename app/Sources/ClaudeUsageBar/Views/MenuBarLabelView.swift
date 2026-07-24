import SwiftUI

/// The always-visible menu bar content: icon + primary-metric usage percentage + reset
/// countdown — FR-1.1. Which metric drives this is user-configurable (FR-1.3, default
/// session). Icon color follows the neutral/amber/red threshold bands (FR-1.2), and an
/// icon-only mode can hide the text entirely while keeping the colored icon (FR-1.4).
struct MenuBarLabelView: View {
    @EnvironmentObject private var appModel: AppModel

    /// A once-a-minute clock that re-renders the countdown between network refreshes.
    /// NOTE: we deliberately do NOT use `TimelineView(.periodic)` here — inside a
    /// `MenuBarExtra` label it drives an unbounded layout-measurement → invalidate → render
    /// loop that pegs the CPU. A discrete `Timer.publish` tick that just bumps `now` is safe.
    @State private var now = Date()
    private let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "gauge.with.dots.needle.50percent")
                .foregroundStyle(iconColor ?? .primary)
            if !appModel.iconOnlyMode {
                Text(labelText(now: now))
            }
        }
        .onReceive(tick) { now = $0 }
    }

    /// The band color for the current primary metric's percentage, or `nil` to fall back to
    /// the system default tint (neutral band, or no data yet — never miscolor a "–" state).
    private var iconColor: Color? {
        guard appModel.authState == .signedIn, let window = appModel.primaryWindow else {
            return nil
        }
        return UsageColorBand.forPercentage(window.usedPercentage).color
    }

    private func labelText(now: Date) -> String {
        guard appModel.authState == .signedIn else {
            return "–"
        }
        guard let window = appModel.primaryWindow else {
            return appModel.isRefreshing ? "…" : "–"
        }
        let percent = Int(window.usedPercentage.rounded())
        let percentText = appModel.isStale ? "\(percent)%*" : "\(percent)%"

        // Show the reset countdown beside the percentage: "39% · 3h 12m".
        // Only when there's a future reset date — omit it entirely (percentage only) if the
        // window has no reset date or has already elapsed, to keep the bar clean.
        guard let countdown = Self.countdownText(window.resetsAt, now: now) else {
            return percentText
        }
        return "\(percentText) · \(countdown)"
    }

    /// Compact reset countdown for the menu bar (no "Resets in" prefix): "3h 12m", "12m",
    /// or "2d 4h". Returns `nil` when there's no future reset date to show — nil reset date,
    /// already elapsed, or a reset ≥ 7 days out (too coarse/verbose for the always-on bar).
    static func countdownText(_ resetsAt: Date?, now: Date = .now) -> String? {
        guard let resetsAt else { return nil }

        let remaining = resetsAt.timeIntervalSince(now)
        guard remaining > 0 else { return nil }

        let totalMinutes = Int(remaining / 60)
        let minutes = totalMinutes % 60
        let hours = (totalMinutes / 60) % 24
        let days = totalMinutes / (60 * 24)

        if days >= 7 {
            return nil
        } else if days >= 1 {
            return "\(days)d \(hours)h"
        } else if hours >= 1 {
            return "\(hours)h \(minutes)m"
        } else {
            return "\(minutes)m"
        }
    }
}
