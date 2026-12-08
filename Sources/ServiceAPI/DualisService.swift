import DualisKit
import ProviderLocal
import VFSCore

@_exported import struct ProviderLocal.LocalPlace
@_exported import enum VFSCore.VFSError

/// The only surface the UI may use. In M0 it runs in-process; in M2 the same protocol is served over XPC.
public protocol DualisService: Sendable {
    func list(_ path: VFSPath) async throws -> [Entry]
    func stat(_ path: VFSPath) async throws -> Entry
    func localPlaces() -> [LocalPlace]
}

public final class InProcessService: DualisService {
    private let router = VFSRouter()
    private let local = LocalProvider()

    public init() {}

    private func provider(_ path: VFSPath) async throws -> any FileProvider {
        if path.volume == VFSPath.localVolume { return local }
        return try await router.provider(for: path)
    }

    public func list(_ path: VFSPath) async throws -> [Entry] {
        try await provider(path).listAll(path.path)
    }

    public func stat(_ path: VFSPath) async throws -> Entry {
        try await provider(path).stat(path.path)
    }

    public func localPlaces() -> [LocalPlace] {
        LocalVolumes.places()
    }
}
