// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RAMBrief",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "RAMBrief", targets: ["BellekIzleyici"])
    ],
    targets: [
        .target(name: "BellekCore"),
        .executableTarget(name: "BellekIzleyici", dependencies: ["BellekCore"]),
        .testTarget(name: "BellekCoreTests", dependencies: ["BellekCore"]),
        .testTarget(name: "BellekIzleyiciTests", dependencies: ["BellekIzleyici", "BellekCore"])
    ]
)
