import DualisKit

/// Test double; also the base for fault injection in later milestones.
public struct InMemoryProvider: FileProvider {
    private let tree: [String: [Entry]]

    public init(tree: [String: [Entry]]) {
        self.tree = tree
    }

    public func list(_ path: String) -> AsyncThrowingStream<[Entry], Error> {
        let result = tree[path]
        return AsyncThrowingStream { continuation in
            if let result {
                continuation.yield(result)
                continuation.finish()
            } else {
                continuation.finish(throwing: VFSError.notFound)
            }
        }
    }

    public func stat(_ path: String) async throws -> Entry {
        let p = VFSPath(path: path)
        if tree[p.path] != nil { return Entry(name: p.lastComponent, kind: .directory) }
        if let e = tree[p.parent.path]?.first(where: { $0.name == p.lastComponent }) { return e }
        throw VFSError.notFound
    }
}
