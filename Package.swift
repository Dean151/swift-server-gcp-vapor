// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "swift-server-gcp-vapor",
    platforms: [.macOS(.v13)],
    products: [
        // Products define the executables and libraries a package produces, making them visible to other packages.
        .library(
            name: "GoogleCloudPlatformVapor",
            targets: ["GoogleCloudPlatformVapor"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/Dean151/swift-server-gcp.git", from: "0.1.0"),
        .package(url: "https://github.com/vapor/vapor.git", from: "4.100.0"),
    ],
    targets: [
        // Targets are the basic building blocks of a package, defining a module or a test suite.
        // Targets can depend on other targets in this package and products from dependencies.
        .target(
            name: "GoogleCloudPlatformVapor",
            dependencies: [
                .product(name: "GoogleCloudPlatform", package: "swift-server-gcp"),
                .product(name: "Vapor", package: "vapor"),
            ],
        ),
        .testTarget(
            name: "GoogleCloudPlatformVaporTests",
            dependencies: ["GoogleCloudPlatformVapor"],
        ),
    ],
    swiftLanguageModes: [.v6]
)
