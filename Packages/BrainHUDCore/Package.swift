// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "BrainHUDCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "BrainHUDCore", targets: ["BrainHUDCore"])],
    targets: [
        .target(name: "BrainHUDCore"),
        .testTarget(name: "BrainHUDCoreTests", dependencies: ["BrainHUDCore"])
    ]
)
