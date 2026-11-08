// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Tryflake",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Tryflake", targets: ["Tryflake"])],
    targets: [
        .target(name: "SnowCore"),
        .executableTarget(name: "Tryflake", dependencies: ["SnowCore"],
                          resources: [.copy("Resources/Snow.metal")]),
        .executableTarget(name: "SnowCoreChecks", dependencies: ["SnowCore"], path: "Tests/SnowCoreChecks")
    ]
)
