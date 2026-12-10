import AppKit
import ServiceAPI
import PaneCore
import SwiftUI

/// The servers the connect sheet offers again, in `servers.json` next to the other settings. It holds addresses and
/// user names only, the same data as `volumes.json`; passwords never leave the Keychain. Reading and writing happen
/// off the main thread, one at a time.
actor ServerHistoryStore {
    static let shared = ServerHistoryStore()
    private let store = Store<ServerHistory>(url: SettingsStore.supportDir.appendingPathComponent("servers.json"))
    private var cached: ServerHistory?

    func load() -> ServerHistory {
        if let cached { return cached }
        let loaded = store.load() ?? ServerHistory()
        cached = loaded
        return loaded
    }

    @discardableResult
    func change(_ edit: @Sendable (inout ServerHistory) -> Void) -> ServerHistory {
        var history = load()
        edit(&history)
        cached = history
        try? store.save(history)
        return history
    }

    static func update(_ edit: @escaping @Sendable (inout ServerHistory) -> Void) async {
        await shared.change(edit)
    }
}

struct ConnectView: View {
    let service: DualisService
    let onDone: (VolumeRecord?) -> Void
    @State var history: ServerHistory
    @State private var picked: String?

    @State private var url = ""
    @State private var record = VolumeRecord(keyPath: "~/.ssh/id_ed25519")
    @State private var portText = "22"
    @State private var secret = ""
    @State private var result: (text: String, ok: Bool)?
    @State private var testing = false

    // Only SSH always needs a user; FTP may be anonymous, SMB guest, and rclone signs in with its own stored tokens.
    private var canConnect: Bool { !record.host.isEmpty && (record.proto != .sftp || !record.user.isEmpty) }
    private var isRclone: Bool { record.proto == .rclone }
    private var isPlugin: Bool { record.proto == .plugin }
    private var isNFS: Bool { record.proto == .nfs }

