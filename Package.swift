// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Postwoman",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "PostwomanCore",
            targets: ["PostwomanCore"]
        ),
        .executable(
            name: "Postwoman",
            targets: ["PostwomanApp"]
        )
    ],
    targets: [
        .target(
            name: "PostwomanCore",
            path: "Sources/PostwomanCore"
        ),
        .executableTarget(
            name: "PostwomanApp",
            dependencies: ["PostwomanCore"],
            path: "Sources/PostwomanApp"
        ),
        .testTarget(
            name: "PostwomanCoreTests",
            dependencies: ["PostwomanCore"],
            path: "Tests/PostwomanCoreTests"
        )
    ]
)
