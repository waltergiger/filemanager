// swift-tools-version: 6.0
import PackageDescription

// The macOS front end (AppKit). Everything it knows about files, volumes and jobs comes from ../../core through
// ServiceAPI; this package holds no provider and no file-system code.
let package = Package(
    name: "Dualis",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Dualis", targets: ["DualisApp"])],
    dependencies: [.package(name: "DualisCore", path: "../../core")],
    targets: [
        .executableTarget(
            name: "DualisApp",
            dependencies: [
                .product(name: "ServiceAPI", package: "DualisCore"),
                .product(name: "PaneCore", package: "DualisCore"),
                .product(name: "DualisKit", package: "DualisCore"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
