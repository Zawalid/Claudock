// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ClaudeAccounts",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ClaudeAccountsCore", targets: ["ClaudeAccountsCore"]),
        .executable(name: "claude-accounts", targets: ["claude-accounts"]),
        .executable(name: "ClaudeLauncher", targets: ["ClaudeLauncher"]),
        .executable(name: "ClaudeAccountsApp", targets: ["ClaudeAccountsApp"]),
    ],
    dependencies: [
        // In-app updates, used by the app target only.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.9.0")
    ],
    targets: [
        .target(name: "ClaudeAccountsCore"),
        .executableTarget(
            name: "claude-accounts",
            dependencies: ["ClaudeAccountsCore"]
        ),
        // The template every launcher app is copied from. It only reads its own Info.plist.
        .executableTarget(
            name: "ClaudeLauncher",
            dependencies: ["ClaudeAccountsCore"]
        ),
        // Model and views of the window. Holds no engine logic; it calls ClaudeAccountsCore.
        .target(
            name: "ClaudeAccountsUI",
            dependencies: ["ClaudeAccountsCore"]
        ),
        // Only the @main App, its window scene and the updater.
        .executableTarget(
            name: "ClaudeAccountsApp",
            dependencies: ["ClaudeAccountsUI", .product(name: "Sparkle", package: "Sparkle")]
        ),
        .testTarget(
            name: "ClaudeAccountsUITests",
            dependencies: ["ClaudeAccountsUI", "ClaudeAccountsCore"]
        ),
        .testTarget(
            name: "ClaudeAccountsCoreTests",
            // The CLI and launcher tests run the built binaries, so they must be built before the tests run.
            dependencies: ["ClaudeAccountsCore", "claude-accounts", "ClaudeLauncher"]
        ),
    ]
)
