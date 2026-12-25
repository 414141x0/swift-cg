// swift-tools-version: 6.4

import PackageDescription

let settings: [SwiftSetting] = [.enableExperimentalFeature("Lifetimes"), .swiftLanguageMode(.v6), .strictMemorySafety()]

let package = Package(
    name: "swift-cg",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [
        .library(name: "CG", targets: ["CG"]),
        .library(name: "Raster", targets: ["Raster"]),
    ],
    dependencies: [.package(url: "https://github.com/414141x0/swift-simd.git", from: "0.2.0")],
    targets: [
        .target(name: "Raster", dependencies: [.product(name: "SIMDKit", package: "swift-simd")], swiftSettings: settings),
        .target(name: "CG", dependencies: ["Raster", .product(name: "SIMDKit", package: "swift-simd")], swiftSettings: settings),
        .testTarget(name: "CGTests", dependencies: ["CG", "Raster"], swiftSettings: settings),
    ]
)
