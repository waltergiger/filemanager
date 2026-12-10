// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DualisCore",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "dualisctl", targets: ["dualisctl"]),
        .executable(name: "dualis-plugin-memory", targets: ["dualis-plugin-memory"]),
        // What a front end links: the service door and the pure pane rules. Nothing platform-specific to a UI lives here.
        .library(name: "ServiceAPI", targets: ["ServiceAPI"]),
        .library(name: "PaneCore", targets: ["PaneCore"]),
        .library(name: "DualisKit", targets: ["DualisKit"]),
        .library(name: "DualisCore", targets: ["DualisKit", "VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "ProviderWebDAV", "ProviderFTP", "ProviderRclone", "ProviderArchive", "ProviderPlugin", "ProviderNFS", "Volumes", "Operations", "Tools", "RPC", "PaneCore", "ServiceAPI"]),
    ],
    dependencies: [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", from: "0.7.0"),
        .package(url: "https://github.com/amosavian/AMSMB2.git", from: "4.0.0"),
        .package(path: "Vendor/CNFS"),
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
        .target(name: "ProviderNFS", dependencies: ["VFSCore", .product(name: "CNFS", package: "CNFS")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "Tools", dependencies: ["VFSCore"]),
        .target(name: "RPC", dependencies: ["VFSCore"]),
        .target(name: "ProviderPlugin", dependencies: ["VFSCore", "RPC"]),
        .executableTarget(name: "dualis-plugin-memory", dependencies: ["ProviderPlugin"], path: "Sources/MemoryPlugin"),
        .target(name: "ProviderWebDAV", dependencies: ["VFSCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "ServiceAPI", dependencies: ["VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "ProviderWebDAV", "ProviderFTP", "ProviderRclone", "ProviderArchive", "ProviderPlugin", "ProviderNFS", "Volumes", "Operations", "Tools", "RPC"]),
        .executableTarget(name: "dualisctl", dependencies: ["ServiceAPI"], path: "Sources/DualisCLI", swiftSettings: [.swiftLanguageMode(.v5)]),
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
        .testTarget(name: "ServiceAPITests", dependencies: ["ServiceAPI", "Volumes", "DualisKit", "dualisctl", "dualis-plugin-memory"]),
        .testTarget(name: "ProviderNFSTests", dependencies: ["ProviderNFS", "VFSCore"]),
        .testTarget(name: "RPCTests", dependencies: ["RPC"]),
        .testTarget(name: "ProviderPluginTests", dependencies: ["ProviderPlugin", "VFSCore", "dualis-plugin-memory"]),
        .testTarget(name: "PaneCoreTests", dependencies: ["PaneCore"]),
    ]
)
