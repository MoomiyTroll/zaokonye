// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Sugrob",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.executable(name: "Sugrob", targets: ["Sugrob"]),
               .library(name: "SnowCore", targets: ["SnowCore"])],
    targets: [
        .target(name: "SnowCore"),
        .executableTarget(name: "Sugrob", dependencies: ["SnowCore"],
                          resources: [.copy("Resources/Snow.metal")]),
        .executableTarget(name: "SnowCoreChecks", dependencies: ["SnowCore"], path: "Tests/SnowCoreChecks")
    ]
)
