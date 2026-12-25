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

/// A hotkey that works from any app. Carbon needs no Accessibility permission.
@MainActor
final class GlobalHotKey {
    private static var registry: [UInt32: GlobalHotKey] = [:]
    private static var nextId: UInt32 = 1
    private static var handler: EventHandlerRef?

    private let id: UInt32
    private var ref: EventHotKeyRef?
    private let run: () -> Void

    /// Nil when macOS refuses the combination, for example when another app has it.
    init?(_ shortcut: KeyShortcut, _ run: @escaping () -> Void) {
        self.run = run
        id = Self.nextId
        Self.nextId += 1
        Self.installHandler()
        let key = EventHotKeyID(signature: OSType(0x4F56_5348), id: id)  // "OVSH"
        guard RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, key, GetApplicationEventTarget(), 0, &ref) == noErr else { return nil }
        Self.registry[id] = self
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.registry[id] = nil
    }

    private static func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            let id = key.id
            DispatchQueue.main.async { MainActor.assumeIsolated { GlobalHotKey.registry[id]?.run() } }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    /// The shortcuts that macOS itself uses, for example Spotlight.
    nonisolated static func systemShortcuts() -> [KeyShortcut] {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let keys = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return keys.compactMap { key in
            guard key[kHISymbolicHotKeyEnabled] as? Bool == true, let code = key[kHISymbolicHotKeyCode] as? Int,
                  let modifiers = key[kHISymbolicHotKeyModifiers] as? Int else { return nil }
            return KeyShortcut(keyCode: UInt32(code), modifiers: UInt32(modifiers))
        }
    }
}

/// The five hotkeys and the clipboard option. The store is `UserDefaults`.
@MainActor
final class Hotkeys: ObservableObject {
    /// Registers a key with macOS and gives the call that releases it. Nil when macOS refuses the key.
    typealias Register = (KeyShortcut, @escaping () -> Void) -> (() -> Void)?

    private static let key = "hotkeys"
    private static let clipboardKey = "clipboardInNewItem"
    private static let taken = "macOS uses this key already. The old key stays."

    @Published private(set) var shortcuts: [HotAction: KeyShortcut]
    /// Why a row did not take a key.
    @Published private(set) var problems: [HotAction: String] = [:]
    @Published var clipboard: Bool { didSet { defaults.set(clipboard, forKey: Self.clipboardKey) } }

    private let defaults: UserDefaults
    private let register: Register
    private let system: () -> [KeyShortcut]
    private let run: (HotAction) -> Void
    private var releases: [HotAction: () -> Void] = [:]

    /// `appConfig` is the `config.json` of the app: at the first start its changed keys come in.
    init(defaults: UserDefaults, appConfig: URL,
         register: @escaping Register = { shortcut, run in GlobalHotKey(shortcut, run).map { key in { key.unregister() } } },
         system: @escaping () -> [KeyShortcut] = GlobalHotKey.systemShortcuts, run: @escaping (HotAction) -> Void) {
        self.defaults = defaults
        self.register = register
        self.system = system
        self.run = run
        let stored = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: KeyShortcut].self, from: $0) }
        let old = stored == nil ? AppKeys(appConfig) : nil
        var keys: [HotAction: KeyShortcut] = [:]
        for action in HotAction.allCases {
            keys[action] = stored?[action.rawValue] ?? old?.shortcuts[action] ?? action.defaultShortcut
        }
        shortcuts = keys
        clipboard = defaults.object(forKey: Self.clipboardKey) as? Bool ?? old?.clipboard ?? true
        if stored == nil { save() }
        defaults.set(clipboard, forKey: Self.clipboardKey)
    }

    private func save() {
        let keys = Dictionary(uniqueKeysWithValues: shortcuts.map { ($0.key.rawValue, $0.value) })
        defaults.set(try? JSONEncoder().encode(keys), forKey: Self.key)
    }

    func start() {
        for action in HotAction.allCases where !hold(action, shortcuts[action] ?? .none) { problems[action] = Self.taken }
    }

    /// Releases all keys, so a shortcut field can take the one that is pressed.
    func suspend(_ on: Bool) {
        guard on else { return start() }
        releases.values.forEach { $0() }
        releases = [:]
    }

    /// False when macOS refuses the key.
    private func hold(_ action: HotAction, _ shortcut: KeyShortcut) -> Bool {
        releases.removeValue(forKey: action)?()
        guard shortcut.hasShortcut else { return true }
        guard let release = register(shortcut, { [unowned self] in run(action) }) else { return false }
        releases[action] = release
        return true
    }

    /// Takes a new key for a row, or `.none` to clear it. A key that is in use keeps the old one.
    func set(_ action: HotAction, _ shortcut: KeyShortcut) {
        problems[action] = nil
        if shortcut.hasShortcut {
            if let other = HotAction.allCases.first(where: { $0 != action && shortcuts[$0] == shortcut }) {
                problems[action] = "“\(other.title)” uses this key. The old key stays."
                return
            }
            if system().contains(shortcut) {
                problems[action] = Self.taken
                return
            }
        }
        guard hold(action, shortcut) else {
            _ = hold(action, shortcuts[action] ?? .none)
            problems[action] = Self.taken
            return
        }
        shortcuts[action] = shortcut
        save()
    }
}

