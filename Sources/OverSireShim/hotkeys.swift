import AppKit
import Carbon

// The global hotkeys and the pages that they open.

enum HotAction: String, CaseIterable, Sendable {
    case open, newItem, newSession, snap, basket

    var title: String {
        switch self {
        case .open: "Open OverSire"
        case .newItem: "New item"
        case .newSession: "New session"
        case .snap: "Take a snap"
        case .basket: "Show snap basket"
        }
    }

    /// The defaults of the app.
    var defaultShortcut: KeyShortcut {
        switch self {
        case .open: KeyShortcut(keyCode: 8, modifiers: 0x1800)  // ⌃⌥C
        case .newItem: KeyShortcut(keyCode: 45, modifiers: 0x1800)  // ⌃⌥N
        case .newSession: KeyShortcut(keyCode: 45, modifiers: 0x1900)  // ⌃⌥⌘N
        case .snap: KeyShortcut(keyCode: 1, modifiers: 0x1900)  // ⌃⌥⌘S
        case .basket: KeyShortcut(keyCode: 11, modifiers: 0x1900)  // ⌃⌥⌘B
        }
    }
}

/// A key code and its Carbon modifier flags. No modifier is a cleared row.
struct KeyShortcut: Codable, Equatable, Sendable {
    var keyCode: UInt32
    var modifiers: UInt32

    static let none = KeyShortcut(keyCode: 0, modifiers: 0)

    private static let keyNames: [UInt32: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V", 11: "B", 12: "Q",
        13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2", 20: "3", 21: "4", 22: "6", 23: "5",
        24: "=", 25: "9", 26: "7", 27: "-", 28: "8", 29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I",
        35: "P", 37: "L", 38: "J", 39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M",
        47: ".", 50: "`", 36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9",
        109: "F10", 103: "F11", 111: "F12", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]

    var hasShortcut: Bool { modifiers != 0 }

    /// "⌃⌥N". The order of the modifiers follows the macOS menus.
    var label: String {
        guard hasShortcut else { return "None" }
        var text = ""
        for (bit, sign) in [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")] where modifiers & UInt32(bit) != 0 {
            text += sign
        }
        return text + (Self.keyNames[keyCode] ?? "Key \(keyCode)")
    }

    /// The key that a menu shows on the right. A key with no single letter shows none.
    var menuKey: String {
        guard hasShortcut, let name = Self.keyNames[keyCode] else { return "" }
        return name == "Space" ? " " : name.count == 1 && name.allSatisfy(\.isASCII) ? name.lowercased() : ""
    }

    var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }
}
