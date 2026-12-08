import DualisKit
import Foundation

public enum ConflictPolicy: Sendable, Equatable, CaseIterable {
    case skip, overwrite, keepBoth
}

public struct JobRequest: Sendable {
    public enum Kind: Sendable, Equatable {
        case copy, move
        case delete(toTrash: Bool)
    }

    public var kind: Kind
    public var sources: [VFSPath]
    /// Target folder for copy and move.
    public var destination: VFSPath?
    public var conflict: ConflictPolicy

    public init(kind: Kind, sources: [VFSPath], destination: VFSPath? = nil, conflict: ConflictPolicy = .skip) {
        self.kind = kind
        self.sources = sources
        self.destination = destination
        self.conflict = conflict
    }
}

public struct JobSnapshot: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable { case queued, running, paused, finished, cancelled }

    public let id: UInt64
    public var title: String
    public var state: State = .queued
    public var filesDone = 0
    public var filesTotal = 0
    public var bytesDone: Int64 = 0
    public var bytesTotal: Int64 = 0
    public var current = ""
    public var skipped = 0
    public var errors: [String] = []
    public var touched: [VFSPath] = []

    public var isActive: Bool { state == .queued || state == .running || state == .paused }

    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return filesTotal > 0 ? min(1, Double(filesDone) / Double(filesTotal)) : 0
    }
}

final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0

    func set(_ v: Int64) { lock.lock(); value = v; lock.unlock() }
    func get() -> Int64 { lock.lock(); defer { lock.unlock() }; return value }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
