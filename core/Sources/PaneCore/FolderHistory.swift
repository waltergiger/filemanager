/// Back and forward through the folders a pane has shown, as in a browser: going somewhere new drops what lay ahead.
public struct FolderHistory<Place: Sendable>: Sendable {
    public private(set) var back: [Place] = []
    public private(set) var forward: [Place] = []
    private let limit: Int

    public init(limit: Int = 100) {
        self.limit = max(1, limit)
    }

    /// The pane is leaving `place` for a folder that was picked, not reached through back or forward.
    public mutating func visited(leaving place: Place) {
        back.append(place)
        if back.count > limit { back.removeFirst(back.count - limit) }
        forward.removeAll()
    }

    public mutating func goBack(from here: Place) -> Place? {
        guard let place = back.popLast() else { return nil }
        forward.append(here)
        return place
    }

    public mutating func goForward(from here: Place) -> Place? {
        guard let place = forward.popLast() else { return nil }
        back.append(here)
        return place
    }

    public mutating func clear() {
        back.removeAll()
        forward.removeAll()
    }
}
