import Foundation

/// Decides how a cached usage value should be presented after a refresh outcome — FR-1.5
/// ("stale/failed data state: dimmed icon instead of a misleading number") and FR-3.4
/// ("cached values shown with an explicit staleness marker on failed refresh"). Pure function
/// of (has-data, last-refresh-succeeded), no view/AppKit dependency, so the one claim that
/// actually matters — a stale value is never presented identically to a fresh one — is
/// checkable deterministically (see `Sources/BackoffStalenessHarness/main.swift`).
public enum StalenessPresenter {
    /// What the menu bar / dropdown should show for a given data + freshness combination.
    public struct Presentation: Equatable {
        /// True when there is no usable percentage to show at all (never signed in yet, or
        /// signed in but no successful fetch has ever completed) — renders as "–", not a number.
        public let hasNoData: Bool
        /// True when a percentage IS being shown, but it's a cached value from a refresh that
        /// is no longer current (the most recent refresh attempt failed). Drives the dimmed
        /// icon (FR-1.5) and the explicit "*" staleness suffix (FR-3.4).
        public let isShowingStaleValue: Bool
        /// The icon should render at reduced opacity — FR-1.5's "dimmed icon" — precisely
        /// when a stale value is on screen. Never true when there's no data (nothing to dim)
        /// and never true when the value is fresh.
        public var iconShouldDim: Bool { isShowingStaleValue }

        public init(hasNoData: Bool, isShowingStaleValue: Bool) {
            self.hasNoData = hasNoData
            self.isShowingStaleValue = isShowingStaleValue
        }
    }

    /// - Parameters:
    ///   - hasSnapshot: whether any cached snapshot exists (in-memory cache per FR-3.4/Phase 1).
    ///   - lastRefreshFailed: whether the most recent refresh attempt (scheduled or manual)
    ///     failed — this is what makes an on-screen cached value "stale" rather than "fresh".
    public static func present(hasSnapshot: Bool, lastRefreshFailed: Bool) -> Presentation {
        guard hasSnapshot else {
            // No data at all — never fabricate staleness for a value that doesn't exist.
            return Presentation(hasNoData: true, isShowingStaleValue: false)
        }
        return Presentation(hasNoData: false, isShowingStaleValue: lastRefreshFailed)
    }

    /// Formats a percentage for display, appending the explicit staleness marker (FR-3.4) only
    /// when the presentation says the value is stale — this is the single choke point that
    /// guarantees a stale number is never emitted without its marker attached.
    public static func percentageText(_ percentage: Int, presentation: Presentation) -> String {
        presentation.isShowingStaleValue ? "\(percentage)%*" : "\(percentage)%"
    }
}
