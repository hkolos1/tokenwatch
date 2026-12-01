// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "TokenWatch",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "TokenWatch", path: "Sources", swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
