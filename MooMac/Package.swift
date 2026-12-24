// swift-tools-version:6.2
import PackageDescription

let package = Package(
    name: "MooMac",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "MooMac",
            path: "Sources/MooMac",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
