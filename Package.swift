// swift-tools-version:5.10
import PackageDescription

// How Cadence is built where there is no Xcode: on Linux, for a server that
// keeps the tasks while every Mac is off. The Mac app is not built from here —
// that is `project.yml` — and both compile the same files, so there is one
// implementation of what a task is and not two.
//
// One module, and called `Cadence` like the app's, so that the same tests can
// `@testable import` it. The binary is `cadence`, as it is on a Mac.
let package = Package(
    name: "Cadence",
    products: [.executable(name: "cadence", targets: ["Cadence"])],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-crypto", from: "3.0.0"),
    ],
    targets: [
        .executableTarget(
            name: "Cadence",
            dependencies: [
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Crypto", package: "swift-crypto"),
            ],
            path: "Cadence",
            exclude: ["App", "Resources", "WebUI", "Update"],
            sources: [
                "CLI", "Domain", "Scheduling", "Server", "Store", "Sync",
                "Calendar/BusyEvent.swift",
                "Calendar/ReminderMirror.swift",
                "System/Preferences.swift",
                "Features/Web/AgentAccess.swift",
                "Features/Web/DeviceLedger.swift",
                "Features/Web/LocalAddresses.swift",
                "Features/Web/PushAccess.swift",
                "Features/Web/WebAssets.swift",
                "Features/Web/WebBridge.swift",
                "Features/Web/WebServer.swift",
                "Features/Web/WebSharing.swift",
                "Features/Web/WidgetAccess.swift",
            ]
        ),
        .testTarget(
            name: "CadenceTests",
            dependencies: ["Cadence", .product(name: "GRDB", package: "GRDB.swift")],
            path: "Tests/CadenceTests",
            // Each of these is about something only a Mac has.
            exclude: [
                "CommandLineToolTests.swift",
                "LiveRemindersTests.swift",
                "UpdaterTests.swift",
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
