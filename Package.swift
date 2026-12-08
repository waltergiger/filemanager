// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Dualis",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Dualis", targets: ["DualisApp"]),
        .library(name: "DualisCore", targets: ["DualisKit", "VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "ProviderWebDAV", "ProviderFTP", "ProviderRclone", "ProviderArchive", "Volumes", "Operations", "Tools", "PaneCore", "ServiceAPI"]),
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
        .target(name: "CCurlShim", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "ProviderFTP", dependencies: ["VFSCore", "CCurlShim"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "CArchiveShim", linkerSettings: [.linkedLibrary("archive")]),
        .target(name: "ProviderArchive", dependencies: ["VFSCore", "CArchiveShim"]),
        .target(name: "ProviderRclone", dependencies: ["VFSCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "Tools", dependencies: ["VFSCore"]),
        .target(name: "ProviderWebDAV", dependencies: ["VFSCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "ServiceAPI", dependencies: ["VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "ProviderWebDAV", "ProviderFTP", "ProviderRclone", "ProviderArchive", "Volumes", "Operations", "Tools"]),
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
        .testTarget(name: "ProviderWebDAVTests", dependencies: ["ProviderWebDAV", "VFSCore"]),
        .testTarget(name: "ProviderFTPTests", dependencies: ["ProviderFTP", "VFSCore"]),
        .testTarget(name: "ProviderRcloneTests", dependencies: ["ProviderRclone", "VFSCore"]),
        .testTarget(name: "ProviderArchiveTests", dependencies: ["ProviderArchive", "VFSCore"]),
        .testTarget(name: "ToolsTests", dependencies: ["Tools", "ProviderLocal", "VFSCore"]),
        .testTarget(name: "ServiceAPITests", dependencies: ["ServiceAPI", "Volumes", "DualisKit"]),
        .testTarget(name: "PaneCoreTests", dependencies: ["PaneCore"]),
    ]
)
