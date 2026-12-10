import Foundation
import ProviderPlugin
import Testing
import VFSCore

/// The sample plugin is built next to the test bundle.
private func builtPlugin() -> URL {
    final class Marker {}
    var dir = Bundle(for: Marker.self).bundleURL
    // The bundle is "<products>/X.xctest"; when the lookup lands inside it, walk up to the products folder.
    while dir.pathExtension != "xctest" && dir.path != "/" { dir = dir.deletingLastPathComponent() }
    return dir.deletingLastPathComponent().appendingPathComponent("dualis-plugin-memory")
}

private func install(id: String = "memory", manifestID: String? = nil, executable: String = "dualis-plugin-memory", script: String? = nil,
                     mode: Int = 0o755) throws -> (PluginRegistry, URL) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("dualis-plug-\(UUID().uuidString.prefix(8))")
    let home = root.appendingPathComponent(id)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let program = home.appendingPathComponent("dualis-plugin-memory")
    if let script {
        try Data(script.utf8).write(to: program)
    } else {
        try FileManager.default.copyItem(at: builtPlugin(), to: program)
    }
    try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: program.path)
    let manifest = PluginManifest(id: manifestID ?? id, name: "Memory", executable: executable, version: "1", description: nil)
    try JSONEncoder().encode(manifest).write(to: home.appendingPathComponent("plugin.json"))
    return (PluginRegistry(directory: root), root)
}

struct PluginHost {
    @Test func aPluginBehavesLikeAnyOtherProvider() async throws {
        let (registry, root) = try install()
        defer { try? FileManager.default.removeItem(at: root) }
        let plugin = try #require(registry.find("memory"))
        #expect(plugin.problem == nil)
        let p = PluginProvider(config: PluginConfig(plugin: plugin))
        _ = try await p.connect()

        #expect(try await p.listAll("/").map(\.name) == ["README.txt", "samples"])
        try await p.mkdir("/docs")
        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try await p.write("/docs/blob.bin", offset: 0, data: body.prefix(200_000))
        try await p.write("/docs/blob.bin", offset: 200_000, data: body.suffix(100_000))
        try await p.finishWrite("/docs/blob.bin", commit: true)
        try await p.setModified("/docs/blob.bin", to: 1_700_000_000)
        let entry = try await p.stat("/docs/blob.bin")
        #expect(entry.size == 300_000 && entry.modified == 1_700_000_000)
        #expect(try await p.read("/docs/blob.bin", offset: 199_990, length: 20) == body.subdata(in: 199_990..<200_010))
        try await p.rename("/docs/blob.bin", to: "/docs/data.bin")

        await #expect(throws: VFSError.notFound) { try await p.stat("/docs/blob.bin") }
        await #expect(throws: VFSError.io(ENOTEMPTY)) { try await p.remove("/docs") }
        await #expect(throws: VFSError.unsupported) { try await p.trash("/README.txt") }
        try await p.remove("/docs/data.bin")
        try await p.remove("/docs")
        await p.disconnect()
        await #expect(throws: VFSError.offline) { try await p.stat("/") }
    }

    @Test func aPluginThatDiesLooksOfflineAndComesBack() async throws {
        let (registry, root) = try install()
        defer { try? FileManager.default.removeItem(at: root) }
        let p = PluginProvider(config: PluginConfig(plugin: try #require(registry.find("memory"))))
        _ = try await p.connect()
        try await p.mkdir("/kept")

        let kill = Process()
        kill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        kill.arguments = ["-f", root.path]
        try kill.run()
        kill.waitUntilExit()
        try await Task.sleep(for: .milliseconds(300))

        await #expect(throws: VFSError.offline) { try await p.listAll("/") }
        _ = try await p.connect()
        #expect(try await p.listAll("/").map(\.name) == ["README.txt", "samples"])
        await p.disconnect()
    }

    @Test func aPluginThatNeverAnswersTimesOut() async throws {
        let (registry, root) = try install(script: "#!/bin/sh\nsleep 30\n")
        defer { try? FileManager.default.removeItem(at: root) }
        let p = PluginProvider(config: PluginConfig(plugin: try #require(registry.find("memory")), startTimeout: .milliseconds(400)))
        let started = ContinuousClock.now
        await #expect(throws: VFSError.timeout) { try await p.connect() }
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func unsafePluginsAreNotStarted() async throws {
        let (writable, a) = try install(mode: 0o777)
        defer { try? FileManager.default.removeItem(at: a) }
        let open = try #require(writable.find("memory"))
        #expect(open.problem?.contains("changed by other users") == true)
        await #expect(throws: VFSError.permissionDenied) { try await PluginProvider(config: PluginConfig(plugin: open)).connect() }

        let (outside, b) = try install(executable: "../../../../bin/sh")
        defer { try? FileManager.default.removeItem(at: b) }
        #expect(outside.find("memory")?.problem == "The program is outside the plugin's folder")

        let (renamed, c) = try install(manifestID: "other")
        defer { try? FileManager.default.removeItem(at: c) }
        #expect(renamed.find("memory")?.problem != nil)
        #expect(renamed.find("../memory") == nil)
        #expect(renamed.all().count == 1)
    }
}
