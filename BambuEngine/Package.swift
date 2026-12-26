// swift-tools-version:5.9
import PackageDescription

// Saves Bambu Studio projects and slices on the iPhone with Bambu Studio's own engine. License: AGPL-3.0, see LICENSE.
let package = Package(
    name: "BambuEngine",
    platforms: [.iOS(.v17)],
    products: [.library(name: "BambuEngine", targets: ["BambuEngine"])],
    targets: [
        .binaryTarget(name: "BambuEngineCore", path: "BambuEngineCore.xcframework"),
        .target(name: "BambuEngine", dependencies: ["BambuEngineCore"], resources: [.copy("Resources/engine")]),
        .testTarget(name: "BambuEngineTests", dependencies: ["BambuEngine"]),
    ]
)
