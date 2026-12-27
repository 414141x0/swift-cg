// swift-tools-version: 6.4

import PackageDescription

let settings: [SwiftSetting] = [.enableExperimentalFeature("Lifetimes"), .swiftLanguageMode(.v6), .strictMemorySafety()]

let package = Package(
    name: "swift-cg",
    platforms: [.macOS("27.0"), .iOS("27.0"), .tvOS("27.0"), .watchOS("27.0"), .visionOS("27.0")],
    products: [
        .library(name: "CG", targets: ["CG"]),
        .library(name: "Raster", targets: ["Raster"]),
        .library(name: "ByteCodecs", targets: ["ByteCodecs"]),
        .library(name: "ImageCodecs", targets: ["ImageCodecs"]),
        .library(name: "CGImageIO", targets: ["CGImageIO"]),
    ],
    dependencies: [
        .package(url: "https://github.com/414141x0/swift-parallel.git", from: "0.1.1"),
        .package(url: "https://github.com/414141x0/swift-simd.git", from: "0.4.1"),
    ],
    targets: [
        .target(name: "Raster", dependencies: [.product(name: "SIMDKit", package: "swift-simd")], swiftSettings: settings),
        .target(name: "CG", dependencies: ["Raster", .product(name: "SIMDKit", package: "swift-simd")], swiftSettings: settings),
        .target(name: "PackedBits", swiftSettings: settings),
        .target(name: "ByteCodecs", dependencies: ["PackedBits", "Raster"], swiftSettings: settings),
        .target(name: "ImageCodecs", dependencies: ["ByteCodecs", "PackedBits", "Raster", .product(name: "Parallel", package: "swift-parallel"), .product(name: "SIMDKit", package: "swift-simd")], swiftSettings: settings),
        .target(name: "CGImageIO", dependencies: ["ImageCodecs", "ByteCodecs", "Raster", "CG"], swiftSettings: settings),
        // The same drawings with Apple's framework, to compare with.
        .target(name: "Apple", path: "Tests/Apple"),
        // The same file twice: once with Apple's framework, and once with this package.
        .target(name: "AppleScenes", path: "Tests/AppleScenes", swiftSettings: [.define("APPLE"), .swiftLanguageMode(.v5)]),
        .target(name: "OwnScenes", dependencies: ["CG"], path: "Tests/OwnScenes", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "CGTests", dependencies: ["CG", "CGImageIO", "ImageCodecs", "ByteCodecs", "Raster", "Apple", "AppleScenes", "OwnScenes"], swiftSettings: settings),
    ]
)
