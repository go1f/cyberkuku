// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Mokuku",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Mokuku", targets: ["Mokuku"]),
        .executable(name: "PostureCoreChecks", targets: ["PostureCoreChecks"])
    ],
    targets: [
        .target(name: "PostureCore"),
        .executableTarget(name: "MokukuUpdateInstaller", dependencies: ["PostureCore"]),
        .executableTarget(name: "Mokuku", dependencies: ["PostureCore"]),
        // Dependency-free native checks also run with Command Line Tools alone.
        .executableTarget(name: "PostureCoreChecks", dependencies: ["PostureCore"], path: "Tests/PostureCoreTests")
    ]
)
