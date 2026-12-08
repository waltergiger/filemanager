import AppKit
import PaneCore

/// Sun · switch · moon at the foot of the sidebar. It writes the same setting as Settings › Appearance, so the two
/// can never disagree; with "Match System" chosen it shows what the system currently gives.
final class ThemeToggleView: NSView {
    private let toggle = NSSwitch()
    private let sun = NSImageView()
    private let moon = NSImageView()

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        toggle.controlSize = .mini
        toggle.target = self
        toggle.action = #selector(flipped)
        toggle.setAccessibilityLabel("Dark mode")
        toggle.toolTip = "Switch between dark and light mode"
        for (view, symbol, label) in [(sun, "sun.max.fill", "Light"), (moon, "moon.fill", "Dark")] {
            view.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?.withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        }
        let stack = NSStackView(views: [sun, toggle, moon])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            heightAnchor.constraint(equalToConstant: 30),
        ])
        sync()
    }

    required init?(coder: NSCoder) { fatalError() }

    private var isDark: Bool {
        switch SettingsStore.shared.value.theme {
        case .dark: true
        case .light: false
        case .system: NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
    }

    func sync() {
        let dark = isDark
        toggle.state = dark ? .on : .off
        sun.contentTintColor = dark ? Palette.off : Palette.mark
        moon.contentTintColor = dark ? Palette.accent : Palette.off
    }

    @objc private func flipped() {
        SettingsStore.shared.value.theme = toggle.state == .on ? .dark : .light
    }
}
