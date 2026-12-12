import Foundation

/// `plugin.json` in a plugin's folder.
public struct PluginManifest: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    /// Path of the program, relative to the plugin's folder.
    public var executable: String
    public var version: String?
    public var description: String?

    public init(id: String, name: String, executable: String, version: String? = nil, description: String? = nil) {
        self.id = id
        self.name = name
        self.executable = executable
        self.version = version
        self.description = description
    }
}

public struct InstalledPlugin: Sendable, Equatable {
    public var manifest: PluginManifest
    public var directory: URL
    public var executable: URL
    /// Set when the plugin will not be started, with the reason.
    public var problem: String?
}

/// Plugins live in one folder each under `<support>/Plugins/<id>/`.
public struct PluginRegistry: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func all() -> [InstalledPlugin] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.sorted().filter { !$0.hasPrefix(".") }.compactMap { load($0) }
    }

    public func find(_ id: String) -> InstalledPlugin? {
        // The id becomes a folder name; anything that could step out of the plugins folder is not an id.
        guard Self.isValidID(id) else { return nil }
        return load(id)
    }

    static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
    }

    private func load(_ folder: String) -> InstalledPlugin? {
        let home = directory.appendingPathComponent(folder)
        guard let data = try? Data(contentsOf: home.appendingPathComponent("plugin.json")),
              let manifest = try? JSONDecoder().decode(PluginManifest.self, from: data) else { return nil }
        let program = home.appendingPathComponent(manifest.executable).standardizedFileURL.resolvingSymlinksInPath()
        var plugin = InstalledPlugin(manifest: manifest, directory: home, executable: program, problem: nil)
        plugin.problem = Self.check(plugin, folder: folder)
        return plugin
    }

    /// A plugin runs with the user's full rights, so the host at least makes sure it starts the program the user
    /// installed: inside the plugin's own folder, owned by the user, and not replaceable by other accounts.
    private static func check(_ plugin: InstalledPlugin, folder: String) -> String? {
        guard plugin.manifest.id == folder, isValidID(folder) else { return "The id in plugin.json does not match the folder name" }
        #if os(Windows)
        let home = plugin.directory.resolvingSymlinksInPath().path
        // Names differ only by case here, so the folder test must not be case-sensitive.
        guard plugin.executable.path.lowercased().hasPrefix(home.lowercased() + "/") else { return "The program is outside the plugin's folder" }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: plugin.executable.path, isDirectory: &isFolder), !isFolder.boolValue else { return "The program is missing" }
        for path in [home, plugin.executable.path] {
            if let problem = WindowsAccess.problem(path) { return problem }
        }
        return nil
        #else
        let home = plugin.directory.resolvingSymlinksInPath().path
        guard plugin.executable.path.hasPrefix(home + "/") else { return "The program is outside the plugin's folder" }
        for path in [home, plugin.executable.path] {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let owner = (attributes[.ownerAccountID] as? NSNumber)?.uint32Value,
                  let mode = (attributes[.posixPermissions] as? NSNumber)?.intValue else { return "The program is missing" }
            if owner != getuid() { return "\((path as NSString).lastPathComponent) belongs to another user" }
            if mode & 0o022 != 0 { return "\((path as NSString).lastPathComponent) can be changed by other users" }
        }
        guard FileManager.default.isExecutableFile(atPath: plugin.executable.path) else { return "The program is not executable" }
        return nil
        #endif
    }
}
