# Third-party code

Dualis itself is under the MIT licence (see `LICENSE`). That licence covers the code written for this project.
It does **not** cover the code below, which keeps its own licence. Each licence text is in the named folder or in
the upstream repository.

## Vendored in this repository

| Code | Where | Licence |
|---|---|---|
| libnfs | `core/Vendor/CNFS/Sources/CNFS/libnfs` | Library sources and headers: GNU LGPL 2.1 or later. Protocol definitions and the files generated from them: simplified BSD. See `COPYING`, `LICENCE-LGPL-2.1.txt`, `LICENCE-BSD.txt` there |
| Citadel | `core/Vendor/Citadel` (used on Windows; changes listed in its `WINDOWS-CHANGES.md`) | MIT, see its `LICENSE` |
| swift-nio-ssh | `core/Vendor/swift-nio-ssh` | Apache 2.0, see its `LICENSE.txt` |

libnfs is built as a library of its own (`libCNFS.dylib` in the Mac app bundle) and is not merged into the Dualis
binary, so it can be replaced by a modified build, as the LGPL asks. Its source is the copy in this repository.

## Fetched at build time

| Code | Licence |
|---|---|
| [AMSMB2](https://github.com/amosavian/AMSMB2) with libsmb2 | GNU LGPL 2.1; shipped as `libAMSMB2.dylib`, replaceable like libnfs |
| [Citadel](https://github.com/orlandos-nl/Citadel) (macOS) | MIT |
| [swift-crypto](https://github.com/apple/swift-crypto) and the packages pulled in with it and with Citadel: swift-nio, swift-nio-ssh, swift-log, swift-collections, swift-atomics, swift-system, swift-asn1 | Apache 2.0 |
| BigInt (pulled in by Citadel) | MIT |
| Windows App SDK (Windows app) | MIT |

## Used from the system

libcurl and libarchive come with macOS; on Windows they are taken from vcpkg. `rclone`, when installed, is run as a
separate program and is not part of Dualis.
