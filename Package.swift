// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Unfloat",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "CGSPrivate", linkerSettings: [.linkedFramework("CoreGraphics")]),
        .executableTarget(name: "Unfloat", dependencies: ["CGSPrivate"]),
        .testTarget(name: "UnfloatTests", dependencies: ["Unfloat"]),
    ],
    swiftLanguageModes: [.v5]
)
