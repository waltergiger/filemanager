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
    /// Files and folders removed so far by a delete job, counted through the whole tree.
    public var removed = 0
    /// Cancel was asked for and the job is still letting go of the chunk it was in.
    public var cancelling = false
    /// Measured over the last five seconds; zero while nothing moves, which is how a stalled job shows.
    public var bytesPerSecond: Double = 0
    public var itemsPerSecond: Double = 0

    public var isActive: Bool { state == .queued || state == .running || state == .paused }

    public var secondsLeft: Double? {
        guard state == .running, bytesPerSecond >= 1, bytesTotal > bytesDone else { return nil }
        return Double(bytesTotal - bytesDone) / bytesPerSecond
    }

    public var fraction: Double {
        if bytesTotal > 0 { return min(1, Double(bytesDone) / Double(bytesTotal)) }
        return filesTotal > 0 ? min(1, Double(filesDone) / Double(filesTotal)) : 0
    }
}

/// Rate over a sliding window. A window (not a running average) so the number follows the transfer and drops to zero
/// within seconds when nothing arrives any more.
public struct SpeedMeter: Sendable {
    private var samples: [(at: Double, bytes: Int64, items: Int)] = []
    private let window: Double

    /// Five seconds: long enough that a volume which answers once a second still shows a steady number.
    public init(window: Double = 5) { self.window = window }

    public mutating func sample(at time: Double, bytes: Int64, items: Int) {
        samples.append((time, bytes, items))
        while samples.count > 2, samples[1].at <= time - window { samples.removeFirst() }
    }

    public mutating func reset() { samples = [] }

    private var span: Double {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return last.at - first.at
    }

    public var bytesPerSecond: Double {
        // Too short a span turns one chunk into an absurd rate.
        guard span >= 0.25, let first = samples.first, let last = samples.last else { return 0 }
        return max(0, Double(last.bytes - first.bytes) / span)
    }

    public var itemsPerSecond: Double {
        guard span >= 0.25, let first = samples.first, let last = samples.last else { return 0 }
        return max(0, Double(last.items - first.items) / span)
    }
}

/// Bytes of all files of a job that are in flight right now.
final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64 = 0

    func add(_ d: Int64) { lock.lock(); value += d; lock.unlock() }
    func reset() { lock.lock(); value = 0; lock.unlock() }
    func get() -> Int64 { lock.lock(); defer { lock.unlock() }; return value }
}

/// One file's share of the job's in-flight bytes; several files of a job are copied at the same time.
final class FileProgress: @unchecked Sendable {
    private let total: ProgressBox
    private let lock = NSLock()
    private var mine: Int64 = 0

    init(_ total: ProgressBox) { self.total = total }

    func set(_ v: Int64) {
        lock.lock()
        let d = v - mine
        mine = v
        lock.unlock()
        total.add(d)
    }
}

final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() { lock.lock(); value = true; lock.unlock() }
    func get() -> Bool { lock.lock(); defer { lock.unlock() }; return value }
}
