// swift-tools-version: 6.0
// MacSDS: control Uniden SDS100/SDS200 scanners from macOS. GPL-3.0-or-later.

import PackageDescription

let package = Package(
    name: "MacSDS",
    platforms: [.macOS("27.0")],
    products: [
        .library(name: "SDSCore", targets: ["SDSCore"]),
        .library(name: "SDSCard", targets: ["SDSCard"]),
        .executable(name: "sdscap", targets: ["SDSCapCLI"]),
        .executable(name: "sdscard", targets: ["SDSCardCLI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
    ],
    targets: [
        // Scanner control and audio. No UI.
        .target(name: "SDSCore"),
        // microSD card, master database, firmware, Uniden FTP. No UI.
        .target(name: "SDSCard"),
        .executableTarget(
            name: "SDSCapCLI",
            dependencies: ["SDSCore", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .executableTarget(
            name: "SDSCardCLI",
            dependencies: ["SDSCard", .product(name: "ArgumentParser", package: "swift-argument-parser")]
        ),
        .testTarget(name: "SDSCoreTests", dependencies: ["SDSCore"]),
        .testTarget(name: "SDSCardTests", dependencies: ["SDSCard"]),
    ]
)
