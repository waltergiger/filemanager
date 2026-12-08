import DualisKit
import Foundation
import Operations
import ProviderLocal
import ProviderSFTP
import ProviderArchive
import ProviderFTP
import ProviderRclone
import ProviderSMB
import ProviderWebDAV
import VFSCore
import Volumes

@_exported import struct Volumes.VolumeRecord
@_exported import enum Volumes.VolumeState
@_exported import struct Volumes.VolumeStatus

@_exported import enum Operations.ConflictPolicy
@_exported import struct Operations.JobRequest
@_exported import struct Operations.JobSnapshot

@_exported import struct ProviderLocal.LocalPlace
@_exported import enum VFSCore.VFSError

/// The only surface the UI may use. In M0 it runs in-process; in M2 the same protocol is served over XPC.
public struct FolderContents: Sendable {
    public var entries: [Entry]
    /// True when the volume is offline and this is the last listing seen, shown read-only.
    public var stale: Bool
}

public protocol DualisService: Sendable {
    func list(_ path: VFSPath) async throws -> FolderContents

    func volumeUpdates() async -> AsyncStream<[VolumeStatus]>
    func addVolume(_ record: VolumeRecord, secret: String?) async
    func removeVolume(_ id: String) async
    func retryVolume(_ id: String) async
    func testVolume(_ record: VolumeRecord, secret: String?) async -> (VolumeState, String?)
    func stat(_ path: VFSPath) async throws -> Entry
    func localPlaces() -> [LocalPlace]

    func makeDirectory(_ path: VFSPath) async throws
    func readHead(_ path: VFSPath, maxBytes: Int) async throws -> Data

    /// Every copy, move and delete is a background job; the caller only submits and observes.
    @discardableResult func submit(_ request: JobRequest) async -> UInt64
    func jobUpdates() async -> AsyncStream<[JobSnapshot]>
    func pauseJob(_ id: UInt64) async
    func resumeJob(_ id: UInt64) async
    func cancelJob(_ id: UInt64) async
    func dismissJob(_ id: UInt64) async

    /// Stops helper processes. Called once when the app quits.
    func shutdown()
}

public final class InProcessService: DualisService {
    private let local = LocalProvider()
    private let engine: OperationEngine
    private let volumes: VolumeManager
    private let cache: ListingCache
    private let archives = ArchiveMounts()

    public init(supportDir: URL, secrets: any SecretStore = KeychainSecretStore()) {
        let local = local
        let volumes = VolumeManager(storeURL: supportDir.appendingPathComponent("volumes.json"), secrets: secrets) { record, secret in
            if record.proto == .smb {
                // The first path component is the share; without one the volume opens on the server's share list.
                let share = record.path.split(separator: "/").first.map(String.init)
                return SMBProvider(config: SMBConfig(host: record.host, port: record.port, user: record.user, password: secret ?? "",
                                                     initialShare: share, requireEncryption: record.requireEncryption ?? false))
            }
            switch record.proto {
            case .webdav:
                return WebDAVProvider(config: WebDAVConfig(secure: record.plainHTTP != true, host: record.host, port: record.port, user: record.user,
                                                           password: secret ?? "", probePath: record.path, pinnedCertificate: record.hostKeyFingerprint))
            case .ftp, .ftps:
                let security: FTPConfig.Security = record.proto == .ftp ? .none : record.port == 990 ? .implicitTLS : .explicitTLS
                return FTPProvider(config: FTPConfig(host: record.host, port: record.port, user: record.user.isEmpty ? "anonymous" : record.user,
                                                     password: secret ?? "", security: security,
                                                     acceptUntrustedCertificate: record.acceptUntrustedCertificate ?? false, probePath: record.path))
            case .rclone:
                return RcloneProvider(config: RcloneConfig(fs: record.host.contains(":") ? record.host : record.host + ":", probePath: record.path))
            default: break
            }
            guard record.proto == .sftp else { return nil }
            let auth: SFTPConfig.Auth = record.auth == .password
                ? .password(secret ?? "")
                : .keyFile(path: record.keyPath ?? "~/.ssh/id_ed25519", passphrase: secret)
            return SFTPProvider(config: SFTPConfig(host: record.host, port: record.port, user: record.user, auth: auth,
                                                   pinnedFingerprint: record.hostKeyFingerprint))
        }
        self.volumes = volumes
        cache = ListingCache(directory: supportDir.appendingPathComponent("cache"))
        let archives = archives
        engine = OperationEngine { path in
            if path.volume == VFSPath.localVolume { return local }
            if let file = path.archiveFile { return await archives.provider(for: file) }
            return try await volumes.provider(for: path.volume)
        }
        Task { await volumes.start() }
    }

