// swift-tools-version:5.10
import PackageDescription

/// The phone's side of the car box: the box's HTTP contract, what a sync does, and the file checks
/// behind it. Foundation only, so it builds and tests on Linux like JellyfinKit.
let package = Package(
    name: "CarSync",
    platforms: [.macOS(.v14), .iOS(.v17), .tvOS(.v17)],
    products: [
        .library(name: "CarSync", targets: ["CarSync"]),
    ],
    targets: [
        .target(name: "CarSync"),
        .testTarget(name: "CarSyncTests", dependencies: ["CarSync"]),
    ]
)
