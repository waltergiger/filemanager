import DualisKit
import Foundation

public struct RenameRule: Sendable, Equatable {
    public enum Casing: String, Sendable, CaseIterable { case unchanged, lower, upper, title }

    /// Placeholders: [N] name, [N2-5] characters 2–5 of the name, [E] extension, [C] counter,
    /// [Y] [M] [D] [h] [m] [s] from the file's modification time. Anything else is taken literally.
    public var nameMask = "[N]"
    public var extMask = "[E]"
    public var search = ""
    public var replace = ""
    public var useRegex = false
    public var caseSensitive = true
    public var casing = Casing.unchanged
    public var counterStart = 1
    public var counterStep = 1
    public var counterDigits = 1

    public init() {}
}

public struct RenameProposal: Sendable, Equatable, Identifiable {
    public var oldName: String
    public var newName: String
    /// Why this rename cannot be carried out; nil when it is fine.
    public var problem: String?

    public init(oldName: String, newName: String, problem: String? = nil) {
        self.oldName = oldName
        self.newName = newName
        self.problem = problem
    }

    public var id: String { oldName }
    public var changes: Bool { oldName != newName }
}

public enum MultiRename {
    /// Pure: turns names into proposed names. `siblings` are all names in the folder, used to spot collisions.
    public static func plan(_ entries: [Entry], rule: RenameRule, siblings: Set<String>, timeZone: TimeZone = .current) -> [RenameProposal] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let regex = rule.useRegex && !rule.search.isEmpty
            ? try? NSRegularExpression(pattern: rule.search, options: rule.caseSensitive ? [] : [.caseInsensitive]) : nil
        var counter = rule.counterStart
        var out: [RenameProposal] = []
        for entry in entries {
            let stem = entry.stem, ext = entry.ext
            let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date(timeIntervalSince1970: entry.modified))
            func expand(_ mask: String) -> String {
                var result = ""
                var rest = Substring(mask)
                while let open = rest.firstIndex(of: "[") {
                    result += rest[..<open]
                    guard let close = rest[open...].firstIndex(of: "]") else { break }
                    let token = String(rest[rest.index(after: open)..<close])
                    result += value(token) ?? "[\(token)]"
                    rest = rest[rest.index(after: close)...]
                }
                return result + rest
            }
            func two(_ n: Int?) -> String { String(format: "%02d", n ?? 0) }
            func value(_ token: String) -> String? {
                switch token {
                case "N": return stem
                case "E": return ext
                case "C":
                    let text = String(counter)
                    return String(repeating: "0", count: max(0, rule.counterDigits - text.count)) + text
                case "Y": return String(format: "%04d", parts.year ?? 0)
                case "M": return two(parts.month)
                case "D": return two(parts.day)
                case "h": return two(parts.hour)
                case "m": return two(parts.minute)
                case "s": return two(parts.second)
                default:
                    guard token.hasPrefix("N") else { return nil }
                    let range = token.dropFirst().split(separator: "-", omittingEmptySubsequences: false)
                    guard let from = range.first.flatMap({ Int($0) }), from >= 1 else { return nil }
                    let to = range.count > 1 ? (Int(range[1]) ?? stem.count) : from
                    guard range.count <= 2, to >= from else { return nil }
                    return String(stem.dropFirst(from - 1).prefix(to - from + 1))
                }
            }

            var name = expand(rule.nameMask)
            let newExt = entry.isDirectory ? "" : expand(rule.extMask)
            if !newExt.isEmpty { name += "." + newExt }
            if !rule.search.isEmpty {
                if rule.useRegex {
                    if let regex {
                        name = regex.stringByReplacingMatches(in: name, range: NSRange(name.startIndex..., in: name), withTemplate: rule.replace)
                    }
                } else {
                    name = name.replacingOccurrences(of: rule.search, with: rule.replace, options: rule.caseSensitive ? [] : [.caseInsensitive])
                }
            }
            switch rule.casing {
            case .unchanged: break
            case .lower: name = name.lowercased()
            case .upper: name = name.uppercased()
            case .title: name = name.capitalized
            }
            out.append(RenameProposal(oldName: entry.name, newName: name))
            counter += rule.counterStep
        }

        if rule.useRegex, !rule.search.isEmpty, regex == nil {
            return out.map { RenameProposal(oldName: $0.oldName, newName: $0.oldName, problem: "The search pattern is not a valid regular expression") }
        }
        // Names that stay behind after the batch: everything not being renamed, plus items whose name does not change.
        let leaving = Set(out.filter(\.changes).map(\.oldName))
        let staying = siblings.subtracting(leaving)
        var seen: [String: Int] = [:]
        for p in out { seen[p.newName, default: 0] += 1 }
        for i in out.indices where out[i].changes {
            let name = out[i].newName
            if name.isEmpty || name == "." || name == ".." {
                out[i].problem = "Not a valid name"
            } else if name.contains("/") || name.unicodeScalars.contains(where: { $0.value == 0 }) {
                // A slash would move the file into another folder instead of renaming it.
                out[i].problem = "A name cannot contain “/”"
            } else if seen[name, default: 0] > 1 {
                out[i].problem = "Several files would get this name"
            } else if staying.contains(name) {
                out[i].problem = "A file with this name already exists"
            }
        }
        return out
    }
}
