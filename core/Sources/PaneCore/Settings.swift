import DualisKit
import Foundation

public struct Hotkey: Codable, Equatable, Sendable {
    /// Virtual key code and Carbon modifier mask, the form RegisterEventHotKey expects.
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var display: String

    public init(keyCode: UInt32, modifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.display = display
    }

    public static let optionSpace = Hotkey(keyCode: 49, modifiers: 0x0800, display: "⌥Space")
}

public struct AppSettings: Codable, Equatable, Sendable {
    public enum Theme: String, Codable, CaseIterable, Sendable { case dark, light, system }

    public var theme: Theme = .dark
    public var uiFontSize: Double = 13
    public var listFontName: String = "SF Mono"
    public var listFontSize: Double = 12
    public var hotkey: Hotkey = .optionSpace
    public var hotkeyTogglesHide: Bool = true
    public var terminalApp: String = "Terminal"
    public var showHidden: Bool = false
    /// Whether the app answers the command line tool and other programs on its local socket.
    public var controlSocket: Bool = true

    public init() {}

    /// Row height as a multiple of the list font size.
    public var rowScale: Double = 1.9
    public static let rowScaleRange = 1.3...3.2

    public var rowHeight: Double { (listFontSize * min(max(rowScale, Self.rowScaleRange.lowerBound), Self.rowScaleRange.upperBound)).rounded() }

    // Decoding field by field keeps old settings files valid when new keys are added.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        theme = try c.decodeIfPresent(Theme.self, forKey: .theme) ?? d.theme
        uiFontSize = try c.decodeIfPresent(Double.self, forKey: .uiFontSize) ?? d.uiFontSize
        listFontName = try c.decodeIfPresent(String.self, forKey: .listFontName) ?? d.listFontName
        listFontSize = try c.decodeIfPresent(Double.self, forKey: .listFontSize) ?? d.listFontSize
        hotkey = try c.decodeIfPresent(Hotkey.self, forKey: .hotkey) ?? d.hotkey
        hotkeyTogglesHide = try c.decodeIfPresent(Bool.self, forKey: .hotkeyTogglesHide) ?? d.hotkeyTogglesHide
        terminalApp = try c.decodeIfPresent(String.self, forKey: .terminalApp) ?? d.terminalApp
        showHidden = try c.decodeIfPresent(Bool.self, forKey: .showHidden) ?? d.showHidden
        controlSocket = try c.decodeIfPresent(Bool.self, forKey: .controlSocket) ?? d.controlSocket
        rowScale = try c.decodeIfPresent(Double.self, forKey: .rowScale) ?? d.rowScale
    }
}

public struct TabSession: Codable, Equatable, Sendable {
    public var volume: String
    public var path: String
    public var pinned: Bool
    /// A label of the user's own; nil shows the folder's name.
    public var title: String?

    public init(volume: String = "local", path: String, pinned: Bool = false, title: String? = nil) {
        self.volume = volume
        self.path = path
        self.pinned = pinned
        self.title = title
    }

    public var hasCustomTitle: Bool { title != nil }

    /// Empty or blank text removes the label again.
    public mutating func setTitle(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        title = trimmed.isEmpty ? nil : trimmed
    }

    // Sessions written before network volumes existed have no volume key.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        volume = try c.decodeIfPresent(String.self, forKey: .volume) ?? "local"
        path = try c.decode(String.self, forKey: .path)
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        title = try c.decodeIfPresent(String.self, forKey: .title)
    }
}

public struct PaneSession: Codable, Equatable, Sendable {
    public var tabs: [TabSession]
    public var active: Int

    public init(tabs: [TabSession], active: Int = 0) {
        self.tabs = tabs
        self.active = active
    }

    /// Shows another folder. A pinned tab always keeps its folder, so leaving it opens a tab of its own right beside
    /// it; any other tab simply moves on. Returns whether a tab was opened.
    @discardableResult
    public mutating func navigate(toVolume volume: String, path: String) -> Bool {
        guard tabs.indices.contains(active) else { return false }
        let here = tabs[active]
        guard here.pinned, here.volume != volume || here.path != path else {
            tabs[active].volume = volume
            tabs[active].path = path
            return false
        }
        tabs.insert(TabSession(volume: volume, path: path), at: active + 1)
        active += 1
        return true
    }

    /// ⌘W must never close a pinned tab, and a pane always keeps at least one tab.
    public func canClose(_ index: Int) -> Bool {
        tabs.indices.contains(index) && !tabs[index].pinned && tabs.count > 1
    }

    public mutating func close(_ index: Int) {
        guard canClose(index) else { return }
        tabs.remove(at: index)
        if active >= tabs.count || active > index { active = max(0, active - 1) }
    }
}

public struct Session: Codable, Equatable, Sendable {
    public var panes: [PaneSession]
    public var activePane: Int

    public init(panes: [PaneSession], activePane: Int = 0) {
        self.panes = panes
        self.activePane = activePane
    }

    public static func initial(home: String) -> Session {
        Session(panes: [PaneSession(tabs: [TabSession(path: home)]), PaneSession(tabs: [TabSession(path: home)])])
    }

    /// Only pinned tabs are permanent; the active unpinned tab is kept too so the pane reopens where it was.
    public func restorable() -> Session {
        var out = self
        for i in out.panes.indices {
            let pane = out.panes[i]
            var kept: [TabSession] = []
            var newActive = 0
            for (j, tab) in pane.tabs.enumerated() where tab.pinned || j == pane.active {
                if j == pane.active { newActive = kept.count }
                kept.append(tab)
            }
            out.panes[i] = PaneSession(tabs: kept.isEmpty ? pane.tabs : kept, active: newActive)
        }
        return out
    }
}

/// What is open in the sidebar tree, kept across launches.
public struct SidebarState: Codable, Equatable, Sendable {
    public var expanded: [VFSPath] = []
    public var collapsedSections: [String] = []

    public init() {}
}

public struct Store<Value: Codable>: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public func load() -> Value? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    public func save(_ value: Value) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }
}
