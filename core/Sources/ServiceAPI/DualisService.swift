import DualisKit
import Foundation
import Operations
import ProviderLocal
#if canImport(ProviderNFS)
import ProviderNFS
#endif
#if canImport(ProviderSFTP)
import ProviderSFTP
#endif
#if canImport(ProviderArchive)
import ProviderArchive
#endif
#if canImport(ProviderFTP)
import ProviderFTP
#endif
import ProviderPlugin
import ProviderRclone
#if canImport(ProviderSMB)
import ProviderSMB
#endif
#if canImport(ProviderWebDAV)
import ProviderWebDAV
#endif
import Tools
import VFSCore
import Volumes

@_exported import struct Volumes.VolumeRecord
@_exported import struct Volumes.ServerHistory
@_exported import enum Volumes.VolumeState
@_exported import struct Volumes.VolumeStatus

@_exported import enum Operations.ConflictPolicy
@_exported import struct Operations.JobRequest
@_exported import struct Operations.JobSnapshot

@_exported import struct ProviderLocal.LocalPlace
@_exported import struct ProviderPlugin.InstalledPlugin
@_exported import enum Tools.ChecksumAlgorithm
@_exported import enum Tools.MultiRename
@_exported import struct Tools.RenameProposal
@_exported import struct Tools.RenameRule
@_exported import enum Tools.SearchEvent
@_exported import struct Tools.SearchHit
@_exported import struct Tools.SearchQuery
@_exported import struct Tools.SyncItem
@_exported import enum Tools.SyncMode
@_exported import struct Tools.SyncOptions
@_exported import enum Tools.SyncPlanner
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
    func renameVolume(_ id: String, to name: String) async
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

    // Tools. All of them work on any mix of volumes, since they only use the provider contract.
    func findFiles(in root: VFSPath, query: SearchQuery) async -> AsyncThrowingStream<SearchEvent, Error>
    /// Carries out the proposals that change a name and have no problem. Returns one message per failure.
    func renameItems(in folder: VFSPath, _ proposals: [RenameProposal]) async -> [String]
    func checksum(_ path: VFSPath, algorithm: ChecksumAlgorithm) async throws -> String
    /// Offset of the first differing byte, nil when the two files are identical.
    func firstDifference(_ a: VFSPath, _ b: VFSPath) async throws -> Int64?
    func scanSync(left: VFSPath, right: VFSPath, options: SyncOptions) async throws -> [SyncItem]
    /// Turns the chosen actions into ordinary background jobs and returns their ids.
    func applySync(_ items: [SyncItem], left: VFSPath, right: VFSPath) async -> [UInt64]

    func installedPlugins() -> [InstalledPlugin]

    /// Stops helper processes. Called once when the app quits.
    func shutdown()
}

public final class InProcessService: DualisService {
    private let local = LocalProvider()
    private let engine: OperationEngine
    private let volumes: VolumeManager
    private let cache: ListingCache
    private let archives = ArchiveMounts()
    private let plugins: PluginRegistry

