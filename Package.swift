// swift-tools-version: 5.10
import PackageDescription

// Host regression suite only. The iPad app and extensions live in the Xcode project.
let package = Package(
    name: "ControlLogic",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "ControlCore", path: "Core"),
        .testTarget(name: "ControlTests", dependencies: ["ControlCore"], path: "Tests")
    ]
)
