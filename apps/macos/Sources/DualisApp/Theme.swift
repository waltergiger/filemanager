import AppKit
import PaneCore

enum Palette {
    private static func dyn(_ dark: UInt32, _ light: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            hex(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        }
    }

    private static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xff) / 255, green: CGFloat((v >> 8) & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }

    static let bg0 = dyn(0x0d0f12, 0xffffff)
    static let bg1 = dyn(0x121418, 0xfbfcfd)
    static let bg2 = dyn(0x16191d, 0xeef1f4)
    static let bg3 = dyn(0x1c2025, 0xffffff)
    static let line = dyn(0x262b31, 0xd5dae0)
    static let fg0 = dyn(0xf0f3f6, 0x0f1419)
    static let fg1 = dyn(0xd7dce2, 0x24292f)
    static let fg2 = dyn(0xc3cad3, 0x39424c)
    static let dim = dyn(0x8b939e, 0x4b545e)
    static let off = dyn(0x7d8590, 0x6e7781)
    static let accent = dyn(0x4c9aff, 0x0969da)
    static let link = dyn(0x6cb0ff, 0x0a58c2)
    static let cursor = dyn(0x1d3a66, 0xd6e6fb)
    static let mark = dyn(0xffa657, 0xb3470a)
    static let ok = dyn(0x3fb950, 0x1a7f37)
}

enum Fonts {
    static func ui(_ weight: NSFont.Weight = .regular, delta: CGFloat = 0) -> NSFont {
        .systemFont(ofSize: CGFloat(SettingsStore.shared.value.uiFontSize) + delta, weight: weight)
    }

    static func list(bold: Bool = false) -> NSFont {
        let s = SettingsStore.shared.value
        let size = CGFloat(s.listFontSize)
        let base = NSFont(name: s.listFontName, size: size) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
        return bold ? NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask) : base
    }

    static let monoCandidates = ["SF Mono", "Menlo", "Monaco", "JetBrains Mono", "Fira Code", "Source Code Pro", "IBM Plex Mono", "Courier New"]

    static var available: [String] {
        monoCandidates.filter { $0 == "SF Mono" || NSFont(name: $0, size: 12) != nil }
    }
}

/// Layer-backed fill that re-resolves its dynamic colour whenever the appearance flips.
class ColorView: NSView {
    var color: NSColor { didSet { needsDisplay = true } }
    var bottomLine = false

    init(_ color: NSColor, bottomLine: Bool = false) {
        self.color = color
        self.bottomLine = bottomLine
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = color.cgColor
        if bottomLine {
            layer?.borderWidth = 0
            if lineLayer == nil {
                let l = CALayer()
                layer?.addSublayer(l)
                lineLayer = l
            }
            lineLayer?.backgroundColor = Palette.line.cgColor
            lineLayer?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
        }
    }

    private var lineLayer: CALayer?

    override func layout() {
        super.layout()
        lineLayer?.frame = CGRect(x: 0, y: 0, width: bounds.width, height: 1)
    }
}

func label(_ text: String = "", font: NSFont, color: NSColor) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = font
    l.textColor = color
    l.lineBreakMode = .byTruncatingMiddle
    l.translatesAutoresizingMaskIntoConstraints = false
    return l
}

final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()
    static let changed = Notification.Name("DualisSettingsChanged")

    /// `DUALIS_HOME` points a second copy of the app at its own files, so a build can be tried beside the one in use.
    static var supportDir: URL {
        if let home = ProcessInfo.processInfo.environment["DUALIS_HOME"], !home.isEmpty { return URL(fileURLWithPath: home) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Dualis")
    }

    private let store = Store<AppSettings>(url: SettingsStore.supportDir.appendingPathComponent("settings.json"))

    @Published var value: AppSettings {
        didSet {
            guard value != oldValue else { return }
            try? store.save(value)
            NotificationCenter.default.post(name: SettingsStore.changed, object: nil)
        }
    }

    private init() {
        value = store.load() ?? AppSettings()
    }
}

/// A divider that can be dragged sideways. Double-click puts it back.
final class SplitHandle: ColorView {
    var onBegin: () -> Void = {}
    /// Distance from where the drag began; positive is to the right.
    var onDrag: (CGFloat) -> Void = { _ in }
    var onDone: () -> Void = {}
    var onReset: () -> Void = {}

    init(_ color: NSColor, line: Bool = false) {
        super.init(color)
        setAccessibilityRole(.splitter)
        guard line else { return }
        let rule = ColorView(Palette.line)
        addSubview(rule)
        NSLayoutConstraint.activate([rule.widthAnchor.constraint(equalToConstant: 1), rule.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     rule.topAnchor.constraint(equalTo: topAnchor), rule.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .resizeLeftRight) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        if event.clickCount == 2 {
            onReset()
            return onDone()
        }
        let start = event.locationInWindow.x
        onBegin()
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp { break }
            onDrag(next.locationInWindow.x - start)
        }
        onDone()
    }
}
