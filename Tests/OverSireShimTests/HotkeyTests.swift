import AppKit
import XCTest

@testable import OverSireShim

@MainActor
final class HotkeyTests: XCTestCase {
    /// The keys that the fake macOS holds. `refused` is a key that another app has.
    private final class Keys {
        /// By the label of the key, for example "⌃⌥C".
        var held: [String: () -> Void] = [:]
        var refused = ""
    }

    private let keys = Keys()
    private var ran: [HotAction] = []

    private func hotkeys(config: String, defaults: UserDefaults? = nil, system: [KeyShortcut] = []) throws -> Hotkeys {
        let file = try scratch().appendingPathComponent("config.json")
        try Data(config.utf8).write(to: file)
        let suite = "shim-test-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let hotkeys = Hotkeys(defaults: try defaults ?? XCTUnwrap(UserDefaults(suiteName: suite)), appConfig: file, register: { [keys] key, run in
            guard keys.refused != key.label else { return nil }
            keys.held[key.label] = run
            return { keys.held[key.label] = nil }
        }, system: { system }) { [unowned self] in ran.append($0) }
        hotkeys.start()
        return hotkeys
    }

    func testImport() throws {
        let config = """
        {"general":{"windowKey":{"keyCode":7,"modifiers":256}},
         "projects":{"capture":{"enabled":false,"keyCode":45,"modifiers":6144,"pasteClipboard":false,
                     "snap":{"keyCode":2,"modifiers":6400,"basketKeyCode":3,"basketModifiers":6400}}}}
        """
        let hotkeys = try hotkeys(config: config)
        let want: [HotAction: KeyShortcut] = [
            .open: KeyShortcut(keyCode: 7, modifiers: 256),
            .newItem: .none,
            .newSession: HotAction.newSession.defaultShortcut,
            .snap: KeyShortcut(keyCode: 2, modifiers: 6400),
            .basket: KeyShortcut(keyCode: 3, modifiers: 6400),
        ]
        XCTAssertEqual(hotkeys.shortcuts, want)
        XCTAssertFalse(hotkeys.clipboard)
        XCTAssertEqual(keys.held.count, 4)
        keys.held["⌘X"]?()
        XCTAssertEqual(ran, [.open])
    }

    func testStoreWinsOverTheApp() throws {
        let suite = "shim-test-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let first = try hotkeys(config: "{}", defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
        first.set(.open, KeyShortcut(keyCode: 9, modifiers: 256))
        let next = try hotkeys(config: #"{"general":{"windowKey":{"keyCode":7,"modifiers":256}}}"#,
                               defaults: XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertEqual(next.shortcuts[.open], KeyShortcut(keyCode: 9, modifiers: 256))
        XCTAssertTrue(next.clipboard)
    }

    /// A key that is in use keeps the old one.
    func testSet() throws {
        let spotlight = KeyShortcut(keyCode: 49, modifiers: 256)
        let other = KeyShortcut(keyCode: 12, modifiers: 256)
        keys.refused = other.label
        let hotkeys = try hotkeys(config: "{}", system: [spotlight])
        let old = HotAction.open.defaultShortcut
        for (key, problem) in [(spotlight, "macOS uses this key already. The old key stays."),
                               (other, "macOS uses this key already. The old key stays."),
                               (HotAction.snap.defaultShortcut, "“Take a snap” uses this key. The old key stays.")] {
            hotkeys.set(.open, key)
            XCTAssertEqual(hotkeys.problems[.open], problem)
            XCTAssertEqual(hotkeys.shortcuts[.open], old)
            XCTAssertNotNil(keys.held[old.label], problem)
        }
        hotkeys.set(.open, .none)
        XCTAssertNil(hotkeys.problems[.open])
        XCTAssertNil(keys.held[old.label])
        hotkeys.suspend(true)
        XCTAssertEqual(keys.held.count, 0)
        hotkeys.suspend(false)
        XCTAssertEqual(keys.held.count, 4)
    }

    /// Password managers mark their text. It never leaves the Mac.
    func testClipboard() {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let cases: [(String, String?, Bool)] = [
            ("a bug", nil, true),
            ("secret", "org.nspasteboard.ConcealedType", false),
            ("secret", "org.nspasteboard.TransientType", false),
            (String(repeating: "x", count: 64 * 1024 + 1), nil, false),
        ]
        for (text, mark, shared) in cases {
            pasteboard.clearContents()
            pasteboard.setString(text, forType: .string)
            if let mark {
                pasteboard.addTypes([.init(mark)], owner: nil)
                pasteboard.setData(Data(), forType: .init(mark))
            }
            XCTAssertEqual(pasteboard.shareableText, shared ? text : nil, mark ?? "\(text.count) characters")
        }
    }
}
