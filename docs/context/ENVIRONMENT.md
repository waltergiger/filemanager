# Environment

- macOS 27, Apple silicon. Deployment target: macOS 14.
- Toolchain: Xcode with Swift 6.4, Swift Package Manager (tools version 6.0). No Xcode project.
- Build: `swift build` · Test: `swift test` · Benchmark: `DUALIS_BENCH=1 swift test`
- App bundle: `./scripts/make-app.sh` then `open build/Dualis.app` (unsigned, local use).
- Dependencies: Citadel (SSH/SFTP) and its swift-nio stack; AMSMB2 (SMB, bundles libsmb2, dynamic library). Fetched by SwiftPM.
- SMB tests: Docker (OrbStack) with `dockurr/samba` bound to 127.0.0.1:4450; the password is generated per run and passed only through `DUALIS_SMB_TEST_PASSWORD`.
- User data: `~/Library/Application Support/Dualis/` (`settings.json`, `session.json`, `volumes.json`, `cache/`); secrets in the login Keychain under service `dev.dualis.volume`.
- Integration tests for remote providers (from M2): Docker containers (Samba, OpenSSH, vsftpd, nginx-dav, MinIO).
- Git remote: Gitea `wgi/filemanager` on the Mac mini (Tailscale).
- System libraries used directly: libcurl (FTP/FTPS) and libarchive (archives), both part of macOS.
- Optional runtime tool: `rclone` (Homebrew) for cloud and S3 volumes; not installed on the MacBook as of 2026-12-08.
- M3 test variables: `DUALIS_DAV_TEST`, `DUALIS_DAVS_TEST` (`host:port:user`) + `DUALIS_DAV_TEST_PASSWORD`; `DUALIS_FTP_TEST`, `DUALIS_FTPS_TEST`, `DUALIS_FTPM_TEST` (`host:port:user`) + `DUALIS_FTP_TEST_PASSWORD`, `DUALIS_FTP_TEST_HOME` (writable folder, `/ftp/dualis` for the vsftpd image); `DUALIS_RCLONE_TEST` (`http://host:port|user|fs`) + `DUALIS_RCLONE_TEST_PASSWORD`. Passwords are generated per run and never stored in the repo.
- M5: control socket `~/Library/Application Support/Dualis/dualis.sock`; plugins in `…/Dualis/Plugins/<id>/`; CLI at `build/Dualis.app/Contents/SharedSupport/bin/dualisctl`; `DUALIS_HOME` redirects the support folder (used by tests); `DUALIS_PASSWORD` supplies a password to `dualisctl volume add`.
