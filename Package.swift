// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sugrob",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Sugrob", targets: ["Sugrob"])],
    targets: [
        .target(name: "SnowCore"),
        .executableTarget(name: "Sugrob", dependencies: ["SnowCore"],
                          resources: [.copy("Resources/Snow.metal")]),
        .executableTarget(name: "SnowCoreChecks", dependencies: ["SnowCore"], path: "Tests/SnowCoreChecks")
    ]
)
