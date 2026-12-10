import DualisKit
import Foundation

/// What a drop of files onto a folder may do. Pure, so every drop target (sidebar rows, panes) answers the same way.
public enum DropRules {
    public enum Refusal: Sendable, Equatable {
        case nothing, ontoItself, intoItself, alreadyThere

        public var message: String {
            switch self {
            case .nothing: "Nothing to drop."
            case .ontoItself: "A folder cannot be dropped onto itself."
            case .intoItself: "A folder cannot be put inside itself."
            case .alreadyThere: "These items are already in that folder."
            }
        }
    }

    public static func refusal(sources: [VFSPath], destination: VFSPath) -> Refusal? {
        guard !sources.isEmpty else { return .nothing }
        if sources.contains(destination) { return .ontoItself }
        // Copying a folder into its own subtree would recurse until the disk is full.
        if sources.contains(where: { isInside(destination, $0) }) { return .intoItself }
        if sources.allSatisfy({ $0.parent == destination }) { return .alreadyThere }
        return nil
    }

    public static func isInside(_ path: VFSPath, _ folder: VFSPath) -> Bool {
        guard path.volume == folder.volume, path != folder else { return false }
        return folder.isRoot || path.path.hasPrefix(folder.path + "/")
    }

    /// Copy unless ⌘ is held: a slip of the mouse then never takes files away from where they were.
    public static func isMove(command: Bool, moveAllowed: Bool) -> Bool { command && moveAllowed }
}