    public func volumeUpdates() async -> AsyncStream<[VolumeStatus]> { await volumes.updates() }
    public func addVolume(_ record: VolumeRecord, secret: String?) async { await volumes.add(record, secret: secret) }
    public func removeVolume(_ id: String) async { await volumes.remove(id) }
    public func retryVolume(_ id: String) async { await volumes.retry(id) }
    public func testVolume(_ record: VolumeRecord, secret: String?) async -> (VolumeState, String?) { await volumes.test(record, secret: secret) }

    public func makeDirectory(_ path: VFSPath) async throws { try await provider(path).mkdir(path.path) }

    public func readHead(_ path: VFSPath, maxBytes: Int) async throws -> Data {
        try await provider(path).read(path.path, offset: 0, length: maxBytes)
    }

    public func submit(_ request: JobRequest) async -> UInt64 { await engine.submit(request) }
    public func jobUpdates() async -> AsyncStream<[JobSnapshot]> { await engine.updates() }
    public func pauseJob(_ id: UInt64) async { await engine.pause(id) }
    public func resumeJob(_ id: UInt64) async { await engine.resume(id) }
    public func cancelJob(_ id: UInt64) async { await engine.cancel(id) }
    public func dismissJob(_ id: UInt64) async { await engine.dismiss(id) }
    public func shutdown() { RcloneDaemon.terminateNow() }

    private func provider(_ path: VFSPath) async throws -> any FileProvider {
        if path.volume == VFSPath.localVolume { return local }
        if let file = path.archiveFile { return await archives.provider(for: file) }
        return try await volumes.provider(for: path.volume)
    }

    public func list(_ path: VFSPath) async throws -> FolderContents {
        if path.volume == VFSPath.localVolume {
            return FolderContents(entries: try await local.listAll(path.path), stale: false)
        }
        if let file = path.archiveFile {
            return FolderContents(entries: try await archives.provider(for: file).listAll(path.path), stale: false)
        }
        do {
            let p = try await volumes.provider(for: path.volume)
            let entries = try await Deadline.run(.seconds(15)) { try await p.listAll(path.path) }
            await cache.store(entries, for: path)
            return FolderContents(entries: entries, stale: false)
        } catch {
            await volumes.reportFailure(path.volume, error)
            // An unreachable volume still shows what was there last time, instead of an error.
            if VolumeManager.isConnectionLoss(error), let cached = await cache.entries(for: path) {
                return FolderContents(entries: cached, stale: true)
            }
            throw error
        }
    }

    public func stat(_ path: VFSPath) async throws -> Entry {
        try await provider(path).stat(path.path)
    }

    public func localPlaces() -> [LocalPlace] {
        LocalVolumes.places()
    }
}

/// Keeps one provider per open archive so its index and unpack cache are reused; a changed file gets a fresh one.
actor ArchiveMounts {
    private var open: [String: (stamp: Date?, provider: ArchiveProvider)] = [:]
    private var order: [String] = []

    func provider(for file: String) -> ArchiveProvider {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date
        if let hit = open[file], hit.stamp == stamp { return hit.provider }
        let made = ArchiveProvider(archivePath: file)
        open[file] = (stamp, made)
        order.removeAll { $0 == file }
        order.append(file)
        // Each open archive may hold unpacked data on disk; only the most recent few are kept.
        while order.count > 6 { open[order.removeFirst()] = nil }
        return made
    }
}
