// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ShotName",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ScreenshotNaming", targets: ["ScreenshotNaming"]),
        .executable(name: "shotname", targets: ["shotname"]),
        .executable(name: "shotname-menu", targets: ["shotname-menu"]),
    ],
    targets: [
        .target(name: "ScreenshotNaming"),
        .executableTarget(name: "shotname", dependencies: ["ScreenshotNaming"]),
        .executableTarget(name: "shotname-menu", dependencies: ["ScreenshotNaming"]),
        .testTarget(name: "ScreenshotNamingTests", dependencies: ["ScreenshotNaming"]),
    ]
)
