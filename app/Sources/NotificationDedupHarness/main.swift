import Foundation
import ClaudeUsageBarCore

// Deterministic proof for FR-4.3 ("one notification per threshold per reset window, no
// repeats") — Plan 002's gate rule flags dedup as the highest-risk correctness item and
// requires a controlled test, not just an assertion in a report.
//
// This is a plain executable (not an XCTest/Swift Testing target) because neither test
// framework is available in this environment — Command Line Tools only, no full Xcode
// installed. `swift test` was tried first and failed both ways:
//   error: no such module 'XCTest'
//   error: no such module 'Testing'
// This harness needs zero extra dependencies: it imports `ClaudeUsageBar` as an ordinary
// library (see the `public` markers added to `NotificationDedupEngine`/`NotificationThresholds`
// for exactly this purpose) and feeds synthetic (percentage, resetsAt) sequences into
// `NotificationDedupEngine.evaluate` exactly the way `AppModel.evaluateNotifications` does on
// every poll. Each scenario prints PASS/FAIL; the process exits 1 if anything failed, so this
// doubles as a CI-style gate — run via `swift run -c release NotificationDedupHarness`.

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

let thresholds = NotificationThresholds.defaults // [80, 95, 100]

// MARK: - Scenario 1: fires at each configured default threshold

section("Scenario 1 — fires at each default threshold (FR-4.1)")
do {
    var state = NotificationDedupEngine.MetricState()
    let resetsAt = Date(timeIntervalSince1970: 1_000_000)
    let sequence: [(Double, [Int])] = [
        (10, []), (79, []), (80, [80]), (94, []), (95, [95]), (100, [100]),
    ]
    for (percentage, expected) in sequence {
        let (evaluation, newState) = NotificationDedupEngine.evaluate(
            percentage: percentage, resetsAt: resetsAt, thresholds: thresholds, previous: state
        )
        check("at \(Int(percentage))% fires \(expected)", evaluation.crossedThresholds == expected,
              detail: "got \(evaluation.crossedThresholds)")
        state = newState
    }
}

// MARK: - Scenario 2: crossing once, staying above it across ~20 polls, fires exactly once (core FR-4.3 claim)

section("Scenario 2 — 20 polls plateaued around 80% fires threshold exactly once (FR-4.3 core claim)")
do {
    var state = NotificationDedupEngine.MetricState()
    let resetsAt = Date(timeIntervalSince1970: 2_000_000)
    var allFired: [Int] = []
    let percentages = [79.0, 80.0, 80.0, 81.0, 82.0, 80.0, 79.9, 80.1, 83.0, 80.0,
                        80.0, 80.0, 82.5, 80.0, 79.5, 80.0, 81.2, 80.0, 80.0, 80.0]
    for percentage in percentages {
        let (evaluation, newState) = NotificationDedupEngine.evaluate(
            percentage: percentage, resetsAt: resetsAt, thresholds: thresholds, previous: state
        )
        allFired.append(contentsOf: evaluation.crossedThresholds)
        state = newState
    }
    check("80% fires exactly once across 20 fluctuating polls", allFired == [80], detail: "got \(allFired)")
}

// MARK: - Scenario 3: fluctuating above/below threshold without a real reset does not refire

section("Scenario 3 — fluctuating above/below 80% with resetsAt held constant does not refire")
do {
    var state = NotificationDedupEngine.MetricState()
    let resetsAt = Date(timeIntervalSince1970: 3_000_000)
    var allFired: [Int] = []
    let percentages = [78.0, 80.0, 79.0, 81.0, 78.5, 80.2, 79.8]
    for percentage in percentages {
        let (evaluation, newState) = NotificationDedupEngine.evaluate(
            percentage: percentage, resetsAt: resetsAt, thresholds: thresholds, previous: state
        )
        allFired.append(contentsOf: evaluation.crossedThresholds)
        state = newState
    }
    check("80% fires exactly once despite dropping back below it repeatedly", allFired == [80], detail: "got \(allFired)")
}

// MARK: - Scenario 4: jump across multiple thresholds in one evaluation

