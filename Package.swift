// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Vocally",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/argmaxinc/WhisperKit.git", from: "1.1.1"),
    ],
    targets: [
        .executableTarget(
            name: "Vocally",
            dependencies: [.product(name: "WhisperKit", package: "WhisperKit")],
            path: "Sources/Vocally"
        ),
    ]
)
