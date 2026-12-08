import DualisKit
import Foundation
import Operations
import ProviderLocal
import VFSCore

@_exported import enum Operations.ConflictPolicy
@_exported import struct Operations.JobRequest
@_exported import struct Operations.JobSnapshot

@_exported import struct ProviderLocal.LocalPlace
@_exported import enum VFSCore.VFSError

/// The only surface the UI may use. In M0 it runs in-process; in M2 the same protocol is served over XPC.
public protocol DualisService: Sendable {
    func list(_ path: VFSPath) async throws -> [Entry]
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
}

public final class InProcessService: DualisService {
    private let router = VFSRouter()
    private let local = LocalProvider()
    private let engine: OperationEngine

    public init() {
        let router = router
        let local = local
        engine = OperationEngine { path in
            if path.volume == VFSPath.localVolume { return local }
            return try await router.provider(for: path)
        }
    }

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
