import DualisKit
import Foundation
import VFSCore

public struct SyncOptions: Sendable, Equatable {
    public enum Compare: String, Sendable, CaseIterable {
        /// Same size and modification time (within the tolerance) counts as equal.
        case sizeAndTime
        /// For servers that do not keep modification times: same size counts as equal.
        case sizeOnly
        /// Reads both files. Slow, but certain.
        case content
    }

    public var compare = Compare.sizeAndTime
    public var includeHidden = false
    public var includeSubfolders = true
    /// FAT and some servers store times in 2-second steps.
    public var timeTolerance: Double = 2

    public init() {}
}

public enum SyncMode: String, Sendable, CaseIterable {
    /// Newer and missing files are copied in both directions; nothing is deleted.
    case both
    /// Left is the source: missing and newer files go right; nothing is deleted.
    case updateRight
    /// Right becomes an exact copy of left, including deleting what only exists on the right.
    case mirrorRight
}

public struct SyncItem: Sendable, Equatable, Identifiable {
    public enum State: String, Sendable { case equal, leftOnly, rightOnly, leftNewer, rightNewer, different }
    public enum Action: String, Sendable, CaseIterable { case none, copyRight, copyLeft, deleteRight, deleteLeft }

    /// Relative to both roots, without a leading slash.
    public var relativePath: String
    public var isDirectory: Bool
    public var left: Entry?
    public var right: Entry?
    public var state: State
    public var action: Action = .none

    public init(relativePath: String, isDirectory: Bool, left: Entry? = nil, right: Entry? = nil, state: State, action: Action = .none) {
        self.relativePath = relativePath
        self.isDirectory = isDirectory
        self.left = left
        self.right = right
        self.state = state
        self.action = action
    }

    public var id: String { relativePath }

    /// Actions that make sense for this item, in the order a user would cycle through them.
    public var possibleActions: [Action] {
        switch state {
        case .equal: return [.none]
        case .leftOnly: return [.copyRight, .deleteLeft, .none]
        case .rightOnly: return [.copyLeft, .deleteRight, .none]
        default: return [.copyRight, .copyLeft, .none]
        }
    }
}

public enum SyncPlanner {
    /// Compares two trees. A folder that exists on one side only is reported as one item and not descended into:
    /// copying or deleting it is a single recursive job.
    public static func scan(left: VFSPath, on lp: any FileProvider, right: VFSPath, on rp: any FileProvider, options: SyncOptions,
                            onFolder: @Sendable (String) -> Void = { _ in }) async throws -> [SyncItem] {
        var items: [SyncItem] = []
        var queue = [""]
        while !queue.isEmpty {
            try Task.checkCancellation()
            let relative = queue.removeFirst()
            onFolder(relative.isEmpty ? "/" : relative)
            func full(_ root: VFSPath) -> String { relative.isEmpty ? root.path : root.appending(relative).path }
            async let l = lp.listAll(full(left))
            async let r = rp.listAll(full(right))
            let (leftEntries, rightEntries) = try await (l, r)
            let visible = { (e: Entry) in options.includeHidden || !e.isHidden }
            let lmap = Dictionary(leftEntries.filter(visible).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            let rmap = Dictionary(rightEntries.filter(visible).map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
            for name in Set(lmap.keys).union(rmap.keys).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let path = relative.isEmpty ? name : relative + "/" + name
                switch (lmap[name], rmap[name]) {
                case let (a?, nil):
                    items.append(SyncItem(relativePath: path, isDirectory: a.isDirectory, left: a, right: nil, state: .leftOnly))
                case let (nil, b?):
                    items.append(SyncItem(relativePath: path, isDirectory: b.isDirectory, left: nil, right: b, state: .rightOnly))
                case let (a?, b?):
                    if a.isDirectory && b.isDirectory {
                        // Links are compared as entries but never followed, so the scan cannot leave the two trees.
                        if options.includeSubfolders && !a.isLink && !b.isLink { queue.append(path) }
                    } else if a.isDirectory != b.isDirectory {
                        items.append(SyncItem(relativePath: path, isDirectory: false, left: a, right: b, state: .different))
                    } else {
                        let state = try await compare(a, left.appending(path).path, lp, b, right.appending(path).path, rp, options)
                        items.append(SyncItem(relativePath: path, isDirectory: false, left: a, right: b, state: state))
                    }
                default: break
                }
            }
        }
        return items
    }

    private static func compare(_ a: Entry, _ pa: String, _ lp: any FileProvider, _ b: Entry, _ pb: String, _ rp: any FileProvider,
                                _ options: SyncOptions) async throws -> SyncItem.State {
        func byTime() -> SyncItem.State {
            if abs(a.modified - b.modified) <= options.timeTolerance { return .different }
            return a.modified > b.modified ? .leftNewer : .rightNewer
        }
        switch options.compare {
        case .sizeOnly:
            return a.size == b.size ? .equal : byTime()
        case .sizeAndTime:
            if a.size == b.size && abs(a.modified - b.modified) <= options.timeTolerance { return .equal }
            return byTime()
        case .content:
            if a.size == b.size, try await ContentCompare.firstDifference(pa, on: lp, pb, on: rp) == nil { return .equal }
            return byTime()
        }
    }

    /// Fills in the default action for every item. Pure, so the user can switch modes without rescanning.
    public static func assign(_ items: [SyncItem], mode: SyncMode) -> [SyncItem] {
        items.map { item in
            var out = item
            switch (item.state, mode) {
            case (.equal, _): out.action = .none
            case (.leftOnly, _): out.action = .copyRight
            case (.rightOnly, .both): out.action = .copyLeft
            case (.rightOnly, .updateRight): out.action = .none
            case (.rightOnly, .mirrorRight): out.action = .deleteRight
            case (.leftNewer, _): out.action = .copyRight
            case (.rightNewer, .both): out.action = .copyLeft
            case (.rightNewer, .updateRight): out.action = .none
            case (.rightNewer, .mirrorRight): out.action = .copyRight
            // Same age but different content: no safe guess in a two-way sync, so the user decides.
            case (.different, .both), (.different, .updateRight): out.action = .none
            case (.different, .mirrorRight): out.action = .copyRight
            }
            return out
        }
    }
}
