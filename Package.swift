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
    dependencies: [
        // Embedded terminal emulator (MIT) for the bottom panel's Terminal tab.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.5")
    ],
    targets: [
        .target(
            name: "PostwomanCore",
            path: "Sources/PostwomanCore"
        ),
        .executableTarget(
            name: "PostwomanApp",
            dependencies: [
                "PostwomanCore",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/PostwomanApp"
        ),
        .testTarget(
            name: "PostwomanCoreTests",
            dependencies: ["PostwomanCore"],
            path: "Tests/PostwomanCoreTests"
        )
    ]
)
