import AppKit
import PaneCore

final class TabBarView: ColorView {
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
    }

    required init?(coder: NSCoder) { fatalError() }

    func render(_ pane: PaneSession) {
        stack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, tab) in pane.tabs.enumerated() {
            let name = tab.path == "/" ? (tab.volume == "local" ? "/" : titleForVolume?(tab.volume) ?? "/") : (tab.path as NSString).lastPathComponent
            let b = NSButton(title: name, target: self, action: #selector(select(_:)))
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
