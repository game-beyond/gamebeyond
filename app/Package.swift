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
        .executableTarget(
            name: "GameBeyondCoreTests",
            dependencies: ["GameBeyondCore"],
            path: "Tests/GameBeyondCoreTests"
        )
    ]
)
