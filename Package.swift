// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TinyproxyGUI",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "TinyproxyCore"),
        .executableTarget(name: "TinyproxyGUI", dependencies: ["TinyproxyCore"]),
        .executableTarget(name: "TinyproxyHelper", dependencies: ["TinyproxyCore"]),
    ]
)
