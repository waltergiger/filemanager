import AppKit
import PaneCore

/// One tab: a framed chip with its title, a pin when permanent, and a close button that appears under the pointer.
/// It follows the mouse itself: released in place it is a click, moved away it becomes a drag.
private final class TabItemView: NSView, NSDraggingSource {
    private weak var bar: TabBarView?
    private let index: Int
    private let active: Bool
    private let closable: Bool
    private let close = NSButton()
    private var tracking: NSTrackingArea?
    private var hovering = false {
        didSet {
            guard hovering != oldValue else { return }
            close.alphaValue = hovering && closable ? 1 : 0
            needsDisplay = true
        }
    }

    init(title: String, index: Int, active: Bool, pinned: Bool, closable: Bool, bar: TabBarView) {
        self.index = index
        self.active = active
        self.closable = closable
        self.bar = bar
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: title)
        label.font = Fonts.ui(active ? .semibold : .regular, delta: -1)
        label.textColor = active ? Palette.fg0 : Palette.dim
        label.lineBreakMode = .byTruncatingMiddle
        var parts: [NSView] = []
        if pinned {
            let pin = NSImageView(image: NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned tab")?
                .withSymbolConfiguration(.init(pointSize: 9, weight: .regular)) ?? NSImage())
            pin.contentTintColor = active ? Palette.fg0 : Palette.dim
            parts.append(pin)
        }
        parts.append(label)
        if closable {
            close.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close tab")?.withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
            close.isBordered = false
            close.contentTintColor = Palette.dim
            close.target = self
            close.action = #selector(closePressed)
            close.toolTip = "Close tab"
            close.alphaValue = 0
            parts.append(close)
        }
        let stack = NSStackView(views: parts)
        stack.orientation = .horizontal
        stack.spacing = 5
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9), stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: closable ? -6 : -9),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 180),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(title)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        (active ? Palette.bg1 : hovering ? Palette.bg3 : Palette.bg2).setFill()
        path.fill()
        (active ? Palette.accent : Palette.line).setStroke()
        path.stroke()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        tracking.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    // An invisible close button must not swallow the click that selects the tab.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit === close && close.alphaValue > 0 ? close : self
    }

    @objc private func closePressed() { bar?.closeTab(index) }
    override func accessibilityPerformPress() -> Bool {
        bar?.selectTab(index)
        return true
    }

    override func mouseDown(with event: NSEvent) {
        guard let window, let bar else { return }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if bounds.contains(convert(next.locationInWindow, from: nil)) { bar.selectTab(index) }
                return
            }
            guard hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4 else { continue }
            let board = NSPasteboardItem()
            board.setString(String(index), forType: TabBarView.dragType)
            let item = NSDraggingItem(pasteboardWriter: board)
            let image = NSImage(size: bounds.size)
            if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
                cacheDisplay(in: bounds, to: rep)
                image.addRepresentation(rep)
            }
            item.setDraggingFrame(bounds, contents: image)
            // Held until the session is over: the drop redraws the bar, which would otherwise free this tab mid-drag.
            TabBarView.dragging = (bar, index, self)
            beginDraggingSession(with: [item], event: event, source: self)
            return
        }
    }

    // A tab means something only to Dualis; other apps are offered nothing.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .withinApplication ? .move : []
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        TabBarView.dragging = nil
    }
}

final class TabBarView: ColorView {
    static let dragType = NSPasteboard.PasteboardType("dev.dualis.tab")
    fileprivate static var dragging: (bar: TabBarView, index: Int, tab: NSView)?

    /// A tab of `source` (which may be this bar) was dropped into the gap `slot` of this bar.
    var onDropTab: ((_ source: TabBarView, _ index: Int, _ slot: Int) -> Void)?
    private let marker = ColorView(Palette.accent)
    var onSelect: ((Int) -> Void)?
    var onClose: ((Int) -> Void)?
    var onTogglePin: ((Int) -> Void)?
    var onRename: ((Int) -> Void)?
    var onNew: (() -> Void)?
    var titleForVolume: ((String) -> String?)?

    // Placed by hand, never by constraints to the bar's edges: many tabs must wrap onto further lines, not push the
    // pane wider and the other pane aside.
    private var items: [NSView] = []
    private var rows: [[Int]] = []
    private var height: NSLayoutConstraint!
    private static let inset: CGFloat = 6, spacing: CGFloat = 4, rowHeight: CGFloat = 22, rowGap: CGFloat = 4

    init() {
        super.init(Palette.bg2, bottomLine: true)
        height = heightAnchor.constraint(equalToConstant: 30)
        height.isActive = true
        marker.translatesAutoresizingMaskIntoConstraints = true
        marker.isHidden = true
        addSubview(marker)
        registerForDraggedTypes([Self.dragType])
    }

    // MARK: Drop target

