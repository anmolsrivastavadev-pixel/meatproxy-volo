// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Volo",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(name: "Volo"),
        .testTarget(name: "VoloTests", dependencies: ["Volo"])
    ],
    swiftLanguageModes: [.v5]
)
