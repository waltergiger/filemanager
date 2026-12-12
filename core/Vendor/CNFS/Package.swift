// swift-tools-version: 6.0
import PackageDescription

// libnfs (LGPL-2.1) with a small flat C interface on top. Its own package so it can be a dynamic library: the
// licence asks that the library stays replaceable, the same reason the SMB client is linked dynamically.
// Windows: libnfs' own compatibility layer (libnfs/win32) stands in for the POSIX calls; it is left out elsewhere.
#if os(Windows)
let windowsOnly: [String] = []
let windowsDefines: [CSetting] = [
    .define("WIN32"), .define("_WIN32_WINNT", to: "0x0A00"), .define("_CRT_SECURE_NO_WARNINGS"), .define("_CRT_NONSTDC_NO_DEPRECATE"),
    .define("_WINSOCK_DEPRECATED_NO_WARNINGS"), .headerSearchPath("libnfs/win32"),
]
let windowsLibraries: [LinkerSetting] = [.linkedLibrary("ws2_32")]
#else
let windowsOnly = ["libnfs/win32", "libnfs/include/win32"]
let windowsDefines: [CSetting] = []
let windowsLibraries: [LinkerSetting] = []
#endif

let package = Package(
    name: "CNFS",
    platforms: [.macOS(.v14)],
    products: [.library(name: "CNFS", type: .dynamic, targets: ["CNFS"])],
    targets: [
        .target(
            name: "CNFS",
            exclude: ["libnfs/COPYING", "libnfs/LICENCE-LGPL-2.1.txt", "libnfs/LICENCE-BSD.txt", "libnfs/README", "libnfs/UPSTREAM"] + windowsOnly,
            cSettings: [
                .headerSearchPath("."),
                .headerSearchPath("libnfs/include"), .headerSearchPath("libnfs/include/nfsc"), .headerSearchPath("libnfs/lib"),
                .headerSearchPath("libnfs/mount"), .headerSearchPath("libnfs/nfs"), .headerSearchPath("libnfs/nfs4"),
                .headerSearchPath("libnfs/nlm"), .headerSearchPath("libnfs/nsm"), .headerSearchPath("libnfs/portmap"),
                .headerSearchPath("libnfs/rquota"),
                .define("HAVE_CONFIG_H"), .define("HAVE_NFS4_2"), .define("_U_", to: "__attribute__((unused))"),
                .unsafeFlags(["-w"]),
            ] + windowsDefines,
            linkerSettings: windowsLibraries
        ),
    ]
)
