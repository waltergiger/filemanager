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
    var onNew: (() -> Void)?
    var titleForVolume: ((String) -> String?)?

    private let stack = NSStackView()

    init() {
        super.init(Palette.bg2, bottomLine: true)
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 30),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -6),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        marker.translatesAutoresizingMaskIntoConstraints = true
        marker.isHidden = true
        addSubview(marker)
        registerForDraggedTypes([Self.dragType])
    }

    // MARK: Drop target

    private var tabButtons: [NSView] { Array(stack.arrangedSubviews.dropLast()) }

    private func slot(for info: NSDraggingInfo) -> Int {
        let x = stack.convert(info.draggingLocation, from: nil).x
        return tabButtons.filter { $0.frame.midX < x }.count
    }

    private func showMarker(at slot: Int) {
        let buttons = tabButtons
        guard !buttons.isEmpty else { return }
        let edge = slot < buttons.count ? buttons[slot].frame.minX - 2 : buttons[buttons.count - 1].frame.maxX + 1
        marker.frame = NSRect(x: convert(NSPoint(x: edge, y: 0), from: stack).x, y: 5, width: 2, height: bounds.height - 10)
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
        let slot = slot(for: sender)
        // After the session has wound down: the handler rebuilds both tab bars.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onDropTab?(drag.bar, drag.index, slot)
        }
        return true
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(_ pane: PaneSession) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, tab) in pane.tabs.enumerated() {
            let name = tab.path == "/" ? (tab.volume == "local" ? "/" : titleForVolume?(tab.volume) ?? "/") : (tab.path as NSString).lastPathComponent
            let b = TabItemView(title: name, index: i, active: i == pane.active, pinned: tab.pinned, closable: pane.canClose(i), bar: self)
            b.toolTip = tab.path
            let menu = NSMenu()
            let pin = menu.addItem(withTitle: tab.pinned ? "Unpin Tab" : "Pin Tab Permanently", action: #selector(togglePin(_:)), keyEquivalent: "")
            pin.target = self
            pin.tag = i
            let close = menu.addItem(withTitle: "Close Tab", action: pane.canClose(i) ? #selector(close(_:)) : nil, keyEquivalent: "")
            close.target = self
            close.tag = i
            b.menu = menu
            stack.addArrangedSubview(b)
        }
        let plus = NSButton(title: "+", target: self, action: #selector(newTab))
        plus.isBordered = false
        plus.contentTintColor = Palette.dim
        plus.setAccessibilityLabel("New tab")
        stack.addArrangedSubview(plus)
    }

    fileprivate func selectTab(_ index: Int) { onSelect?(index) }
    fileprivate func closeTab(_ index: Int) { onClose?(index) }
    @objc private func togglePin(_ sender: NSMenuItem) { onTogglePin?(sender.tag) }
    @objc private func close(_ sender: NSMenuItem) { onClose?(sender.tag) }
    @objc private func newTab() { onNew?() }
}
