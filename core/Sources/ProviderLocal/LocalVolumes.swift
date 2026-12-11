import Foundation

public struct LocalPlace: Sendable, Hashable {
    public enum Group: Sendable { case favorite, volume }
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
        return out
    }
    #endif
}
