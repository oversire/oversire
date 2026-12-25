// swift-tools-version: 6.0
import PackageDescription

// Only OverSireApp imports AppKit and knows the concrete adapters.
// Provider targets import only OverSireCore.
let package = Package(
    name: "OverSire",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "oversire", targets: ["OverSireApp"]),
    ],
    // SwiftTerm draws the live terminal of a session (OVERSIRE-285). Only OverSireApp links it.
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.20.0"),
    ],
    targets: [
        .target(name: "OverSireCore"),
        .target(name: "OverSireSync", dependencies: ["OverSireCore"]),
        .target(name: "OverSireAI", dependencies: ["OverSireCore"]),
        .target(name: "RuntimeDaemon", dependencies: ["OverSireCore"], path: "Sources/Providers/RuntimeDaemon"),
        .executableTarget(
            name: "OverSireApp",
            dependencies: ["OverSireCore", "OverSireSync", "OverSireAI", "RuntimeDaemon",
                           .product(name: "SwiftTerm", package: "SwiftTerm")],
            // The UI code predates strict concurrency. It moves to .v6 page by page.
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: ["Cocoa", "UserNotifications", "Network", "Carbon", "WebKit", "ScreenCaptureKit", "Speech", "CoreImage", "ServiceManagement"].map { .linkedFramework($0) }
        ),
        // The menu bar shim (OVERSIRE-1205). It imports no target of this package.
        .executableTarget(name: "OverSireShim",
                          linkerSettings: ["Cocoa", "UserNotifications", "Network", "Carbon", "ScreenCaptureKit", "ServiceManagement"].map { .linkedFramework($0) }),
        .testTarget(name: "OverSireShimTests", dependencies: ["OverSireShim"]),

        .target(name: "OverSireTestKit", dependencies: ["OverSireCore", "OverSireSync", "OverSireAI"]),

        .testTarget(name: "OverSireAppTests", dependencies: ["OverSireApp", "OverSireSync", "OverSireTestKit", "RuntimeDaemon"], exclude: ["Fixtures"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "OverSireCoreTests", dependencies: ["OverSireCore", "OverSireTestKit"]),
        .testTarget(name: "OverSireSyncTests", dependencies: ["OverSireSync", "OverSireTestKit"]),
        .testTarget(name: "OverSireAITests", dependencies: ["OverSireAI", "OverSireTestKit"], exclude: ["Fixtures"]),
        .testTarget(name: "OverSireTestKitTests", dependencies: ["OverSireTestKit"]),
        .testTarget(name: "RuntimeDaemonTests", dependencies: ["RuntimeDaemon", "OverSireTestKit"]),
        .testTarget(name: "ContractTests", dependencies: ["OverSireCore", "OverSireAI", "OverSireTestKit"]),
        .testTarget(name: "LiveTests", dependencies: ["OverSireAI", "RuntimeDaemon", "OverSireTestKit"]),
    ],
    swiftLanguageModes: [.v6]
)
