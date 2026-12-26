// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "FilamentCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "FilamentCore", targets: ["FilamentCore"])],
    targets: [
        // Encryption for the printer's file server, see its README.md.
        .target(name: "CMbedTLS", exclude: ["LICENSE", "README.md"], cSettings: [.headerSearchPath(".")]),
        .target(name: "CPrinterLink", dependencies: ["CMbedTLS"]),
        .target(name: "FilamentCore", dependencies: ["CPrinterLink"], resources: [.process("Resources")]),
        .testTarget(name: "FilamentCoreTests", dependencies: ["FilamentCore"], resources: [.copy("Fixtures")]),
    ]
)
