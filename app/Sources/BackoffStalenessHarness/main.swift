import Foundation
import ClaudeUsageBarCore

// Deterministic proof for Plan 002 Increment 3's two highest-risk gate items:
//   - FR-3.3: repeated failures trigger exponential backoff; intervals must be observed
//     growing and capped, not just asserted.
//   - FR-1.5 / FR-3.4: a stale cached value must never be presented indistinguishably from a
//     fresh one (dimmed icon + explicit "*" marker).
//
// Same rationale as `NotificationDedupHarness`: no XCTest/Swift Testing module is available
// in this Command-Line-Tools-only environment (`swift test` fails both ways). This is a plain
// executable importing `ClaudeUsageBarCore` as an ordinary library dependency, printing
// PASS/FAIL per check and exiting non-zero on any failure — run via
// `swift run -c release BackoffStalenessHarness`.

var failureCount = 0
var scenarioCount = 0

func check(_ name: String, _ condition: @autoclosure () -> Bool, detail: @autoclosure () -> String = "") {
    scenarioCount += 1
    if condition() {
        print("  PASS  \(name)")
    } else {
        failureCount += 1
        let extra = detail()
        print("  FAIL  \(name)\(extra.isEmpty ? "" : " — \(extra)")")
    }
}

func section(_ title: String) {
    print("\n== \(title) ==")
}

// MARK: - BackoffSchedule (FR-3.3)

section("Scenario 1 — no failures yet returns the base interval unchanged")
do {
    let base: TimeInterval = 300 // 5 minutes, the default polling interval
    let interval = BackoffSchedule.interval(baseInterval: base, consecutiveFailures: 0)
    check("0 failures => base interval (300s)", interval == base, detail: "got \(interval)")
}

section("Scenario 2 — intervals strictly grow with each additional consecutive failure, until capped")
do {
    let base: TimeInterval = 60 // 1-minute floor, the fastest a user can configure
    var previous: TimeInterval = base
    var allGrew = true
    var reachedCap = false
    for failures in 1...12 {
        let interval = BackoffSchedule.interval(baseInterval: base, consecutiveFailures: failures)
        if interval < previous { allGrew = false }
        if interval == BackoffSchedule.maxInterval { reachedCap = true }
        previous = interval
    }
    check("intervals are monotonically non-decreasing across 12 consecutive failures", allGrew)
    check("schedule reaches the cap (\(BackoffSchedule.maxInterval)s) within 12 failures", reachedCap)
}

section("Scenario 3 — backoff is capped: never exceeds maxInterval no matter how many failures")
do {
    let base: TimeInterval = 300
    let interval50 = BackoffSchedule.interval(baseInterval: base, consecutiveFailures: 50)
    let interval1000 = BackoffSchedule.interval(baseInterval: base, consecutiveFailures: 1000)
    check("50 consecutive failures capped at maxInterval", interval50 == BackoffSchedule.maxInterval, detail: "got \(interval50)")
    check("1000 consecutive failures still capped at maxInterval (no runaway growth / overflow)", interval1000 == BackoffSchedule.maxInterval, detail: "got \(interval1000)")
}

section("Scenario 4 — exact doubling schedule against a known base (endpoint not hammered)")
do {
    let base: TimeInterval = 60
    let expected: [TimeInterval] = [120, 240, 480, 960, 1800, 1800] // 60*2^failures, capped at 1800 (30min)
    var actual: [TimeInterval] = []
    for failures in 1...6 {
        actual.append(BackoffSchedule.interval(baseInterval: base, consecutiveFailures: failures))
    }
    check("60s base doubles per failure and caps at 1800s", actual == expected, detail: "got \(actual)")
}

section("Scenario 5 — a single failure already exceeds the base interval (not hammering on the very first retry)")
do {
    let base: TimeInterval = 60
    let interval = BackoffSchedule.interval(baseInterval: base, consecutiveFailures: 1)
    check("first failure's retry interval > base interval", interval > base, detail: "got \(interval), base \(base)")
}

// MARK: - StalenessPresenter (FR-1.5 / FR-3.4)

section("Scenario 6 — no snapshot at all: never shows a number, never claims staleness")
do {
    let presentation = StalenessPresenter.present(hasSnapshot: false, lastRefreshFailed: false)
    check("hasNoData is true", presentation.hasNoData)
    check("isShowingStaleValue is false (nothing to be stale)", !presentation.isShowingStaleValue)
    check("iconShouldDim is false", !presentation.iconShouldDim)

    // Even if the caller (bug) claims the phantom last refresh "failed", there is still no
    // data — must not fabricate a stale number out of nothing.
    let presentationEvenIfFailed = StalenessPresenter.present(hasSnapshot: false, lastRefreshFailed: true)
    check("no snapshot + failed flag still reports hasNoData, not stale", presentationEvenIfFailed.hasNoData && !presentationEvenIfFailed.isShowingStaleValue)
}

section("Scenario 7 — snapshot present, last refresh succeeded: presented as fresh, not dimmed")
do {
    let presentation = StalenessPresenter.present(hasSnapshot: true, lastRefreshFailed: false)
    check("hasNoData is false", !presentation.hasNoData)
    check("isShowingStaleValue is false", !presentation.isShowingStaleValue)
    check("iconShouldDim is false", !presentation.iconShouldDim)
    let text = StalenessPresenter.percentageText(42, presentation: presentation)
    check("fresh value has no staleness marker", text == "42%", detail: "got \(text)")
}

section("Scenario 8 — snapshot present, last refresh FAILED: this is the core FR-1.5/FR-3.4 claim")
do {
    let presentation = StalenessPresenter.present(hasSnapshot: true, lastRefreshFailed: true)
    check("hasNoData is false (cached value still shown, never blank)", !presentation.hasNoData)
    check("isShowingStaleValue is true", presentation.isShowingStaleValue)
    check("iconShouldDim is true (FR-1.5: dimmed icon)", presentation.iconShouldDim)
    let text = StalenessPresenter.percentageText(42, presentation: presentation)
    check("stale value carries the explicit marker, never identical to fresh 42%", text == "42%*" && text != "42%", detail: "got \(text)")
}

section("Scenario 9 — the core non-misleading guarantee: fresh and stale text for the same percentage always differ")
do {
    for pct in [0, 1, 42, 79, 80, 95, 100] {
        let fresh = StalenessPresenter.percentageText(pct, presentation: StalenessPresenter.present(hasSnapshot: true, lastRefreshFailed: false))
        let stale = StalenessPresenter.percentageText(pct, presentation: StalenessPresenter.present(hasSnapshot: true, lastRefreshFailed: true))
        check("at \(pct)%, stale text differs from fresh text", fresh != stale, detail: "fresh=\(fresh) stale=\(stale)")
    }
}

// MARK: - Summary

print("\n----------------------------------------")
print("\(scenarioCount - failureCount)/\(scenarioCount) checks passed")
if failureCount > 0 {
    print("RESULT: FAIL (\(failureCount) failing check(s))")
    exit(1)
} else {
    print("RESULT: PASS — FR-3.3 backoff growth/cap and FR-1.5/FR-3.4 staleness presentation verified deterministically.")
    exit(0)
}
