// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PiKit",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PiKit", targets: ["PiKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.30.0"),
    ],
    targets: [
        // Aus Proto/ erzeugt (scripts/generate-proto.sh), nicht von Hand ändern.
        .target(
            name: "PiProto",
            dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
            path: "Sources/PiProto"
        ),
        .target(
            name: "PiKit",
            dependencies: [
                "PiProto",
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ]
        ),
        .testTarget(
            name: "PiKitTests",
            dependencies: ["PiKit", "PiProto"]
        ),
    ]
)
