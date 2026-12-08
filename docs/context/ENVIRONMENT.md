# Environment

- macOS 27, Apple silicon. Deployment target: macOS 14.
- Toolchain: Xcode with Swift 6.4, Swift Package Manager (tools version 6.0). No Xcode project.
- Build: `swift build` · Test: `swift test` · Benchmark: `DUALIS_BENCH=1 swift test`
- App bundle: `./scripts/make-app.sh` then `open build/Dualis.app` (unsigned, local use).
- Dependencies: Citadel (SSH/SFTP) and its swift-nio stack, fetched by SwiftPM.
- User data: `~/Library/Application Support/Dualis/` (`settings.json`, `session.json`, `volumes.json`, `cache/`); secrets in the login Keychain under service `dev.dualis.volume`.
- Integration tests for remote providers (from M2): Docker containers (Samba, OpenSSH, vsftpd, nginx-dav, MinIO).
- Git remote: Gitea `wgi/filemanager` on the Mac mini (Tailscale).
