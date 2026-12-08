// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dualis",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Dualis", targets: ["DualisApp"]),
        .library(name: "DualisCore", targets: ["DualisKit", "VFSCore", "ProviderLocal", "Operations", "PaneCore", "ServiceAPI"]),
    ],
    targets: [
        .target(name: "DualisKit"),
        .target(name: "VFSCore", dependencies: ["DualisKit"]),
        .target(name: "ProviderLocal", dependencies: ["VFSCore"]),
        .target(name: "PaneCore", dependencies: ["DualisKit"]),
        .target(name: "Operations", dependencies: ["VFSCore"]),
        .target(name: "ServiceAPI", dependencies: ["VFSCore", "ProviderLocal", "Operations"]),
        .executableTarget(
            name: "DualisApp",
            dependencies: ["ServiceAPI", "PaneCore", "DualisKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "DualisKitTests", dependencies: ["DualisKit"]),
        .testTarget(name: "ProviderLocalTests", dependencies: ["ProviderLocal", "VFSCore"]),
        .testTarget(name: "OperationsTests", dependencies: ["Operations", "ProviderLocal", "VFSCore"]),
        .testTarget(name: "PaneCoreTests", dependencies: ["PaneCore"]),
    ]
)
