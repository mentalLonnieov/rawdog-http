// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RawdogHTTP",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "RawdogCore",
            targets: ["RawdogCore"]
        ),
        .executable(
            name: "Rawdog",
            targets: ["RawdogApp"]
        )
    ],
    dependencies: [
        // Embedded terminal emulator (MIT) for the bottom panel's Terminal tab.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.21.0")
    ],
    targets: [
        .target(
            name: "RawdogCore",
            path: "Sources/RawdogCore"
        ),
        .executableTarget(
            name: "RawdogApp",
            dependencies: [
                "RawdogCore",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            path: "Sources/RawdogApp"
        ),
        .testTarget(
            name: "RawdogCoreTests",
            dependencies: ["RawdogCore"],
            path: "Tests/RawdogCoreTests"
        ),
        .testTarget(
            name: "RawdogAppTests",
            dependencies: ["RawdogApp", "RawdogCore"]
        )
    ]
)
