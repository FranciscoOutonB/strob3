// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Ableton Link (GPLv2+) is compiled in only when its SDK is in Vendor/AbletonLink, which stays out of git
// (see scripts/ableton_link.sh and LEGAL.md). FOTON_NO_LINK=1 builds without it anyway.
let linkDir = Context.packageDirectory + "/Vendor/AbletonLink"
let hasLink = FileManager.default.fileExists(atPath: linkDir + "/libabl_link.a")
    && ProcessInfo.processInfo.environment["FOTON_NO_LINK"] == nil

let package = Package(
    name: "Foton",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .executable(name: "Foton", targets: ["Foton"]),
        .executable(name: "FotonDecks", targets: ["FotonDecks"]),
        .executable(name: "foton-design", targets: ["FotonDesign"]),
        .library(name: "FotonCore", targets: ["FotonCore"]),
    ],
    targets: [
        .target(name: "FotonTiming"),
        .target(name: "FotonOutput", dependencies: ["FotonTiming"]),
        .target(name: "FotonCore", dependencies: ["FotonTiming", "FotonOutput"]),
        .executableTarget(name: "Foton", dependencies: ["FotonCore"] + (hasLink ? ["CAbletonLink"] : []),
                          linkerSettings: hasLink ? [.unsafeFlags(["-L", linkDir])] : []),
        .executableTarget(name: "FotonDecks", dependencies: ["FotonCore"]),
        .executableTarget(name: "FotonDesign", dependencies: ["FotonCore"]),
        .testTarget(name: "FotonCoreTests", dependencies: ["FotonCore", "FotonTiming", "FotonOutput"]),
    ] + (hasLink ? [.systemLibrary(name: "CAbletonLink", path: "Vendor/AbletonLink")] : []),
    swiftLanguageModes: [.v5]
)