/// The hotkeys that the app stored. No other key of its config is read.
private struct AppKeys {
    var shortcuts: [HotAction: KeyShortcut] = [:]
    var clipboard: Bool?

    private struct Key: Decodable {
        var enabled: Bool?
        var keyCode: UInt32?
        var modifiers: UInt32?
        var basketKeyCode: UInt32?
        var basketModifiers: UInt32?

        /// A function that is off becomes a cleared row.
        func shortcut(_ code: UInt32?, _ modifiers: UInt32?, or usual: KeyShortcut) -> KeyShortcut {
            enabled == false ? .none : KeyShortcut(keyCode: code ?? usual.keyCode, modifiers: modifiers ?? usual.modifiers)
        }
    }

    private struct Config: Decodable {
        struct General: Decodable { var windowKey: KeyShortcut? }
        struct Projects: Decodable { var capture: Capture? }
        struct Capture: Decodable {
            var enabled: Bool?
            var keyCode, modifiers: UInt32?
            var pasteClipboard: Bool?
            var session, snap: Key?
        }
        var general: General?
        var projects: Projects?
    }

    init?(_ url: URL) {
        guard let data = try? Data(contentsOf: url), let config = try? JSONDecoder().decode(Config.self, from: data) else { return nil }
        let capture = config.projects?.capture
        shortcuts[.open] = config.general?.windowKey
        shortcuts[.newItem] = capture.map {
            Key(enabled: $0.enabled).shortcut($0.keyCode, $0.modifiers, or: HotAction.newItem.defaultShortcut)
        }
        shortcuts[.newSession] = capture?.session.map { $0.shortcut($0.keyCode, $0.modifiers, or: HotAction.newSession.defaultShortcut) }
        shortcuts[.snap] = capture?.snap.map { $0.shortcut($0.keyCode, $0.modifiers, or: HotAction.snap.defaultShortcut) }
        shortcuts[.basket] = capture?.snap.map { $0.shortcut($0.basketKeyCode, $0.basketModifiers, or: HotAction.basket.defaultShortcut) }
        clipboard = capture?.pasteClipboard
    }
}

extension NSPasteboard {
    /// The text that may go into a new item. Password managers mark a secret with one of these types.
    var shareableText: String? {
        let secret = Set(["org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType"].map { PasteboardType($0) })
        let types = (types ?? []) + (pasteboardItems ?? []).flatMap(\.types)
        guard secret.isDisjoint(with: types), let text = string(forType: .string), !text.isEmpty, text.utf8.count <= 64 * 1024 else { return nil }
        return text
    }
}

/// Click, then press the new shortcut. Esc cancels. It needs ⌘, ⌃ or ⌥.
final class ShortcutField: NSButton {
    var onChange: (KeyShortcut) -> Void = { _ in }
    var onRecording: (Bool) -> Void = { _ in }
    var shortcut = KeyShortcut.none { didSet { updateTitle() } }
    private var recording = false {
        didSet {
            if recording != oldValue { onRecording(recording) }
            updateTitle()
        }
    }

    init() {
        super.init(frame: .zero)
        bezelStyle = .rounded
        font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        target = self
        action = #selector(record)
        toolTip = "Click, then press the new shortcut"
        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateTitle() { title = recording ? "Press keys…" : shortcut.label }

    override var acceptsFirstResponder: Bool { true }

    @objc private func record() {
        recording = true
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        recording = false
        return super.resignFirstResponder()
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard recording else { return super.performKeyEquivalent(with: event) }
        keyDown(with: event)
        return true
    }

    override func keyDown(with event: NSEvent) {
        guard recording else { return super.keyDown(with: event) }
        if event.keyCode == 53 { recording = false; return }
        let flags = event.modifierFlags
        guard !flags.intersection([.command, .control, .option]).isEmpty else { return NSSound.beep() }
        var modifiers: UInt32 = 0
        for (flag, bit) in [(NSEvent.ModifierFlags.control, controlKey), (.option, optionKey), (.shift, shiftKey), (.command, cmdKey)]
        where flags.contains(flag) {
            modifiers |= UInt32(bit)
        }
        recording = false
        onChange(KeyShortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers))
    }
}
