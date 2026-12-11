// swift-tools-version:5.9
// Citadel 0.12.1 (https://github.com/orlandos-nl/Citadel, revision ae8562f) with the changes listed in
// WINDOWS-CHANGES.md, so that it compiles on Windows. Only the Windows build of DualisCore uses this copy;
// macOS keeps the upstream package. Same dependencies as upstream, without its example and test targets.

import PackageDescription

let package = Package(
    name: "Citadel",
    platforms: [
        .macOS(.v14),
        .iOS(.v17)
    ],
    products: [
        .library(name: "Citadel", targets: ["Citadel"]),
    ],
    dependencies: [
        // Upstream: https://github.com/Wellz26/swift-nio-ssh.git, "0.3.4" ..< "0.4.0". The local copy is 0.3.8 with
        // one line changed for Windows (see ../swift-nio-ssh/WINDOWS-CHANGES.md).
        .package(path: "../swift-nio-ssh"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.81.0"),
        .package(url: "https://github.com/apple/swift-log.git", from: "1.0.0"),
        .package(url: "https://github.com/attaswift/BigInt.git", from: "5.2.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.12.3"),
    ],
    targets: [
        .target(name: "CCitadelBcrypt"),
        .target(
            name: "Citadel",
            dependencies: [
                .target(name: "CCitadelBcrypt"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIO", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto"),
                .product(name: "BigInt", package: "BigInt"),
                .product(name: "Logging", package: "swift-log"),
            ]
        ),
    ]
)
