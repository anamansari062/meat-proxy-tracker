// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Meatcheck",
    platforms: [.macOS(.v13)],
    products: [.executable(name: "Meatcheck", targets: ["Meatcheck"])],
    targets: [
        .target(name: "MeatcheckCore"),
        .executableTarget(name: "Meatcheck", dependencies: ["MeatcheckCore"]),
        .testTarget(name: "MeatcheckCoreTests", dependencies: ["MeatcheckCore"])
    ]
)
