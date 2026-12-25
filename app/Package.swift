// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Shizumi",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.0"),
        // Updates outside the App Store. Only the executable links it.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.11.0"),
    ],
    targets: [
        // Interface language and the English texts (L). Foundation only, so every module can use it.
        .target(name: "ShizumiLocalization", path: "Sources/ShizumiLocalization"),
        // Pure domain. Must not import GRDB or SwiftUI.
        .target(name: "ShizumiCore", dependencies: ["ShizumiLocalization"], path: "Sources/ShizumiCore"),
        .target(
            name: "ShizumiStore",
            dependencies: ["ShizumiCore", "ShizumiLocalization", .product(name: "GRDB", package: "GRDB.swift")],
            path: "Sources/ShizumiStore"
        ),
        .target(name: "ShizumiDesign", dependencies: ["ShizumiLocalization"], path: "Sources/ShizumiDesign"),
        // Views and view models live in a library so tests can reach them.
        .target(
            name: "ShizumiApp", dependencies: ["ShizumiCore", "ShizumiStore", "ShizumiDesign", "ShizumiLocalization"],
            path: "Sources/ShizumiApp"),
        .executableTarget(
            name: "Shizumi",
            dependencies: ["ShizumiApp", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Shizumi",
            // scripts/bundle/bundle.sh copies Sparkle.framework into Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // Developer tool: renders every screen to PNG off-screen (make snapshots).
        .executableTarget(name: "ShizumiSnapshots", dependencies: ["ShizumiApp"], path: "Sources/ShizumiSnapshots"),
        // Test and benchmark helper: the durability probe and the seed of the reference data set.
        .executableTarget(name: "ShizumiProbe", dependencies: ["ShizumiStore"], path: "Sources/ShizumiProbe"),
        .testTarget(name: "ShizumiCoreTests", dependencies: ["ShizumiCore"]),
        .testTarget(name: "ShizumiStoreTests", dependencies: ["ShizumiStore"]),
        .testTarget(name: "ShizumiAppTests", dependencies: ["ShizumiApp"]),
    ],
    swiftLanguageModes: [.v6]
)
