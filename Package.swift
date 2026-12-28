// swift-tools-version: 6.0
import PackageDescription

// The menu bar shim: Apple system frameworks only, no Swift package.
let package = Package(
    name: "OverSire",
    platforms: [.macOS(.v13)],
    products: [
        // The binary of OverSire.app. The updater of an installed app needs this name.
        .executable(name: "oversire", targets: ["OverSireShim"]),
    ],
    targets: [
        .executableTarget(name: "OverSireShim",
                          linkerSettings: ["Cocoa", "UserNotifications", "Network", "Carbon", "ScreenCaptureKit", "ServiceManagement", "WebKit"].map { .linkedFramework($0) }),
        .testTarget(name: "OverSireShimTests", dependencies: ["OverSireShim"], exclude: ["fixtures"]),
    ],
    swiftLanguageModes: [.v6]
)
