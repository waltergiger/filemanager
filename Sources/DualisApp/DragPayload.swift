import AppKit
import DualisKit
import PaneCore

/// What travels on the pasteboard during a drag. Items from Dualis carry their volume and path; local ones also
/// carry a file URL so Finder and other apps accept them. Drags from Finder arrive with file URLs only.
struct DragPayload: Sendable {
    static let type = NSPasteboard.PasteboardType("dev.dualis.paths")
    static let accepted: [NSPasteboard.PasteboardType] = [type, .fileURL]

    /// Known without touching a disk.
    var paths: [VFSPath] = []
    /// From other apps. May be file-reference URLs, which only the file system can turn into paths.
    var foreignURLs: [String] = []

    var isEmpty: Bool { paths.isEmpty && foreignURLs.isEmpty }

    static func item(for path: VFSPath) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        if let data = try? JSONEncoder().encode(path) { item.setData(data, forType: type) }
        if path.volume == VFSPath.localVolume { item.setString(URL(fileURLWithPath: path.path).absoluteString, forType: .fileURL) }
        return item
    }

    init(_ pasteboard: NSPasteboard) {
        for item in pasteboard.pasteboardItems ?? [] {
            if let data = item.data(forType: Self.type), let path = try? JSONDecoder().decode(VFSPath.self, from: data) {
                paths.append(path)
            } else if let url = item.string(forType: .fileURL) {
                foreignURLs.append(url)
            }
        }
    }

    /// Copy by default, move with ⌘. ⌘ narrows the mask AppKit reports to "generic", so that counts as leave to move.
    @MainActor static func operation(for info: NSDraggingInfo) -> NSDragOperation {
        let mask = info.draggingSourceOperationMask
        if DropRules.isMove(command: NSEvent.modifierFlags.contains(.command), moveAllowed: !mask.isDisjoint(with: [.move, .generic])) {
            return mask.contains(.move) ? .move : .generic
        }
        return mask.contains(.copy) ? .copy : mask.contains(.generic) ? .generic : []
    }

    @MainActor static func isMove(_ info: NSDraggingInfo) -> Bool {
        let op = operation(for: info)
        return op == .move || (op == .generic && NSEvent.modifierFlags.contains(.command))
    }

    /// Resolving a file-reference URL asks the file system, and a file on a dead network mount can make that wait,
    /// so it never happens on the main thread.
    func resolved() async -> [VFSPath] {
        guard !foreignURLs.isEmpty else { return paths }
        let urls = foreignURLs
        let extra = await Task.detached {
            urls.compactMap { text -> VFSPath? in
                guard let url = URL(string: text), url.isFileURL, let real = (url as NSURL).filePathURL else { return nil }
                return VFSPath(path: real.standardizedFileURL.path)
            }
        }.value
        return paths + extra
    }
}
