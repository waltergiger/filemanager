import Foundation

public struct LocalPlace: Sendable, Hashable {
    public enum Group: Sendable { case favorite, volume, cloud }
    public var name: String
    public var path: String
    public var group: Group
}

public enum LocalVolumes {
    #if os(Windows)
    public static func places() -> [LocalPlace] {
        let home = WinPath.vfs(fromNative: FileManager.default.homeDirectoryForCurrentUser.path)
        var out = [LocalPlace(name: "Home", path: home, group: .favorite)]
        for name in ["Desktop", "Documents", "Downloads"] where WinPath.attributes(home + "/" + name) != nil {
            out.append(LocalPlace(name: name, path: home + "/" + name, group: .favorite))
        }
        for drive in WinPath.drives() {
            let label = WinPath.volumeLabel(drive)
            out.append(LocalPlace(name: label.isEmpty ? drive : "\(label) (\(drive))", path: "/" + drive, group: .volume))
        }
        return out + cloudPlaces(home: home, environment: ProcessInfo.processInfo.environment)
    }

    /// Cloud services that keep a synchronised folder on this PC. OneDrive says where its folders are in the
    /// environment; Dropbox, iCloud Drive and an older Google Drive sit in the user's folder under fixed names.
    /// Google Drive for desktop is a drive letter and is already among the drives.
    static func cloudPlaces(home: String, environment: [String: String]) -> [LocalPlace] {
        var out: [LocalPlace] = []
        func add(_ name: String, _ path: String) {
            guard !out.contains(where: { $0.path.lowercased() == path.lowercased() }), WinPath.attributes(path) != nil else { return }
            out.append(LocalPlace(name: name, path: path, group: .cloud))
        }
        add("iCloud Drive", home + "/iCloudDrive")
        add("Dropbox", home + "/Dropbox")
        add("Google Drive", home + "/Google Drive")
        // A work account's folder is called "OneDrive - Company"; the folder's own name tells them apart.
        for key in ["OneDriveConsumer", "OneDriveCommercial", "OneDrive"] {
            guard let native = environment[key], !native.isEmpty else { continue }
            var path = WinPath.vfs(fromNative: native)
            while path.count > 1, path.hasSuffix("/") { path.removeLast() }
            add(path.split(separator: "/").last.map(String.init) ?? "OneDrive", path)
        }
        return out
    }
    #else
    public static func places() -> [LocalPlace] {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var out = [LocalPlace(name: "Home", path: home, group: .favorite)]
        for name in ["Desktop", "Documents", "Downloads"] where fm.fileExists(atPath: home + "/" + name) {
            out.append(LocalPlace(name: name, path: home + "/" + name, group: .favorite))
        }
        let keys: [URLResourceKey] = [.volumeNameKey]
        for url in fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? [] {
            let name = (try? url.resourceValues(forKeys: Set(keys)).volumeName) ?? url.lastPathComponent
            out.append(LocalPlace(name: name, path: url.path, group: .volume))
        }
        return out + cloudPlaces(home: home)
    }

    /// Cloud services that keep a synchronised folder on this Mac: iCloud Drive and whatever sits in
    /// ~/Library/CloudStorage (OneDrive, Dropbox, Google Drive, Box, …). Files are read through that folder;
    /// the service's own app fetches what is not downloaded yet.
    static func cloudPlaces(home: String) -> [LocalPlace] {
        let fm = FileManager.default
        var out: [LocalPlace] = []
        let iCloud = home + "/Library/Mobile Documents/com~apple~CloudDocs"
        if fm.fileExists(atPath: iCloud) { out.append(LocalPlace(name: "iCloud Drive", path: iCloud, group: .cloud)) }
        let root = home + "/Library/CloudStorage"
        let folders = ((try? fm.contentsOfDirectory(atPath: root)) ?? []).filter { !$0.hasPrefix(".") }
        for folder in folders.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root + "/" + folder, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            out.append(LocalPlace(name: cloudName(folder: folder), path: root + "/" + folder, group: .cloud))
        }
        return out
    }
    #endif

    /// "OneDrive-Personal" → "OneDrive – Personal", "GoogleDrive-me@example.com" → "Google Drive – me@example.com".
    public static func cloudName(folder: String) -> String {
        let known = ["GoogleDrive": "Google Drive", "OneDrive": "OneDrive", "Dropbox": "Dropbox", "Box": "Box", "ProtonDrive": "Proton Drive"]
        let parts = folder.split(separator: "-", maxSplits: 1).map(String.init)
        guard let first = parts.first else { return folder }
        let service = known[first] ?? first
        return parts.count > 1 && !parts[1].isEmpty ? "\(service) – \(parts[1])" : service
    }
}
