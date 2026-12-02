// swift-tools-version: 6.2
import PackageDescription

// The tests are an executable rather than a .testTarget because this project
// builds with the Command Line Tools alone, which ship neither XCTest nor the
// swift-testing runtime. `tests/run-tests.sh` runs it.
let package = Package(
    name: "GameBeyondApp",
    platforms: [.macOS(.v26)],
    dependencies: [
        // self-updates; a prebuilt binary framework, so no Xcode is needed
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        // Foundation, Darwin and CryptoKit only; no domain knowledge.
        .target(
            name: "GameBeyondSystem",
            path: "Sources/GameBeyondSystem"
        ),
        // Domain logic shared by the command line and, later, the app.
        .target(
            name: "GameBeyondKit",
            dependencies: ["GameBeyondSystem"],
            path: "Sources/GameBeyondKit"
        ),
        // the runtime's Swift half, reached from bin/gamebeyond through libexec/gamebeyond
        .executableTarget(
            name: "gamebeyond",
            dependencies: ["GameBeyondKit"],
            path: "Sources/gamebeyond"
        ),
        // Pure logic, kept free of AppKit so it can be exercised directly.
        .target(
            name: "GameBeyondCore",
            path: "Sources/GameBeyondCore"
        ),
        .executableTarget(
            name: "GameBeyondApp",
            dependencies: ["GameBeyondCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/GameBeyondApp",
            // app/bin/build-app embeds Sparkle.framework in Contents/Frameworks
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .target(
            name: "TestHarness",
            path: "Tests/TestHarness"
        ),
        .executableTarget(
            name: "GameBeyondCoreTests",
            dependencies: ["GameBeyondCore", "TestHarness"],
            path: "Tests/GameBeyondCoreTests"
        ),
        .executableTarget(
            name: "GameBeyondKitTests",
            dependencies: ["GameBeyondKit", "GameBeyondSystem", "TestHarness"],
            path: "Tests/GameBeyondKitTests"
        )
    ]
)
