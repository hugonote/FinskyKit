// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "FinskyKit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "FinskyKit",
            targets: ["FinskyKit"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", .upToNextMajor(from: "1.38.0"))
    ],
    targets: [
        .target(
            name: "FinskyKit",
            dependencies: [
                .product(name: "SwiftProtobuf", package: "swift-protobuf")
            ],
            linkerSettings: [
                .linkedLibrary("z")
            ]
        ),
        .testTarget(
            name: "FinskyKitTests",
            dependencies: ["FinskyKit"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
