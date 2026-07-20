// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "pager",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "pager",
            exclude: ["Info.plist"],
            // The daemon is almost all Objective-C delegate surface
            // (NSApplication, UNUserNotificationCenter, DistributedNotificationCenter
            // selectors), all driven on the main runloop. Swift 5 mode keeps
            // that witness-matching friction out of v1; tighten to v6 later.
            swiftSettings: [.swiftLanguageMode(.v5)],
            plugins: [.plugin(name: "BuildMetadata")]
        ),
        .plugin(
            name: "BuildMetadata",
            capability: .buildTool()
        )
    ]
)
