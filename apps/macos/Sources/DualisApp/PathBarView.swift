import AppKit
import DualisKit
import PaneCore

/// The path line of a pane. Every part is a link to that folder; when the path is too long, the front is cut.
final class PathBarView: NSView {
    var onNavigate: ((PathCrumb) -> Void)?
    var crumbs: [PathCrumb] = [] {
        didSet {
            hovered = nil
            setAccessibilityLabel(crumbs.last?.path.path)
            refresh()
        }
    }
    var active = false { didSet { needsDisplay = true } }
    var font = Fonts.list() { didSet { refresh() } }

    private var hits: [(rect: NSRect, index: Int)] = []
    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private func refresh() {
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        refresh()
    }

    private func width(_ text: String) -> CGFloat { ceil((text as NSString).size(withAttributes: [.font: font]).width) }

    /// What is drawn, left to right: text, and the crumb it links to (nil for separators and the ellipsis).
    private func arrange() -> [(text: String, index: Int?, x: CGFloat, width: CGFloat)] {
        guard !crumbs.isEmpty else { return [] }
        let rootHasSlash = crumbs[0].title.hasSuffix("/")
        func separated(_ i: Int) -> Bool { i >= 2 || (i == 1 && !rootHasSlash) }
        let sep = width("/")
        let widths = crumbs.indices.map { Double(width(crumbs[$0].title) + (separated($0) ? sep : 0)) }
        let hidden = PathCrumbs.hiddenCount(widths: widths, separator: 0, ellipsis: Double(width("…/")), available: Double(bounds.width))
        var out: [(String, Int?, CGFloat, CGFloat)] = []
        var x: CGFloat = 0
        func put(_ text: String, _ index: Int?) {
            let w = width(text)
            out.append((text, index, x, w))
            x += w
        }
        if hidden > 0 { put("…", nil) }
        for i in hidden..<crumbs.count {
            if separated(i) || (hidden > 0 && i == hidden) { put("/", nil) }
            put(crumbs[i].title, i)
        }
        return out
    }

    override func draw(_ dirtyRect: NSRect) {
        let parts = arrange()
        let height = ceil(font.ascender - font.descender)
        let y = floor((bounds.height - height) / 2)
        hits = []
        for part in parts {
            let isLast = part.index == crumbs.count - 1
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: isLast && active ? Palette.fg0 : Palette.dim]
            if let index = part.index {
                hits.append((NSRect(x: part.x, y: 0, width: part.width, height: bounds.height), index))
                if index == hovered {
                    attributes[.foregroundColor] = Palette.link
                    attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
                }
            }
            (part.text as NSString).draw(at: NSPoint(x: part.x, y: y), withAttributes: attributes)
        }
    }

    private func crumb(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        return hits.first { $0.rect.contains(point) }?.index
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        tracking.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        for part in arrange() where part.index != nil {
            addCursorRect(NSRect(x: part.x, y: 0, width: part.width, height: bounds.height), cursor: .pointingHand)
        }
    }

    override func mouseMoved(with event: NSEvent) { hovered = crumb(at: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    override func mouseDown(with event: NSEvent) {
        guard let index = crumb(at: event) else { return }
        onNavigate?(crumbs[index])
    }
}
