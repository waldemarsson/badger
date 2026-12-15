// swift-tools-version: 6.4
// 6.4 is the first PackageDescription with `.iOS(.v27)`.
import PackageDescription

let package = Package(
    name: "BadgerCore",
    platforms: [.macOS(.v14), .iOS(.v27)],
    products: [
        .library(name: "BadgerCore", targets: ["BadgerCore"])
    ],
    dependencies: [
        .package(path: "../../../shared/BadgerCloudKit"),
        // SQLite persistence. MIT; built with FTS5 for Stage 3 search.
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1"),
    ],
    targets: [
        .target(
            name: "BadgerCore",
            dependencies: [
                .product(name: "BadgerCloudKit", package: "BadgerCloudKit"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(
            name: "BadgerCoreTests",
            dependencies: [
                "BadgerCore",
                .product(name: "BadgerCloudKit", package: "BadgerCloudKit"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
    ]
)
