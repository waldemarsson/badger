// swift-tools-version: 6.4
// 6.4 is the first PackageDescription with `.iOS(.v27)`.
import PackageDescription

let package = Package(
    name: "BadgerCore",
    platforms: [.macOS(.v14), .iOS(.v27)],
    products: [
        .library(name: "BadgerCore", targets: ["BadgerCore"])
    ],
    targets: [
        .target(name: "BadgerCore"),
        .testTarget(name: "BadgerCoreTests", dependencies: ["BadgerCore"]),
    ]
)
