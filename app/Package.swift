// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "ClaudeUsageBar",
    platforms: [
        .macOS(.v13) // Ventura+ required for MenuBarExtra and SMAppService
    ],
    products: [
        .executable(name: "ClaudeUsageBar", targets: ["ClaudeUsageBar"])
    ],
    targets: [
        .executableTarget(
            name: "ClaudeUsageBar",
            path: "Sources/ClaudeUsageBar",
            exclude: [
                "Resources/Info.plist" // Not a SwiftPM resource — see Resources/Info.plist
                                        // doc comment + README for how Xcode consumes it.
            ]
        )
    ]
)