    private var caution: String? {
        switch record.proto {
        case .ftp: return "FTP is not encrypted: the password and every file cross the network readable. Prefer FTPS or SFTP."
        case .ftps where record.acceptUntrustedCertificate == true: return "Encrypted, but the server's identity is not checked."
        case .webdav where record.plainHTTP == true: return "Plain HTTP is not encrypted: the password and every file cross the network readable."
        case .rclone: return "Uses a remote set up with “rclone config” (S3, Google Drive, OneDrive, Dropbox, …). rclone must be installed."
        case .nfs: return "NFS has no sign-in and no encryption: the server trusts this Mac's address and the user number it sends. Use it only on a network you trust. The export must allow non-privileged ports (“insecure”; on Synology: “Allow connections from non-privileged ports”)."
        case .plugin: return "Served by a plugin from Application Support/Dualis/Plugins. A plugin is a program that runs with your rights: install only ones you trust."
        default: return nil
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Connect to server").font(.headline)
                Spacer()
                Text("Paste a URL to fill everything at once").font(.caption).foregroundStyle(.secondary)
            }
            TextField("sftp://  smb://  nfs://  ftp://  ftps://  https://  rclone://remote/path", text: $url)
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
                .onChange(of: url) { _, text in
                    guard let parsed = VolumeRecord.parse(text) else { return }
                    record.proto = parsed.proto
                    record.host = parsed.host
                    record.port = parsed.port
                    record.user = parsed.user
                    record.path = parsed.path
                    record.name = parsed.name
                    record.plainHTTP = parsed.plainHTTP
                    portText = String(parsed.port)
                }

            Picker("Protocol", selection: $record.proto) {
                ForEach(VolumeRecord.Proto.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: record.proto) { old, proto in
                // A pasted URL may carry its own port; only a port that was the old default follows the protocol.
                if record.port == old.defaultPort {
                    record.port = proto.defaultPort
                    portText = String(proto.defaultPort)
                }
                if proto != .sftp { record.auth = .password }
            }
            if let caution {
                Label(caution, systemImage: isRclone || isPlugin ? "info.circle" : "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(isRclone || isPlugin ? Color.secondary : Color.orange).fixedSize(horizontal: false, vertical: true)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text(isRclone ? "Remote" : isPlugin ? "Plugin" : "Host")
                    TextField(isRclone ? "gdrive" : isPlugin ? "plugin id, e.g. memory" : "server.example.net", text: $record.host)
                    Text("Port")
                    TextField("22", text: $portText).frame(width: 64).disabled(isRclone || isPlugin)
                        .onChange(of: portText) { _, text in record.port = Int(text) ?? record.proto.defaultPort }
                }
                GridRow {
                    Text(isNFS ? "User no." : "User")
                    TextField(record.proto == .ftp || record.proto == .ftps ? "empty = anonymous" : isNFS ? "uid:gid · empty = yours" : "user", text: $record.user).disabled(isRclone)
                    Text(record.proto == .smb ? "Share" : isNFS ? "Export" : "Path")
                    TextField(record.proto == .smb ? "/share · empty lists all" : isNFS ? "/volume1/data" : "/", text: $record.path).frame(width: 160)
                }
                GridRow {
                    Text(record.proto == .sftp ? "Sign in" : isNFS ? "Version" : "Security")
                    if record.proto == .smb {
                        Toggle("Require encryption", isOn: Binding(get: { record.requireEncryption ?? false }, set: { record.requireEncryption = $0 }))
                            .help("Refuses servers that cannot encrypt the session (SMB 3). Leave off for older NAS firmware.")
                    } else if record.proto == .ftps {
                        Toggle("Accept untrusted certificate", isOn: Binding(get: { record.acceptUntrustedCertificate ?? false }, set: { record.acceptUntrustedCertificate = $0 }))
                            .help("For a NAS with a self-signed certificate. The connection stays encrypted, but anyone could pose as the server.")
                    } else if record.proto == .webdav {
                        Toggle("Plain HTTP", isOn: Binding(get: { record.plainHTTP ?? false }, set: { on in
                            record.plainHTTP = on
                            // Follow the scheme's usual port unless the user chose a different one.
                            if record.port == (on ? 443 : 80) { record.port = on ? 80 : 443; portText = String(record.port) }
                        }))
                        .help("Off: HTTPS. A self-signed certificate is remembered on first connect and must not change afterwards.")
                    } else if isNFS {
                        Picker("", selection: Binding(get: { record.nfsVersion == 4 ? 4 : 3 }, set: { record.nfsVersion = $0 })) {
                            Text("NFS 3").tag(3)
                            Text("NFS 4").tag(4)
                        }
                        .labelsHidden().pickerStyle(.segmented)
                    } else if record.proto == .ftp || isRclone {
                        Text(isRclone ? "handled by rclone" : "none").foregroundStyle(.secondary)
                    } else {
                        Picker("", selection: $record.auth) {
                            Text("SSH key file").tag(VolumeRecord.Auth.keyFile)
                            Text("Password").tag(VolumeRecord.Auth.password)
                        }
                        .labelsHidden()
                    }
                    Text("Name")
                    TextField("shown in sidebar", text: $record.name).frame(width: 160)
                }
                if record.auth == .keyFile && record.proto == .sftp {
                    GridRow {
                        Text("Key file")
                        TextField("~/.ssh/id_ed25519", text: Binding(get: { record.keyPath ?? "" }, set: { record.keyPath = $0 }))
                            .gridCellColumns(3)
                    }
                }
                if !isRclone && !isNFS {
                GridRow {
                    Text(record.auth == .keyFile ? "Passphrase" : "Password")
                    SecureField(record.auth == .keyFile ? "only if the key has one" : "", text: $secret).gridCellColumns(3)
                }
                }
            }
            .textFieldStyle(.roundedBorder)

            Text("Stays in the sidebar permanently and reconnects on every launch. If the server is unreachable it is only shown pale. The secret is stored in the macOS Keychain, never in a file.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if !history.entries.isEmpty { savedServers }

            if let result {
                Label(result.text, systemImage: result.ok ? "checkmark.circle.fill" : "circle")
                    .font(.callout).foregroundStyle(result.ok ? Color.green : Color.secondary)
            }

            HStack {
                Button(testing ? "Testing…" : "Test connection") { test() }.disabled(!canConnect || testing)
                Spacer()
                Button("Cancel") { onDone(nil) }.keyboardShortcut(.cancelAction)
                Button("Connect") { connect() }.keyboardShortcut(.defaultAction).disabled(!canConnect)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private var savedServers: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            Text("Favourites and recent servers").font(.caption).foregroundStyle(.secondary)
            ForEach(history.favorites + history.recents) { entry in
                HStack(spacing: 8) {
                    Button { change { $0.toggleFavorite(entry.id) } } label: {
                        Image(systemName: entry.favorite ? "star.fill" : "star").foregroundStyle(entry.favorite ? Color.yellow : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .help(entry.favorite ? "Remove from favourites" : "Keep as favourite")
                    .accessibilityLabel(entry.favorite ? "Remove from favourites" : "Keep as favourite")
                    // The star and the row are two separate buttons, also for VoiceOver: choosing a server must
                    // never change its favourite mark.
                    Button { fill(entry) } label: {
                        HStack(spacing: 8) {
                            Text(entry.record.proto.rawValue.uppercased())
                                .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 5).padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.18), in: Capsule())
                            Text(entry.record.displayName + (entry.record.hasCustomName ? " *" : "")).lineLimit(1)
                            Text(entry.record.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Use \(entry.record.displayName), \(entry.record.url)")
                }
                .padding(.vertical, 3).padding(.horizontal, 6)
                .background(picked == entry.id ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .contextMenu { Button("Forget This Server") { change { $0.forget(entry.id) } } }
            }
            Text("Click one to fill the fields above. Its password is taken from the Keychain while the volume is still in the navigation; otherwise type it again.")
                .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Keeps the volume's id, so connecting again updates the existing volume instead of adding a second one.
    private func fill(_ entry: ServerHistory.Entry) {
        url = ""
        record = entry.record
        portText = String(entry.record.port)
        secret = ""
        result = nil
        picked = entry.id
    }

    private func change(_ edit: @escaping @Sendable (inout ServerHistory) -> Void) {
        Task { @MainActor in history = await ServerHistoryStore.shared.change(edit) }
    }

    private func normalized() -> VolumeRecord {
        var r = record
        r.host = r.host.trimmingCharacters(in: .whitespaces)
        r.user = r.user.trimmingCharacters(in: .whitespaces)
        if r.path.isEmpty { r.path = "/" }
        if !r.path.hasPrefix("/") { r.path = "/" + r.path }
        if r.proto != .sftp { r.auth = .password; r.keyPath = nil }
        if r.name.isEmpty { r.name = r.host }
        return r
    }

    private func test() {
        testing = true
        result = nil
        let r = normalized()
        Task { @MainActor in
            let (state, fingerprint) = await service.testVolume(r, secret: secret.isEmpty ? nil : secret)
            switch state {
            case .online: result = (fingerprint.map { "Reachable · \(record.proto == .sftp ? "host key" : "certificate") \($0)" } ?? "Reachable · signed in", true)
            case .offline(let why), .needsAuth(let why): result = (why, false)
            default: result = ("No answer", false)
            }
            testing = false
        }
    }

    private func connect() {
        let r = normalized()
        Task { @MainActor in
            await service.addVolume(r, secret: secret.isEmpty ? nil : secret)
            await ServerHistoryStore.update { $0.note(r) }
            onDone(r)
        }
    }
}

enum ConnectSheet {
    @MainActor static func present(on window: NSWindow, service: DualisService, onConnected: @escaping (VolumeRecord) -> Void) {
        Task { @MainActor in
            // Read before the sheet is built, so it opens at its final size.
            let history = await ServerHistoryStore.shared.load()
            let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
            sheet.contentViewController = NSHostingController(rootView: ConnectView(service: service, onDone: { record in
                window.endSheet(sheet)
                if let record { onConnected(record) }
            }, history: history))
            window.beginSheet(sheet, completionHandler: nil)
        }
    }
}
