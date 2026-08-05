// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClaudeUsageBar",
    platforms: [
        .macOS(.v13) // Ventura+ required for MenuBarExtra and SMAppService
    ],
    products: [
        .executable(name: "ClaudeUsageBar", targets: ["ClaudeUsageBar"]),
        .executable(name: "NotificationDedupHarness", targets: ["NotificationDedupHarness"]),
        .executable(name: "BackoffStalenessHarness", targets: ["BackoffStalenessHarness"])
    ],
    targets: [
        // Pure, UI/AppKit/SwiftUI-independent logic that needs to be exercised outside the
        // app itself — currently just the notification dedup engine (FR-4.3) + threshold
        // sanitization. Split out as its own library target (rather than living inside the
        // `ClaudeUsageBar` executable target) so `NotificationDedupHarness` can depend on it
        // without pulling in SwiftUI/AppKit — an executable target can't be linked against by
        // another executable target on this toolchain (confirmed: linking
        // `NotificationDedupHarness` against `ClaudeUsageBar` directly failed with undefined
        // symbols + "cannot link directly with 'SwiftUICore'"), and there'd be no reason to
        // drag the whole UI layer into a headless CLI harness anyway.
        .target(
            name: "ClaudeUsageBarCore",
            path: "Sources/ClaudeUsageBarCore"
        ),
        .executableTarget(
            name: "ClaudeUsageBar",
            dependencies: ["ClaudeUsageBarCore"],
            path: "Sources/ClaudeUsageBar",
            exclude: [
                "Resources/Info.plist" // Not a SwiftPM resource — see Resources/Info.plist
                                        // doc comment + README for how Xcode consumes it.
            ]
        ),
        // Deterministic proof for FR-4.3 (Plan 002 gate rule: dedup is the highest-risk item,
        // must be demonstrated with a controlled test, not asserted). A real XCTest/Swift
        // Testing target was tried first but neither framework is present in this environment
        // (Command Line Tools only, no full Xcode — confirmed: `swift test` fails with
        // "no such module 'XCTest'" and separately "no such module 'Testing'"). This plain
        // executable target has zero extra dependencies, imports `ClaudeUsageBarCore` (the
        // dedup engine's home — see that target's comment above) as an ordinary library, and
        // exits non-zero on any failed assertion so it works as a CI-style gate: run via
        // `swift run NotificationDedupHarness`.
        .executableTarget(
            name: "NotificationDedupHarness",
            dependencies: ["ClaudeUsageBarCore"],
            path: "Sources/NotificationDedupHarness"
        ),
        // Deterministic proof for Plan 002 Increment 3's two highest-risk items per the gate
        // rule: FR-3.3 backoff intervals must be observed growing (and capped), and FR-1.5/
        // FR-3.4 staleness presentation must never show a stale value indistinguishable from a
        // fresh one. Same rationale/pattern as `NotificationDedupHarness` above (no XCTest/
        // Swift Testing available in this Command-Line-Tools-only environment) — a plain
        // executable importing `ClaudeUsageBarCore`, exits non-zero on any failed assertion.
        .executableTarget(
            name: "BackoffStalenessHarness",
            dependencies: ["ClaudeUsageBarCore"],
            path: "Sources/BackoffStalenessHarness"
        )
    ]
)
