// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OutlineCore",
    platforms: [.macOS("27.0"), .iOS("27.0")],
    products: [
        .library(name: "OutlineCore", targets: ["OutlineCore"]),
    ],
    targets: [
        .target(name: "OutlineCore"),
        .testTarget(name: "OutlineCoreTests", dependencies: ["OutlineCore"]),
    ]
)