    public init(supportDir: URL, secrets: any SecretStore = SystemSecretStore()) {
        let local = local
        let plugins = PluginRegistry(directory: supportDir.appendingPathComponent("Plugins"))
        self.plugins = plugins
        let volumes = VolumeManager(storeURL: supportDir.appendingPathComponent("volumes.json"), secrets: secrets) { record, secret in
            #if canImport(ProviderSMB)
            if record.proto == .smb {
                // The first path component is the share; without one the volume opens on the server's share list.
                let share = record.path.split(separator: "/").first.map(String.init)
                return SMBProvider(config: SMBConfig(host: record.host, port: record.port, user: record.user, password: secret ?? "",
                                                     initialShare: share, requireEncryption: record.requireEncryption ?? false))
            }
            #endif
            switch record.proto {
            #if canImport(ProviderWebDAV)
            case .webdav:
                return WebDAVProvider(config: WebDAVConfig(secure: record.plainHTTP != true, host: record.host, port: record.port, user: record.user,
                                                           password: secret ?? "", probePath: record.path, pinnedCertificate: record.hostKeyFingerprint))
            #endif
            #if canImport(ProviderFTP)
            case .ftp, .ftps:
                let security: FTPConfig.Security = record.proto == .ftp ? .none : record.port == 990 ? .implicitTLS : .explicitTLS
                return FTPProvider(config: FTPConfig(host: record.host, port: record.port, user: record.user.isEmpty ? "anonymous" : record.user,
                                                     password: secret ?? "", security: security,
                                                     acceptUntrustedCertificate: record.acceptUntrustedCertificate ?? false, probePath: record.path))
            #endif
            #if canImport(ProviderNFS)
            case .nfs:
                let ids = NFSConfig.ids(record.user)
                return NFSProvider(config: NFSConfig(host: record.host, port: record.port, export: record.path, version: record.nfsVersion == 4 ? 4 : 3,
                                                     uid: ids.uid, gid: ids.gid))
            #endif
            case .plugin:
                // The host field names the plugin; an unknown or unsafe one gives no provider and the volume stays offline.
                guard let plugin = plugins.find(record.host) else { return nil }
                return PluginProvider(config: PluginConfig(plugin: plugin, user: record.user, path: record.path, secret: secret))
            case .rclone:
                return RcloneProvider(config: RcloneConfig(fs: record.host.contains(":") ? record.host : record.host + ":", probePath: record.path))
            default: break
            }
            #if canImport(ProviderSFTP)
            guard record.proto == .sftp else { return nil }
            let auth: SFTPConfig.Auth = record.auth == .password
                ? .password(secret ?? "")
                : .keyFile(path: record.keyPath ?? "~/.ssh/id_ed25519", passphrase: secret)
            return SFTPProvider(config: SFTPConfig(host: record.host, port: record.port, user: record.user, auth: auth,
                                                   pinnedFingerprint: record.hostKeyFingerprint))
            #else
            return nil
            #endif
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
    public func renameVolume(_ id: String, to name: String) async { await volumes.rename(id, to: name) }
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
    public func installedPlugins() -> [InstalledPlugin] { plugins.all() }

    // MARK: Tools

    public func findFiles(in root: VFSPath, query: SearchQuery) async -> AsyncThrowingStream<SearchEvent, Error> {
        do {
            return FileSearch.run(root: root, query: query, provider: try await provider(root))
        } catch {
            return AsyncThrowingStream { $0.finish(throwing: error) }
        }
    }

    public func renameItems(in folder: VFSPath, _ proposals: [RenameProposal]) async -> [String] {
        let todo = proposals.filter { $0.changes && $0.problem == nil }
        guard !todo.isEmpty else { return [] }
        let p: any FileProvider
        do { p = try await provider(folder) } catch { return [(error as? VFSError)?.message ?? "Volume not available"] }
        var failures: [String] = []
        let leaving = Set(todo.map(\.oldName))
        // A name that another item in the batch still holds (a → b while b → c, or a swap) is freed first by
        // parking its holder under a temporary name; otherwise the order of the list would decide who gets overwritten.
        var steps: [(from: String, to: String, label: String)] = []
        var second: [(from: String, to: String, label: String)] = []
        for (i, item) in todo.enumerated() {
            if leaving.contains(item.newName) {
                let parked = ".dualis-rename-\(UUID().uuidString.prefix(8))-\(i)"
                steps.append((item.oldName, parked, item.oldName))
                second.append((parked, item.newName, item.oldName))
            } else {
                second.append((item.oldName, item.newName, item.oldName))
            }
        }
        for step in steps + second {
            do {
                // Renaming onto an existing file would silently replace it on most volumes. A change of case only is
                // the same file on case-insensitive volumes and must be let through.
                if step.from.lowercased() != step.to.lowercased(), (try? await p.stat(folder.appending(step.to).path)) != nil {
                    throw VFSError.exists
                }
                try await p.rename(folder.appending(step.from).path, to: folder.appending(step.to).path)
            } catch {
                failures.append("\(step.label): \((error as? VFSError)?.message ?? error.localizedDescription)")
            }
        }
        return failures
    }

    public func checksum(_ path: VFSPath, algorithm: ChecksumAlgorithm) async throws -> String {
        try await Checksum.compute(path.path, provider: try await provider(path), algorithm: algorithm)
    }

    public func firstDifference(_ a: VFSPath, _ b: VFSPath) async throws -> Int64? {
        try await ContentCompare.firstDifference(a.path, on: try await provider(a), b.path, on: try await provider(b))
    }

    public func scanSync(left: VFSPath, right: VFSPath, options: SyncOptions) async throws -> [SyncItem] {
        try await SyncPlanner.scan(left: left, on: try await provider(left), right: right, on: try await provider(right), options: options)
    }

    public func applySync(_ items: [SyncItem], left: VFSPath, right: VFSPath) async -> [UInt64] {
        func parent(_ relative: String) -> String { relative.contains("/") ? String(relative[..<relative.lastIndex(of: "/")!]) : "" }
        func at(_ root: VFSPath, _ relative: String) -> VFSPath { relative.isEmpty ? root : VFSPath(volume: root.volume, path: root.path + "/" + relative) }
        var jobs: [UInt64] = []
        // One copy job per target folder: the engine copies a set of sources into one destination.
        for (action, from, to) in [(SyncItem.Action.copyRight, left, right), (.copyLeft, right, left)] {
            let groups = Dictionary(grouping: items.filter { $0.action == action }, by: { parent($0.relativePath) })
            for folder in groups.keys.sorted() {
                let sources = groups[folder]!.map { at(from, $0.relativePath) }
                jobs.append(await engine.submit(JobRequest(kind: .copy, sources: sources, destination: at(to, folder), conflict: .overwrite)))
            }
        }
        for (action, root) in [(SyncItem.Action.deleteRight, right), (.deleteLeft, left)] {
            let doomed = items.filter { $0.action == action }.map { at(root, $0.relativePath) }
            guard !doomed.isEmpty else { continue }
            // Local deletions go to the Trash so a wrong sync direction can be undone; remote volumes have no Trash.
            jobs.append(await engine.submit(JobRequest(kind: .delete(toTrash: root.volume == VFSPath.localVolume), sources: doomed)))
        }
        return jobs
    }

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

#if !canImport(ProviderArchive)
/// Archives are not built on this system: their volumes answer "not supported".
struct ArchiveProvider: FileProvider {
    init(archivePath: String) {}
    func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> { AsyncThrowingStream { $0.finish(throwing: VFSError.unsupported) } }
    func stat(_ path: String) async throws -> Entry { throw VFSError.unsupported }
}
#endif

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
