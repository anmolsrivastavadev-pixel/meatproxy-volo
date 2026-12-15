// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "meatproxy",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "meatproxy"),
        .testTarget(name: "meatproxyTests", dependencies: ["meatproxy"])
    ],
    swiftLanguageModes: [.v5]
)
