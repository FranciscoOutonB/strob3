// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Foton",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Foton", targets: ["Foton"]),
        .executable(name: "VirtualCDJ", targets: ["VirtualCDJ"]),
        .library(name: "FotonCore", targets: ["FotonCore"]),
    ],
    targets: [
        .target(name: "FotonCore"),
        .executableTarget(name: "Foton", dependencies: ["FotonCore"]),
        .executableTarget(name: "VirtualCDJ", dependencies: ["FotonCore"]),
        .testTarget(name: "FotonCoreTests", dependencies: ["FotonCore"]),
    ],
    swiftLanguageModes: [.v5]
)
