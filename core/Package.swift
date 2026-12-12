// swift-tools-version: 6.0
import Foundation
import PackageDescription

// Windows builds the core without the providers whose C libraries or Swift dependencies are not ported yet
// (docs/context/WINDOWS.md). Nothing is removed for macOS: there the lists below are complete.
#if os(Windows)
let onWindows = true
#else
let onWindows = false
#endif

// libcurl and libarchive are part of macOS. On Windows they come from vcpkg (apps/windows/vcpkg); FTP and archives
// are built there once that folder holds them, and left out otherwise.
let vcpkg: String? = {
    guard onWindows else { return nil }
    let folder = Context.packageDirectory + "/../apps/windows/vcpkg/vcpkg_installed/x64-windows"
    return FileManager.default.fileExists(atPath: folder + "/include/curl/curl.h") ? folder : nil
}()
let fromVcpkg: Set<String> = ["CCurlShim", "ProviderFTP", "CArchiveShim", "ProviderArchive", "ProviderFTPTests", "ProviderArchiveTests"]

let notOnWindows: Set<String> = Set(["ProviderNFS", "ProviderNFSTests"]).union(vcpkg == nil ? fromVcpkg : [])
let vcpkgHeaders: [CSetting] = vcpkg.map { [.unsafeFlags(["-I", $0 + "/include"])] } ?? []
let vcpkgLibraries: [LinkerSetting] = vcpkg.map { [.unsafeFlags(["-L", $0 + "/lib"])] } ?? []

func available(_ names: [String]) -> [String] { onWindows ? names.filter { !notOnWindows.contains($0) } : names }
func deps(_ names: [String]) -> [Target.Dependency] { available(names).map { .byName(name: $0) } }

// CryptoKit only exists on Apple systems; elsewhere swift-crypto offers the same API as module Crypto.
let crypto: [Target.Dependency] = [.product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.windows, .linux]))]

let allTargets: [Target] = [
    .target(name: "DualisKit"),
    .target(name: "VFSCore", dependencies: ["DualisKit"]),
    .target(name: "ProviderLocal", dependencies: ["VFSCore"]),
    .target(name: "PaneCore", dependencies: ["DualisKit"]),
    .target(name: "Operations", dependencies: ["VFSCore"]),
    .target(name: "Volumes", dependencies: ["VFSCore"] + (onWindows ? ["CWinCred"] : [])),
    .target(
        name: "ProviderSFTP",
        dependencies: ["VFSCore", .product(name: "Citadel", package: "Citadel")],
        swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .target(
        name: "ProviderSMB",
        // On Windows the provider drives the system's own SMB client (mpr) and needs no client library.
        dependencies: onWindows ? ["VFSCore", "ProviderLocal"] : ["VFSCore", .product(name: "AMSMB2", package: "AMSMB2")],
        swiftSettings: [.swiftLanguageMode(.v5)],
        linkerSettings: onWindows ? [.linkedLibrary("mpr")] : []
    ),
    .target(name: "CCurlShim", cSettings: vcpkgHeaders, linkerSettings: [.linkedLibrary(onWindows ? "libcurl" : "curl")] + vcpkgLibraries),
    .target(name: "ProviderFTP", dependencies: ["VFSCore", "CCurlShim"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "CArchiveShim", linkerSettings: [.linkedLibrary("archive")] + vcpkgLibraries),
    .target(name: "ProviderArchive", dependencies: ["VFSCore", "CArchiveShim"]),
    .target(name: "ProviderRclone", dependencies: ["VFSCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "ProviderNFS", dependencies: ["VFSCore", .product(name: "CNFS", package: "CNFS")], swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "Tools", dependencies: ["VFSCore"] + crypto),
    .target(name: "RPC", dependencies: ["VFSCore"]),
    .target(name: "ProviderPlugin", dependencies: ["VFSCore", "RPC"]),
    .executableTarget(name: "dualis-plugin-memory", dependencies: ["ProviderPlugin"], path: "Sources/MemoryPlugin"),
    .target(name: "ProviderWebDAV", dependencies: ["VFSCore"] + crypto, swiftSettings: [.swiftLanguageMode(.v5)]),
    .target(name: "ServiceAPI", dependencies: deps(["VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "ProviderWebDAV", "ProviderFTP", "ProviderRclone", "ProviderArchive", "ProviderPlugin", "ProviderNFS", "Volumes", "Operations", "Tools", "RPC"])),
    .executableTarget(name: "dualisctl", dependencies: ["ServiceAPI"], path: "Sources/DualisCLI", swiftSettings: [.swiftLanguageMode(.v5)]),
    .executableTarget(name: "dualisd", dependencies: ["ServiceAPI"], path: "Sources/DualisDaemon", swiftSettings: [.swiftLanguageMode(.v5)]),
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
    .testTarget(name: "RPCTests", dependencies: ["RPC", "DualisKit"]),
    .testTarget(name: "ProviderPluginTests", dependencies: ["ProviderPlugin", "VFSCore", "dualis-plugin-memory"]),
    .testTarget(name: "PaneCoreTests", dependencies: ["PaneCore"]),
]

// wincred.h is not part of Swift's WinSDK module, so a header-only C target brings it in.
let windowsOnly: [Target] = [.target(name: "CWinCred", linkerSettings: [.linkedLibrary("advapi32")])]

let package = Package(
    name: "DualisCore",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "dualisctl", targets: ["dualisctl"]),
        .executable(name: "dualisd", targets: ["dualisd"]),
        .executable(name: "dualis-plugin-memory", targets: ["dualis-plugin-memory"]),
        // What a front end links: the service door and the pure pane rules. Nothing platform-specific to a UI lives here.
        .library(name: "ServiceAPI", targets: ["ServiceAPI"]),
        .library(name: "PaneCore", targets: ["PaneCore"]),
        .library(name: "DualisKit", targets: ["DualisKit"]),
        .library(name: "DualisCore", targets: available(["DualisKit", "VFSCore", "ProviderLocal", "ProviderSFTP", "ProviderSMB", "ProviderWebDAV", "ProviderFTP", "ProviderRclone", "ProviderArchive", "ProviderPlugin", "ProviderNFS", "Volumes", "Operations", "Tools", "RPC", "PaneCore", "ServiceAPI"])),
    ],
    dependencies: onWindows ? [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
        // Citadel does not compile on Windows as published; Vendor/Citadel is the same version with three small
        // changes (see its WINDOWS-CHANGES.md). macOS keeps the upstream package below.
        .package(path: "Vendor/Citadel"),
    ] : [
        .package(url: "https://github.com/orlandos-nl/Citadel.git", from: "0.7.0"),
        .package(url: "https://github.com/amosavian/AMSMB2.git", from: "4.0.0"),
        .package(path: "Vendor/CNFS"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: onWindows ? allTargets.filter { !notOnWindows.contains($0.name) } + windowsOnly : allTargets
)
