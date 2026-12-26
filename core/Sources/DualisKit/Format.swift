import Foundation

public enum Format {
    public static func size(_ bytes: Int64) -> String {
        if bytes < 1024 { return String(bytes) }
        let units = ["K", "M", "G", "T", "P"]
        var value = Double(bytes) / 1024
        var unit = 0
        while value >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return String(format: "%.1f %@", value, units[unit])
    }

    /// Transfer speed with the unit spelled out, the way people read it: "850 KB/s", "84.2 MB/s".
    public static func rate(_ bytesPerSecond: Double) -> String {
        let b = max(0, bytesPerSecond)
        if b < 1024 { return "\(Int(b)) B/s" }
        if b < 1024 * 1024 { return "\(Int((b / 1024).rounded())) KB/s" }
        if b < 1024 * 1024 * 1024 { return String(format: "%.1f MB/s", b / 1024 / 1024) }
        return String(format: "%.2f GB/s", b / 1024 / 1024 / 1024)
    }

    /// Remaining time, coarse on purpose: an estimate that shows seconds ticking up and down reads as broken.
    public static func timeLeft(_ seconds: Double) -> String {
        let s = Int(seconds.rounded(.up))
        if s < 60 { return "\(max(1, s)) s left" }
        if s < 3600 { return "\(s / 60):\(String(format: "%02d", s % 60)) min left" }
        return "\(s / 3600) h \(s % 3600 / 60) min left"
    }

    public static func permissions(mode: UInt16, isDirectory: Bool, isLink: Bool) -> String {
        var out = isLink ? "l" : isDirectory ? "d" : "-"
        let flags: [(UInt16, Character)] = [
            (0o400, "r"), (0o200, "w"), (0o100, "x"),
            (0o040, "r"), (0o020, "w"), (0o010, "x"),
            (0o004, "r"), (0o002, "w"), (0o001, "x"),
        ]
        for (bit, ch) in flags { out.append(mode & bit != 0 ? ch : "-") }
        return out
    }
}
