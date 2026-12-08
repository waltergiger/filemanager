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