section("Scenario 4 — single jump to 97% fires 80 and 95 together, not 100")
do {
    var state = NotificationDedupEngine.MetricState()
    let resetsAt = Date(timeIntervalSince1970: 4_000_000)
    let (evaluation, newState) = NotificationDedupEngine.evaluate(
        percentage: 97, resetsAt: resetsAt, thresholds: thresholds, previous: state
    )
    check("97% in one jump fires [80, 95]", evaluation.crossedThresholds == [80, 95], detail: "got \(evaluation.crossedThresholds)")
    state = newState
    let (evaluation2, _) = NotificationDedupEngine.evaluate(
        percentage: 97, resetsAt: resetsAt, thresholds: thresholds, previous: state
    )
    check("staying at 97% fires nothing new", evaluation2.crossedThresholds == [], detail: "got \(evaluation2.crossedThresholds)")
}

// MARK: - Scenario 5: resetsAt change re-arms every threshold for the new window

section("Scenario 5 — resets_at change re-arms thresholds for the new window (FR-4.3 window semantics)")
do {
    var state = NotificationDedupEngine.MetricState()
    let windowOne = Date(timeIntervalSince1970: 5_000_000)
    let windowTwo = Date(timeIntervalSince1970: 5_018_000)

    let (eval1, state1) = NotificationDedupEngine.evaluate(percentage: 85, resetsAt: windowOne, thresholds: thresholds, previous: state)
    check("window 1: 85% fires [80]", eval1.crossedThresholds == [80], detail: "got \(eval1.crossedThresholds)")
    state = state1

    let (eval2, state2) = NotificationDedupEngine.evaluate(percentage: 86, resetsAt: windowOne, thresholds: thresholds, previous: state)
    check("window 1: staying above 80% fires nothing new", eval2.crossedThresholds == [], detail: "got \(eval2.crossedThresholds)")
    state = state2

    let (eval3, state3) = NotificationDedupEngine.evaluate(percentage: 5, resetsAt: windowTwo, thresholds: thresholds, previous: state)
    check("new resets_at + low percentage is detected as a reset", eval3.didReset)
    check("5% in the new window fires nothing", eval3.crossedThresholds == [], detail: "got \(eval3.crossedThresholds)")
    state = state3

    let (eval4, _) = NotificationDedupEngine.evaluate(percentage: 82, resetsAt: windowTwo, thresholds: thresholds, previous: state)
    check("window 2: 82% fires [80] again (dedup state was cleared)", eval4.crossedThresholds == [80], detail: "got \(eval4.crossedThresholds)")
}

// MARK: - Scenario 6: no resetsAt at all (Fable/credits-style) — percentage-drop fallback

section("Scenario 6 — no resets_at (Fable/credits-style): percentage-drop fallback detects reset")
do {
    var state = NotificationDedupEngine.MetricState()
    let (eval1, state1) = NotificationDedupEngine.evaluate(percentage: 90, resetsAt: nil, thresholds: thresholds, previous: state)
    check("90% (no resets_at) fires [80]", eval1.crossedThresholds == [80], detail: "got \(eval1.crossedThresholds)")
    state = state1

    let (eval2, state2) = NotificationDedupEngine.evaluate(percentage: 92, resetsAt: nil, thresholds: thresholds, previous: state)
    check("rising further to 92% fires nothing new, no reset", eval2.crossedThresholds == [] && !eval2.didReset)
    state = state2

    let (eval3, state3) = NotificationDedupEngine.evaluate(percentage: 3, resetsAt: nil, thresholds: thresholds, previous: state)
    check("drop to 3% with no resets_at is treated as a reset", eval3.didReset)
    state = state3

    let (eval4, _) = NotificationDedupEngine.evaluate(percentage: 85, resetsAt: nil, thresholds: thresholds, previous: state)
    check("85% after the heuristic-detected reset fires [80] again", eval4.crossedThresholds == [80], detail: "got \(eval4.crossedThresholds)")
}

// MARK: - Scenario 7: first-ever observation never emits a spurious reset

