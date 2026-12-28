// swift-tools-version: 6.2
import PackageDescription

// Storage, sync and weather arithmetic. No screens, so its tests run on the Mac in seconds.
let package = Package(
    name: "EmberlogCore",
    platforms: [.iOS("26.0"), .macOS("26.0")],
    products: [.library(name: "EmberlogCore", targets: ["EmberlogCore"])],
    targets: [
        .target(name: "EmberlogCore"),
        .testTarget(name: "EmberlogCoreTests", dependencies: ["EmberlogCore"], resources: [.copy("Fixtures")]),
    ]
)
