import DualisKit
import Foundation
#if canImport(Network)
import Network
#endif
import VFSCore

public actor VolumeManager {
    public typealias Factory = @Sendable (VolumeRecord, String?) -> (any ConnectableProvider)?

    private struct Slot {
        var record: VolumeRecord
        var state: VolumeState = .unknown
        var latencyMs: Int?
        var provider: (any ConnectableProvider)?
        var attempt = 0
        var retry: Task<Void, Never>?
        var generation = 0
    }

    private let storeURL: URL
    private let secrets: any SecretStore
    private let connectTimeout: Duration
    private let backoff: [Duration]
    private let factory: Factory
    private var slots: [String: Slot] = [:]
    private var order: [String] = []
    private var subscribers: [UUID: AsyncStream<[VolumeStatus]>.Continuation] = [:]
    #if canImport(Network)
    private var monitor: NWPathMonitor?
    #endif

    public init(storeURL: URL, secrets: any SecretStore, connectTimeout: Duration = .seconds(3),
                backoff: [Duration] = [.seconds(5), .seconds(15), .seconds(60), .seconds(300)], factory: @escaping Factory) {
        self.storeURL = storeURL
        self.secrets = secrets
        self.connectTimeout = connectTimeout
        self.backoff = backoff
        self.factory = factory
    }

    // MARK: Lifecycle

    /// Loads the permanent mappings and probes them all in the background. Never waits for a server.
    public func start(watchNetwork: Bool = true) {
        if let data = try? Data(contentsOf: storeURL), let records = try? JSONDecoder().decode([VolumeRecord].self, from: data) {
            for r in records {
                slots[r.id] = Slot(record: r)
                order.append(r.id)
            }
        }
        publish()
        for id in order { probe(id) }
        #if canImport(Network)
        guard watchNetwork else { return }
        let monitor = NWPathMonitor()
        // Wi-Fi, VPN or cable changes are the moments an unreachable server is most likely to be back.
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { await self?.retryAll() }
        }
        monitor.start(queue: DispatchQueue(label: "dualis.reachability"))
        self.monitor = monitor
        #elseif os(Windows)
        guard watchNetwork else { return }
        WindowsNetworkWatch.start { [weak self] in Task { await self?.retryAll() } }
        #endif
    }

    public func statuses() -> [VolumeStatus] {
        order.compactMap { id in slots[id].map { VolumeStatus(record: $0.record, state: $0.state, latencyMs: $0.latencyMs) } }
    }

    public func updates() -> AsyncStream<[VolumeStatus]> {
        let key = UUID()
        return AsyncStream { continuation in
            subscribers[key] = continuation
            continuation.yield(statuses())
            continuation.onTermination = { _ in Task { await self.unsubscribe(key) } }
        }
    }

    private func unsubscribe(_ key: UUID) { subscribers[key] = nil }

    private func publish() {
        let all = statuses()
        for c in subscribers.values { c.yield(all) }
    }

    private func save() {
        let records = order.compactMap { slots[$0]?.record }
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(records).write(to: storeURL, options: .atomic)
    }

    // MARK: Editing

    public func add(_ record: VolumeRecord, secret: String?) {
        if slots[record.id] == nil { order.append(record.id) }
        slots[record.id]?.retry?.cancel()
        slots[record.id] = Slot(record: record)
        if let secret { secrets.setSecret(secret, for: record.id) }
        save()
        publish()
        probe(record.id)
    }

    /// Only the label changes; the connection stays as it is. An empty name goes back to the server's address.
    public func rename(_ id: String, to name: String) {
        guard slots[id] != nil else { return }
        slots[id]?.record.name = name.trimmingCharacters(in: .whitespaces)
        save()
        publish()
    }

    public func remove(_ id: String) async {
        guard let slot = slots[id] else { return }
        slot.retry?.cancel()
        slots[id] = nil
        order.removeAll { $0 == id }
        secrets.setSecret(nil, for: id)
        save()
        publish()
        await slot.provider?.disconnect()
    }

    // MARK: Access

    /// Fails at once when the volume is not online, so a caller never waits on a dead server.
    public func provider(for id: String) throws -> any FileProvider {
        guard let slot = slots[id] else { throw VFSError.unknownVolume(id) }
        guard slot.state.isOnline, let provider = slot.provider else { throw VFSError.offline }
        return provider
    }

    /// Called when a request on an online volume fails in a way that means the connection is gone.
    public func reportFailure(_ id: String, _ error: Error) {
        guard let slot = slots[id], slot.state.isOnline, Self.isConnectionLoss(error) else { return }
        let old = slot.provider
        Task { await old?.disconnect() }
        fail(id, error, generation: slot.generation)
    }

    public static func isConnectionLoss(_ error: Error) -> Bool {
        switch error as? VFSError {
        case .offline, .timeout: return true
        default: return false
        }
    }

    public func retry(_ id: String) {
        guard let slot = slots[id], !slot.state.isOnline, slot.state != .connecting else { return }
        slots[id]?.retry?.cancel()
        probe(id)
    }

    public func retryAll() {
        for id in order {
            if case .offline = slots[id]?.state { retry(id) }
        }
    }

    /// One-off connection attempt for the connect sheet. Returns the state and the fingerprint the server showed.
    public func test(_ record: VolumeRecord, secret: String?) async -> (VolumeState, String?) {
        guard let provider = factory(record, secret ?? secrets.secret(for: record.id)) else { return (.offline("This protocol is not available yet"), nil) }
        do {
            let fingerprint = try await Deadline.run(connectTimeout + provider.signInAllowance) { try await provider.connect() }
            await provider.disconnect()
            return (.online, fingerprint)
        } catch {
            return (Self.classify(error), nil)
        }
    }

    // MARK: State machine

    private func probe(_ id: String) {
        guard var slot = slots[id] else { return }
        slot.generation += 1
        let generation = slot.generation
        slot.state = .connecting
        slot.retry = nil
        slots[id] = slot
        publish()

        guard let provider = factory(slot.record, secrets.secret(for: id)) else {
            slots[id]?.state = .offline("This protocol is not available yet")
            publish()
            return
        }
        let timeout = connectTimeout
        Task {
            let started = ContinuousClock.now
            do {
                let fingerprint = try await Deadline.run(timeout + provider.signInAllowance) { try await provider.connect() }
                let elapsed = ContinuousClock.now - started
                self.connected(id, provider, fingerprint: fingerprint, generation: generation,
                               latencyMs: Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000))
            } catch {
                await provider.disconnect()
                self.fail(id, error, generation: generation)
            }
        }
    }

    private func connected(_ id: String, _ provider: any ConnectableProvider, fingerprint: String?, generation: Int, latencyMs: Int) {
        // A result from an attempt that was superseded (removed, edited, retried) must not overwrite newer state.
        guard var slot = slots[id], slot.generation == generation else {
            Task { await provider.disconnect() }
            return
        }
        slot.provider = provider
        slot.state = .online
        slot.attempt = 0
        slot.latencyMs = latencyMs
        if slot.record.hostKeyFingerprint == nil, let fingerprint {
            slot.record.hostKeyFingerprint = fingerprint
            slots[id] = slot
            save()
        }
        slots[id] = slot
        publish()
    }

    private func fail(_ id: String, _ error: Error, generation: Int) {
        guard var slot = slots[id], slot.generation == generation else { return }
        slot.provider = nil
        slot.latencyMs = nil
        slot.state = Self.classify(error)
        if case .offline = slot.state {
            let delay = backoff[min(slot.attempt, backoff.count - 1)]
            slot.attempt += 1
            // Quiet retry: the volume simply turns pale and comes back on its own.
            slot.retry = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                await self?.retry(id)
            }
        }
        slots[id] = slot
        publish()
    }

    private static func classify(_ error: Error) -> VolumeState {
        switch error as? VFSError {
        // Retrying a rejected sign-in or a changed server identity on a timer would be pointless or unsafe; both wait for the user.
        case .authFailed: return .needsAuth(VFSError.authFailed.message)
        case .hostKeyChanged: return .needsAuth(VFSError.hostKeyChanged.message)
        case .untrusted: return .needsAuth(VFSError.untrusted.message)
        case .some(let e): return .offline(e.message)
        case nil: return .offline("Unreachable")
        }
    }
}

/// Last known listings, so an offline volume can still be browsed read-only.
public actor ListingCache {
    private let directory: URL
    private var memory: [String: [Entry]] = [:]

    public init(directory: URL) {
        self.directory = directory
    }

    private func file(_ path: VFSPath) -> URL {
        let key = Data("\(path.volume)\n\(path.path)".utf8).base64EncodedString()
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "+", with: "-")
        return directory.appendingPathComponent(String(key.prefix(200)) + ".json")
    }

    public func store(_ entries: [Entry], for path: VFSPath) {
        memory[path.volume + "\n" + path.path] = entries
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file(path), options: .atomic)
    }

    public func entries(for path: VFSPath) -> [Entry]? {
        if let hit = memory[path.volume + "\n" + path.path] { return hit }
        guard let data = try? Data(contentsOf: file(path)) else { return nil }
        return try? JSONDecoder().decode([Entry].self, from: data)
    }
}