section("Scenario 7 — first-ever observation of a metric never reports a reset")
do {
    let state = NotificationDedupEngine.MetricState()
    let (evaluation, _) = NotificationDedupEngine.evaluate(percentage: 10, resetsAt: nil, thresholds: thresholds, previous: state)
    check("first observation: didReset == false", !evaluation.didReset)
}

// MARK: - Scenario 8: custom (user-edited) threshold list is respected

section("Scenario 8 — custom threshold list [50, 90] is respected")
do {
    var state = NotificationDedupEngine.MetricState()
    let custom = [50, 90]
    let resetsAt = Date(timeIntervalSince1970: 6_000_000)
    let (eval1, state1) = NotificationDedupEngine.evaluate(percentage: 55, resetsAt: resetsAt, thresholds: custom, previous: state)
    check("55% against [50, 90] fires [50]", eval1.crossedThresholds == [50], detail: "got \(eval1.crossedThresholds)")
    state = state1
    let (eval2, _) = NotificationDedupEngine.evaluate(percentage: 80, resetsAt: resetsAt, thresholds: custom, previous: state)
    check("80% against [50, 90] fires nothing (80 is not a configured threshold)", eval2.crossedThresholds == [], detail: "got \(eval2.crossedThresholds)")
}

// MARK: - Scenario 9: full realistic simulation across two windows, ~22 polls, every 5 minutes

section("Scenario 9 — full simulation: 22 polls across 2 windows, each threshold fires exactly once per window")
do {
    var state = NotificationDedupEngine.MetricState()
    let windowOne = Date(timeIntervalSince1970: 7_000_000)
    let windowTwo = Date(timeIntervalSince1970: 7_018_000)
    let polls: [(Double, Date)] = [
        (10, windowOne), (35, windowOne), (60, windowOne), (75, windowOne),
        (80, windowOne), (81, windowOne), (83, windowOne), (85, windowOne),
        (90, windowOne), (94, windowOne), (95, windowOne), (96, windowOne),
        (99, windowOne), (100, windowOne), (100, windowOne), (100, windowOne),
        (2, windowTwo), (20, windowTwo), (50, windowTwo), (80, windowTwo),
        (80, windowTwo), (95, windowTwo), (100, windowTwo),
    ]
    var allFired: [Int] = []
    var resetCount = 0
    for (percentage, resetsAt) in polls {
        let (evaluation, newState) = NotificationDedupEngine.evaluate(
            percentage: percentage, resetsAt: resetsAt, thresholds: thresholds, previous: state
        )
        allFired.append(contentsOf: evaluation.crossedThresholds)
        if evaluation.didReset { resetCount += 1 }
        state = newState
    }
    check("fires [80, 95, 100, 80, 95, 100] across the two windows", allFired == [80, 95, 100, 80, 95, 100], detail: "got \(allFired)")
    check("exactly one reset event detected", resetCount == 1, detail: "got \(resetCount)")
}

// MARK: - Scenario 10: NotificationThresholds.sanitize

section("Scenario 10 — NotificationThresholds.sanitize")
do {
    let sanitized = NotificationThresholds.sanitize([95, 80, 80, 100, 0, 101, -5])
    check("sanitize sorts, dedupes, clamps to 1...100", sanitized == [80, 95, 100], detail: "got \(sanitized)")

    let empty = NotificationThresholds.sanitize([])
    check("sanitize([]) falls back to defaults", empty == NotificationThresholds.defaults, detail: "got \(empty)")

    let allInvalid = NotificationThresholds.sanitize([0, -1, 101, 500])
    check("sanitize(all out of range) falls back to defaults", allInvalid == NotificationThresholds.defaults, detail: "got \(allInvalid)")
}

// MARK: - Summary

print("\n----------------------------------------")
print("\(scenarioCount - failureCount)/\(scenarioCount) checks passed")
if failureCount > 0 {
    print("RESULT: FAIL (\(failureCount) failing check(s))")
    exit(1)
} else {
    print("RESULT: PASS — FR-4.3 dedup behavior verified deterministically.")
    exit(0)
}
