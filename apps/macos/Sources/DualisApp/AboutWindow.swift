import AppKit
import SwiftUI

/// What the build script wrote into Info.plist. Started outside the bundle (`swift run`) there is no such file,
/// hence the fallbacks.
struct AppInfo {
    static let name = "Dualis"
    static let tagline = "A fast dual-pane file manager for macOS with permanent network volumes that never get in the way."

    static func value(_ key: String) -> String? {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var version: String { value("CFBundleShortVersionString") ?? "development build" }
    static var build: String? { value("CFBundleVersion") }
    static var commit: String? { value("DualisCommit") }
    static var author: String { value("DualisAuthor") ?? "—" }

    /// The date of the commit the app was built from, shown the way the user's system writes dates.
    static var date: String {
        guard let text = value("DualisBuildDate") else { return "—" }
        let parser = DateFormatter()
        parser.calendar = Calendar(identifier: .gregorian)
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: text) else { return text }
        return date.formatted(date: .long, time: .omitted)
    }

    static var versionLine: String {
        var line = version
        let extras = [build.map { "build \($0)" }, commit].compactMap { $0 }
        if !extras.isEmpty { line += " (" + extras.joined(separator: " · ") + ")" }
        return line
    }
}

struct AboutView: View {
    var body: some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high)
                .frame(width: 96, height: 96)
                .padding(.top, 28)
                .accessibilityHidden(true)
            Text(AppInfo.name)
                .font(.system(size: 26, weight: .semibold))
                .padding(.top, 10)
            Text(AppInfo.tagline)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 36)
                .padding(.top, 6)

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 9) {
                row("Version", AppInfo.versionLine)
                Divider()
                row("Date", AppInfo.date)
                Divider()
                row("Author", AppInfo.author)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(Color(nsColor: Palette.bg2), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(nsColor: Palette.line)))
            .padding(.horizontal, 28)
            .padding(.top, 20)
            .padding(.bottom, 26)
        }
        .frame(width: 400)
        .background(Color(nsColor: Palette.bg1))
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.leading)
            Text(value).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12.5))
    }
}

final class AboutWindowController: NSWindowController {
    static let shared = AboutWindowController()

    private init() {
        let window = NSWindow(contentViewController: NSHostingController(rootView: AboutView()))
        window.title = "About Dualis"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        super.init(window: window)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show() {
        if window?.isVisible != true { window?.center() }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}
