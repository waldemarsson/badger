// swift-tools-version: 6.4
// 6.4 is the first PackageDescription with `.iOS(.v27)`; matches ios/Packages/BadgerCore.
import PackageDescription

let package = Package(
    name: "BadgerCloudKit",
    platforms: [.macOS(.v14), .iOS(.v27)],
    products: [
        .library(name: "BadgerCloudKit", targets: ["BadgerCloudKit"]),
        // Linked into the Mac app's Rust binary by src-tauri/build.rs (C ABI, JSON in and out).
        .library(name: "BadgerCloudKitFFI", type: .static, targets: ["BadgerCloudKitFFI"]),
    ],
    targets: [
        .target(name: "BadgerCloudKit"),
        .target(name: "BadgerCloudKitFFI", dependencies: ["BadgerCloudKit"]),
        .testTarget(name: "BadgerCloudKitTests", dependencies: ["BadgerCloudKit", "BadgerCloudKitFFI"]),
    ]
)
