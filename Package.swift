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
            dependencies: ["ExceptionCatcher", .product(name: "WhisperKit", package: "WhisperKit")],
            path: "Sources/Vocally"
        ),
        // Objective-C, so Swift code can catch the Objective-C exceptions some Apple APIs raise.
        .target(name: "ExceptionCatcher", path: "Sources/ExceptionCatcher"),
    ]
)
