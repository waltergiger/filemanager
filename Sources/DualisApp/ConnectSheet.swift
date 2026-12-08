import AppKit
import ServiceAPI
import SwiftUI

struct ConnectView: View {
    let service: DualisService
    let onDone: (VolumeRecord?) -> Void

    @State private var url = ""
    @State private var record = VolumeRecord(keyPath: "~/.ssh/id_ed25519")
    @State private var portText = "22"
    @State private var secret = ""
    @State private var result: (text: String, ok: Bool)?
    @State private var testing = false

    private var canConnect: Bool { record.proto.isAvailable && !record.host.isEmpty && !record.user.isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Connect to server").font(.headline)
                Spacer()
                Text("Paste a URL to fill everything at once").font(.caption).foregroundStyle(.secondary)
            }
            TextField("sftp://user@host:22/path", text: $url)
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
                    portText = String(parsed.port)
                }

            Picker("Protocol", selection: $record.proto) {
                ForEach(VolumeRecord.Proto.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: record.proto) { _, proto in
                record.port = proto.defaultPort
                portText = String(proto.defaultPort)
            }
            if !record.proto.isAvailable {
                Text("\(record.proto.rawValue.uppercased()) arrives in the next milestone. SFTP works today.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Host")
                    TextField("server.example.net", text: $record.host)
                    Text("Port")
                    TextField("22", text: $portText).frame(width: 64)
                        .onChange(of: portText) { _, text in record.port = Int(text) ?? record.proto.defaultPort }
                }
                GridRow {
                    Text("User")
                    TextField("user", text: $record.user)
                    Text("Path")
                    TextField("/", text: $record.path).frame(width: 160)
                }
                GridRow {
                    Text("Sign in")
                    Picker("", selection: $record.auth) {
                        Text("SSH key file").tag(VolumeRecord.Auth.keyFile)
                        Text("Password").tag(VolumeRecord.Auth.password)
                    }
                    .labelsHidden()
                    Text("Name")
                    TextField("shown in sidebar", text: $record.name).frame(width: 160)
                }
                if record.auth == .keyFile {
                    GridRow {
                        Text("Key file")
                        TextField("~/.ssh/id_ed25519", text: Binding(get: { record.keyPath ?? "" }, set: { record.keyPath = $0 }))
                            .gridCellColumns(3)
                    }
                }
                GridRow {
                    Text(record.auth == .keyFile ? "Passphrase" : "Password")
                    SecureField(record.auth == .keyFile ? "only if the key has one" : "", text: $secret).gridCellColumns(3)
                }
            }
            .textFieldStyle(.roundedBorder)

            Text("Stays in the sidebar permanently and reconnects on every launch. If the server is unreachable it is only shown pale. The secret is stored in the macOS Keychain, never in a file.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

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

    private func normalized() -> VolumeRecord {
        var r = record
        r.host = r.host.trimmingCharacters(in: .whitespaces)
        r.user = r.user.trimmingCharacters(in: .whitespaces)
        if r.path.isEmpty { r.path = "/" }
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
            case .online: result = ("Reachable · host key \(fingerprint ?? "n/a")", true)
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
            onDone(r)
        }
    }
}

enum ConnectSheet {
    static func present(on window: NSWindow, service: DualisService, onConnected: @escaping (VolumeRecord) -> Void) {
        let sheet = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        sheet.contentViewController = NSHostingController(rootView: ConnectView(service: service) { record in
            window.endSheet(sheet)
            if let record { onConnected(record) }
        })
        window.beginSheet(sheet)
    }
}
