import Foundation

/// One leaf of an app's menu bar, as read through Accessibility.
public struct MenuItem: Sendable, Hashable, Identifiable {
    /// Menu titles above the item, outermost first ("View", "Sidebar").
    public var path: [String]
    public var title: String
    /// Display form of the keyboard shortcut, like "⇧⌘N".
    public var shortcut: String?
    public var isEnabled: Bool
    /// Position in menu order, for stable sorting.
    public var order: Int

    public init(path: [String], title: String, shortcut: String? = nil, isEnabled: Bool = true, order: Int = 0) {
        self.path = path
        self.title = title
        self.shortcut = shortcut
        self.isEnabled = isEnabled
        self.order = order
    }

    public var id: String { fullPath }
    public var fullPath: String { (path + [title]).joined(separator: " › ") }
    public var pathText: String { path.joined(separator: " › ") }

    public func stableKey(bundleID: String) -> String { "menu:\(bundleID):\(fullPath)" }
}

/// Formats `AXMenuItemCmdChar` / `AXMenuItemCmdModifiers` into a shortcut string.
public enum MenuShortcut {
    /// `modifiers` is the AX bitmask: bit0 ⇧, bit1 ⌥, bit2 ⌃, bit3 "no ⌘" (⌘ is implied otherwise).
    public static func format(character: String?, modifiers: Int, glyph: Int? = nil, virtualKey: Int? = nil) -> String? {
        let key: String
        if let character, !character.isEmpty {
            key = keyName(character)
        } else if let virtualKey, let name = virtualKeyNames[virtualKey] {
            key = name
        } else if let glyph, let name = glyphNames[glyph] {
            key = name
        } else {
            return nil
        }
        var result = ""
        if modifiers & 4 != 0 { result += "⌃" }
        if modifiers & 2 != 0 { result += "⌥" }
        if modifiers & 1 != 0 { result += "⇧" }
        if modifiers & 8 == 0 { result += "⌘" }
        return result + key
    }

    static func keyName(_ character: String) -> String {
        guard let scalar = character.unicodeScalars.first else { return character }
        switch scalar.value {
        case 0x08: return "⌫"
        case 0x09: return "⇥"
        case 0x0D, 0x03: return "↩"
        case 0x1B: return "⎋"
        case 0x7F: return "⌦"
        case 0x20: return "Space"
        case 0xF700: return "↑"
        case 0xF701: return "↓"
        case 0xF702: return "←"
        case 0xF703: return "→"
        case 0xF704...0xF70F: return "F\(scalar.value - 0xF703)"
        case 0xF728: return "⌦"
        case 0xF729: return "↖"
        case 0xF72B: return "↘"
        case 0xF72C: return "⇞"
        case 0xF72D: return "⇟"
        default: return character.uppercased()
        }
    }

    /// `kAXMenuItemCmdVirtualKey` codes for keys that have no command character.
    static let virtualKeyNames: [Int: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋", 117: "⌦",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑", 115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
    ]

    /// `kAXMenuItemCmdGlyph` values (Carbon menu glyphs) for the common keys.
    static let glyphNames: [Int: String] = [
        0x02: "⇥", 0x04: "↩", 0x0A: "⌦", 0x0B: "↩", 0x17: "⌫", 0x1B: "⎋", 0x09: "Space",
        0x64: "←", 0x65: "→", 0x68: "↑", 0x6A: "↓",
        0x6F: "F1", 0x70: "F2", 0x71: "F3", 0x72: "F4", 0x73: "F5", 0x74: "F6", 0x75: "F7", 0x76: "F8", 0x77: "F9", 0x78: "F10", 0x79: "F11", 0x7A: "F12",
    ]
}

public enum MenuSearch {
    /// Items that match `query`, best first. Matches the title strongly and the menu path weakly;
    /// disabled items sort after enabled ones. An empty query keeps menu order.
    public static func filter(_ items: [MenuItem], query: String) -> [MenuItem] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return items.sorted { ($0.isEnabled ? 0 : 1, $0.order) < ($1.isEnabled ? 0 : 1, $1.order) }
        }
        return items
            .compactMap { item -> (MenuItem, Double)? in
                let fields = [SearchField.label(item.title), SearchField(item.pathText, kind: .path)]
                guard let match = SearchRanking.scoreFields(query: trimmed, fields: fields) else { return nil }
                return (item, match.score)
            }
            .sorted { lhs, rhs in
                if lhs.0.isEnabled != rhs.0.isEnabled { return lhs.0.isEnabled }
                if lhs.1 != rhs.1 { return lhs.1 > rhs.1 }
                return lhs.0.order < rhs.0.order
            }
            .map(\.0)
    }
}
