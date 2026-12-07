// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "VAGKit",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "VAGKit", targets: ["VAGKit"])
    ],
    targets: [
        .target(
            name: "VAGKit",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "VAGKitTests",
            dependencies: ["VAGKit"]
        )
    ]
)
