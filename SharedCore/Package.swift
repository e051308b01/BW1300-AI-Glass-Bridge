// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BW1300SharedCore",
    platforms: [.macOS(.v13), .iOS(.v17)],
    products: [
        .library(name: "BW1300SharedCore", targets: ["BW1300SharedCore"])
    ],
    targets: [
        .target(name: "BW1300SharedCore"),
        .testTarget(name: "BW1300SharedCoreTests", dependencies: ["BW1300SharedCore"])
    ]
)