    override func layout() {
        super.layout()
        let available = Double(max(bounds.width - 2 * Self.inset, 40))
        let sizes = items.map { min($0.fittingSize.width, CGFloat(available)) }
        rows = TabFlow.rows(widths: sizes.map(Double.init), available: available, spacing: Double(Self.spacing))
        let wanted = 8 + CGFloat(max(rows.count, 1)) * Self.rowHeight + CGFloat(max(rows.count - 1, 0)) * Self.rowGap
        for (line, row) in rows.enumerated() {
            var x = Self.inset
            let top = 4 + CGFloat(line) * (Self.rowHeight + Self.rowGap)
            for i in row {
                let y = isFlipped ? top : bounds.height - top - Self.rowHeight
                items[i].frame = NSRect(x: x, y: y, width: sizes[i], height: Self.rowHeight)
                x += sizes[i] + Self.spacing
            }
        }
        if height.constant != wanted { height.constant = wanted }
    }

    // MARK: Drop target

    /// Tabs only; the last item is the "+" button.
    private var tabCount: Int { max(items.count - 1, 0) }

    /// The gap the pointer is over, and whether it is the one after the last tab of a line (which is the same gap as
    /// the one before the next line's first tab, but is marked where the pointer is).
    private func slot(for info: NSDraggingInfo) -> (index: Int, afterRow: Bool) {
        let point = convert(info.draggingLocation, from: nil)
        let tabRows = rows.map { $0.filter { $0 < tabCount } }.filter { !$0.isEmpty }
        func distance(_ row: [Int]) -> CGFloat { abs(items[row[0]].frame.midY - point.y) }
        guard let row = tabRows.min(by: { distance($0) < distance($1) }) else { return (0, false) }
        if let before = row.first(where: { items[$0].frame.midX >= point.x }) { return (before, false) }
        return (row[row.count - 1] + 1, true)
    }

    private func showMarker(at slot: (index: Int, afterRow: Bool)) {
        guard tabCount > 0 else { return }
        let frame = slot.afterRow ? items[slot.index - 1].frame : items[slot.index].frame
        marker.frame = NSRect(x: slot.afterRow ? frame.maxX + 1 : frame.minX - 3, y: frame.minY + 1, width: 2, height: frame.height - 2)
        marker.isHidden = false
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard Self.dragging != nil else { return [] }
        showMarker(at: slot(for: sender))
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { marker.isHidden = true }
    override func draggingEnded(_ sender: NSDraggingInfo) { marker.isHidden = true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        marker.isHidden = true
        guard let drag = Self.dragging else { return false }
        let slot = slot(for: sender).index
        // After the session has wound down: the handler rebuilds both tab bars.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onDropTab?(drag.bar, drag.index, slot)
        }
        return true
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(_ pane: PaneSession) {
        items.forEach { $0.removeFromSuperview() }
        items = []
        for (i, tab) in pane.tabs.enumerated() {
            let name = tab.path == "/" ? (tab.volume == "local" ? "/" : titleForVolume?(tab.volume) ?? "/") : (tab.path as NSString).lastPathComponent
            let b = TabItemView(title: tab.title.map { $0 + " *" } ?? name, index: i, active: i == pane.active, pinned: tab.pinned, closable: pane.canClose(i), bar: self)
            b.toolTip = tab.hasCustomTitle ? "\(tab.path)\n* name of your own" : tab.path
            let menu = NSMenu()
            let rename = menu.addItem(withTitle: "Rename Tab…", action: #selector(rename(_:)), keyEquivalent: "")
            rename.target = self
            rename.tag = i
            let pin = menu.addItem(withTitle: tab.pinned ? "Unpin Tab" : "Pin Tab Permanently", action: #selector(togglePin(_:)), keyEquivalent: "")
            pin.target = self
            pin.tag = i
            let close = menu.addItem(withTitle: "Close Tab", action: pane.canClose(i) ? #selector(close(_:)) : nil, keyEquivalent: "")
            close.target = self
            close.tag = i
            b.menu = menu
            items.append(b)
        }
        let plus = NSButton(title: "+", target: self, action: #selector(newTab))
        plus.isBordered = false
        plus.contentTintColor = Palette.dim
        plus.setAccessibilityLabel("New tab")
        items.append(plus)
        for item in items {
            item.translatesAutoresizingMaskIntoConstraints = true
            addSubview(item, positioned: .below, relativeTo: marker)
        }
        needsLayout = true
    }

    fileprivate func selectTab(_ index: Int) { onSelect?(index) }
    fileprivate func closeTab(_ index: Int) { onClose?(index) }
    @objc private func rename(_ sender: NSMenuItem) { onRename?(sender.tag) }
    @objc private func togglePin(_ sender: NSMenuItem) { onTogglePin?(sender.tag) }
    @objc private func close(_ sender: NSMenuItem) { onClose?(sender.tag) }
    @objc private func newTab() { onNew?() }
}
