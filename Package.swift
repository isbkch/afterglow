// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Afterglow",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "AfterglowCore", linkerSettings: [.linkedLibrary("sqlite3"), .linkedLibrary("z")]),
        .executableTarget(name: "Afterglow", dependencies: ["AfterglowCore"]),
        .testTarget(name: "AfterglowCoreTests", dependencies: ["AfterglowCore"]),
        .testTarget(name: "AfterglowTests", dependencies: ["Afterglow", "AfterglowCore"]),
    ],
    swiftLanguageModes: [.v5]
)
