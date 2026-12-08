// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dualis",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Dualis", targets: ["DualisApp"]),
        .library(name: "DualisCore", targets: ["DualisKit", "VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "Volumes", "Operations", "PaneCore", "ServiceAPI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", from: "0.7.0"),
        .package(url: "https://github.com/amosavian/AMSMB2.git", from: "4.0.0"),
    ],
    targets: [
        .target(name: "DualisKit"),
        .target(name: "VFSCore", dependencies: ["DualisKit"]),
        .target(name: "ProviderLocal", dependencies: ["VFSCore"]),
        .target(name: "PaneCore", dependencies: ["DualisKit"]),
        .target(name: "Operations", dependencies: ["VFSCore"]),
        .target(name: "Volumes", dependencies: ["VFSCore"]),
        .target(
            name: "ProviderSFTP",
            dependencies: ["VFSCore", .product(name: "Citadel", package: "Citadel")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(
            name: "ProviderSMB",
            dependencies: ["VFSCore", .product(name: "AMSMB2", package: "AMSMB2")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .target(name: "ServiceAPI", dependencies: ["VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "Volumes", "Operations"]),
        .executableTarget(
            name: "DualisApp",
            dependencies: ["ServiceAPI", "PaneCore", "DualisKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "DualisKitTests", dependencies: ["DualisKit"]),
        .testTarget(name: "ProviderLocalTests", dependencies: ["ProviderLocal", "VFSCore"]),
        .testTarget(name: "OperationsTests", dependencies: ["Operations", "ProviderLocal", "VFSCore"]),
        .testTarget(name: "VolumesTests", dependencies: ["Volumes", "VFSCore"]),
        .testTarget(name: "ProviderSFTPTests", dependencies: ["ProviderSFTP", "VFSCore"]),
        .testTarget(name: "ProviderSMBTests", dependencies: ["ProviderSMB", "VFSCore"]),
        .testTarget(name: "ServiceAPITests", dependencies: ["ServiceAPI", "Volumes", "DualisKit"]),
        .testTarget(name: "PaneCoreTests", dependencies: ["PaneCore"]),
    ]
)
