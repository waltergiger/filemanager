import Foundation

/// One rule for every place a name is typed (new folder, rename), whichever volume it ends up on.
public enum FileNames {
    public static func problem(_ name: String) -> String? {
        if name.isEmpty { return "Type a name." }
        // A slash would address a different folder than the one shown; renaming and creating never leave the folder.
        if name.contains("/") { return "A name cannot contain “/”." }
        if name == "." || name == ".." { return "“\(name)” is not a name." }
        if name.unicodeScalars.contains(where: { $0.value == 0 }) { return "A name cannot contain a null character." }
        if name.utf8.count > 255 { return "This name is too long." }
        return nil
    }

    /// True when `name` is taken by another item. Changing only the case of the item's own name is not a clash.
    public static func clashes(_ name: String, with siblings: some Sequence<String>, renaming old: String? = nil) -> Bool {
        siblings.contains { $0.caseInsensitiveCompare(name) == .orderedSame && $0 != old }
    }
}
