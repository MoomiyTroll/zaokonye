// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Zaokonye",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Zaokonye", targets: ["Zaokonye"])],
    targets: [
        .target(name: "SnowCore"),
        // Snow.metal is copied into the app by scripts/build.sh and compiled at launch. It is not a SwiftPM
        // resource: the generated accessor would bake the builder's absolute folder path into the binary.
        .executableTarget(name: "Zaokonye", dependencies: ["SnowCore"], exclude: ["Resources"]),
        // Physics checks without XCTest: they run with Command Line Tools alone.
        .executableTarget(name: "SnowCoreChecks", dependencies: ["SnowCore"], path: "Tests/SnowCoreChecks"),
        .testTarget(name: "ZaokonyeTests", dependencies: ["Zaokonye", "SnowCore"])
    ]
)
