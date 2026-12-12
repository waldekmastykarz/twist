// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Twist",
    platforms: [.macOS("26.0")],
    targets: [
        .target(
            name: "TwistCore",
            swiftSettings: [.swiftLanguageMode(.v5), .unsafeFlags(["-Ounchecked"])]
        ),
        .executableTarget(
            name: "Twist",
            dependencies: ["TwistCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "TwistCoreTests",
            dependencies: ["TwistCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
