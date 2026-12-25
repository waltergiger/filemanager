import AppKit
import PaneCore

/// Sun · switch · moon, then eye · switch for hidden files, at the foot of the sidebar. Both write the same
/// settings as the Settings window and the View menu, so they can never disagree; with "Match System" chosen the
/// first shows what the system currently gives.
final class ThemeToggleView: NSView {
    private let toggle = NSSwitch()
    private let sun = NSImageView()
    private let moon = NSImageView()
    private let hiddenToggle = NSSwitch()
    private let eye = NSImageView()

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
        hiddenToggle.controlSize = .mini
        hiddenToggle.target = self
        hiddenToggle.action = #selector(hiddenFlipped)
        hiddenToggle.setAccessibilityLabel("Show hidden files")
        hiddenToggle.toolTip = "Show hidden files (⇧⌘.)"
        eye.toolTip = hiddenToggle.toolTip
        let stack = NSStackView(views: [sun, toggle, moon, eye, hiddenToggle])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.setCustomSpacing(16, after: moon)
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
        let shown = SettingsStore.shared.value.showHidden
        hiddenToggle.state = shown ? .on : .off
        eye.image = NSImage(systemSymbolName: shown ? "eye.fill" : "eye.slash.fill", accessibilityDescription: "Hidden files")?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
        eye.contentTintColor = shown ? Palette.accent : Palette.off
    }

    @objc private func hiddenFlipped() {
        SettingsStore.shared.value.showHidden = hiddenToggle.state == .on
    }

    @objc private func flipped() {
        SettingsStore.shared.value.theme = toggle.state == .on ? .dark : .light
    }
}
