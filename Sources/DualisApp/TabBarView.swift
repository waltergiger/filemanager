import AppKit
import PaneCore

/// A tab that can be dragged. NSButton tracks the mouse itself and would never let a drag start, so the tab follows
/// the mouse here: released in place it is a click, moved away it becomes a drag.
private final class TabButton: NSButton, NSDraggingSource {
    weak var bar: TabBarView?

    override func mouseDown(with event: NSEvent) {
        guard let window, let bar else { return super.mouseDown(with: event) }
        let start = event.locationInWindow
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if bounds.contains(convert(next.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            guard hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y) > 4 else { continue }
            let board = NSPasteboardItem()
            board.setString(String(tag), forType: TabBarView.dragType)
            let item = NSDraggingItem(pasteboardWriter: board)
            let image = NSImage(size: bounds.size)
            if let rep = bitmapImageRepForCachingDisplay(in: bounds) {
                cacheDisplay(in: bounds, to: rep)
                image.addRepresentation(rep)
            }
            item.setDraggingFrame(bounds, contents: image)
            // Held until the session is over: the drop redraws the bar, which would otherwise free this button mid-drag.
            TabBarView.dragging = (bar, tag, self)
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
    fileprivate static var dragging: (bar: TabBarView, index: Int, button: NSButton)?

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
        stack.spacing = 2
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
            let b = TabButton(title: name, target: self, action: #selector(select(_:)))
            b.bar = self
            b.tag = i
            b.isBordered = false
            b.font = Fonts.ui(i == pane.active ? .semibold : .regular, delta: -1)
            b.contentTintColor = i == pane.active ? Palette.fg0 : Palette.dim
            if tab.pinned {
                b.image = NSImage(systemSymbolName: "pin.fill", accessibilityDescription: "Pinned tab")?
                    .withSymbolConfiguration(.init(pointSize: 9, weight: .regular))
                b.imagePosition = .imageLeading
            }
            b.toolTip = tab.path
            b.wantsLayer = true
            b.layer?.cornerRadius = 5
            let fill = i == pane.active ? Palette.bg1 : NSColor.clear
            NSApp.effectiveAppearance.performAsCurrentDrawingAppearance { b.layer?.backgroundColor = fill.cgColor }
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

    @objc private func select(_ sender: NSButton) { onSelect?(sender.tag) }
    @objc private func togglePin(_ sender: NSMenuItem) { onTogglePin?(sender.tag) }
    @objc private func close(_ sender: NSMenuItem) { onClose?(sender.tag) }
    @objc private func newTab() { onNew?() }
}
