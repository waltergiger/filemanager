# Environment

- macOS 27, Apple silicon. Deployment target: macOS 14.
- Toolchain: Xcode with Swift 6.4, Swift Package Manager (tools version 6.0). No Xcode project.
- Core (in `core/`): `swift build` · `swift test` · Benchmark: `DUALIS_BENCH=1 swift test`. Mac app (in `apps/macos/`): `swift build`. Each package has its own `.build`.
- Version: edit `VERSION`, run `make-app.sh`, tag `vX.Y.Z`.
- App bundle: `./apps/macos/scripts/make-app.sh` then `open build/Dualis.app` (ad-hoc signed, not notarized).
- Disk image for other Macs: `./apps/macos/scripts/make-dmg.sh` → `build/Dualis-<version>-<arch>.dmg` (rebuilds the app first, prints the SHA-256). Apple silicon only, macOS 14+. On the target Mac the first start has to be allowed once under System Settings › Privacy & Security › "Open Anyway"; the image carries a note saying so.
- Dependencies: Citadel (SSH/SFTP) and its swift-nio stack; AMSMB2 (SMB, bundles libsmb2, dynamic library). Fetched by SwiftPM. libnfs is vendored (see below).
- SMB tests: Docker (OrbStack) with `dockurr/samba` bound to 127.0.0.1:4450; the password is generated per run and passed only through `DUALIS_SMB_TEST_PASSWORD`.
- User data: `~/Library/Application Support/Dualis/` (`settings.json`, `session.json`, `volumes.json`, `cache/`); secrets in the login Keychain under service `dev.dualis.volume`.
- Integration tests for remote providers (from M2): Docker containers (Samba, OpenSSH, vsftpd, nginx-dav, MinIO).
- Git remotes: private Gitea on the Mac mini (Tailscale) for fetch and push; public GitHub `waltergiger/filemanager` as a second push target of `origin`, so one `git push` reaches both. A fresh clone needs it added once: `git remote set-url --add --push origin <gitea-url>` and the same with the GitHub URL.
- System libraries used directly: libcurl (FTP/FTPS) and libarchive (archives), both part of macOS.
- Optional runtime tool: `rclone` (Homebrew) for cloud and S3 volumes; not installed on the MacBook as of 2026-12-08.
- M3 test variables: `DUALIS_DAV_TEST`, `DUALIS_DAVS_TEST` (`host:port:user`) + `DUALIS_DAV_TEST_PASSWORD`; `DUALIS_FTP_TEST`, `DUALIS_FTPS_TEST`, `DUALIS_FTPM_TEST` (`host:port:user`) + `DUALIS_FTP_TEST_PASSWORD`, `DUALIS_FTP_TEST_HOME` (writable folder, `/ftp/dualis` for the vsftpd image); `DUALIS_RCLONE_TEST` (`http://host:port|user|fs`) + `DUALIS_RCLONE_TEST_PASSWORD`. Passwords are generated per run and never stored in the repo.
- M5: control socket `~/Library/Application Support/Dualis/dualis.sock`; plugins in `…/Dualis/Plugins/<id>/`; CLI at `build/Dualis.app/Contents/SharedSupport/bin/dualisctl`; `DUALIS_HOME` redirects the support folder (used by tests); `DUALIS_PASSWORD` supplies a password to `dualisctl volume add`.
- NFS: libnfs is vendored in `core/Vendor/CNFS` (no download at build time). Test variables: `DUALIS_NFS_TEST=host:port:/export`, optional `DUALIS_NFS_TEST_MOUNT=port`. Throwaway server: `debian:stable-slim` with `nfs-ganesha nfs-ganesha-vfs rpcbind`, `--privileged`, a Docker volume as export, ports bound to 127.0.0.1 (ganesha config: `NFS_Port`, `MNT_Port`, `Protocols = 3,4`, `allow_set_io_flusher_fail = true`, `Graceless`, export with `No_Root_Squash`).
- Sidebar state: `sidebar.json` in the support folder.
- Windows without Docker: `python core/Tests/Support/dav_test_server.py <folder> <port> <user> <password>` is a loopback WebDAV server for `DUALIS_DAV_TEST` (plain HTTP only; it does not replace a run against a real server).
