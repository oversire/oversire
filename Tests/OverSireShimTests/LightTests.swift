import XCTest

@testable import OverSireShim

/// The fixtures of the wire contract.
func fixture<T: Decodable>(_ type: T.Type, _ path: String) throws -> T {
    let tests = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    return try JSONDecoder.wire.decode(T.self, from: Data(contentsOf: tests.appendingPathComponent("fixtures/\(path)")))
}

final class LightTests: XCTestCase {
    private let home = Home(machine: "mbp", api: HomeLink.local, token: nil, pages: HomeLink.local)

    func testLooks() throws {
        let failed = try fixture(StatusLight.self, "status-light/failed.json")
        func light(_ state: String, _ badge: String, pulse: Bool = false) -> StatusLight {
            var light = failed
            (light.state, light.badge, light.pulse, light.label) = (state, badge, pulse, state)
            return light
        }
        let cases: [(HomeState, StatusLight?, Bool, String?, String, Bool)] = [
            (.live(home), light("none", "none"), false, nil, "none", false),
            (.live(home), light("running", "hourglass", pulse: true), false, "hourglass.circle.fill", "running", true),
            (.live(home), light("running", "hourglass", pulse: true), true, "hourglass.circle.fill", "running", false),
            (.live(home), failed, false, "xmark.circle.fill", "Run failed · 1 question", false),
            (.live(home), light("passing", "check"), false, "checkmark.circle.fill", "passing", false),
            // A light of before the loss does not show.
            (.offline("mbp"), failed, false, "questionmark.circle.fill", "no connection to mbp", false),
            (.connecting("mbp"), failed, false, "questionmark.circle.fill", "no connection to mbp", false),
            (.unpaired, failed, false, "exclamationmark.circle.fill", "not paired", false),
            (.refused("not for this device"), nil, false, "exclamationmark.circle.fill", "not for this device", false),
            (.old("mbp"), nil, false, "exclamationmark.circle.fill", "update oversire on mbp", false),
        ]
        for (state, light, reduceMotion, badge, label, pulse) in cases {
            let look = LightLook.of(state, light, reduceMotion: reduceMotion)
            XCTAssertEqual(look.badge, badge, "\(state)")
            XCTAssertEqual(look.label, label, "\(state)")
            XCTAssertEqual(look.pulse, pulse, "\(state)")
            XCTAssertEqual(look.dot, state.home != nil && light?.dot == true, "\(state)")
        }
    }

    @MainActor func testMenu() {
        let look = LightLook(color: .systemGray, badge: nil, label: "no runs", shots: 2)
        let menu = StatusMenu.menu(MenuInfo(look: look, home: "mbp", shortcuts: [.open: HotAction.open.defaultShortcut]),
                                   target: nil, action: nil)
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["No runs", "Open OverSire", "New item", "New session", "Take a snap", "Show snap basket (2)",
                        "Home: mbp", "Hotkeys…", "Open at login", "Open pages in OverSire",
                        "Check for updates", "About OverSire", "Quit OverSire"])
        XCTAssertEqual(menu.items.first { $0.title == "Open OverSire" }?.keyEquivalent, "c")
        XCTAssertTrue(StatusMenu.menu(MenuInfo(look: look, home: nil), target: nil, action: nil).items.contains { $0.title == "Pair with home…" })
        for on in [true, false] {
            let menu = StatusMenu.menu(MenuInfo(look: look, webPages: on), target: nil, action: nil)
            XCTAssertEqual(menu.item(withTitle: "Open pages in OverSire")?.state, on ? .on : .off)
        }
    }

    @MainActor func testMainMenu() {
        let items = StatusMenu.main(target: nil, action: nil).items.flatMap { $0.submenu?.items ?? [] }.filter { !$0.keyEquivalent.isEmpty }
        func command(_ mask: NSEvent.ModifierFlags) -> MenuCommand? {
            items.first { $0.keyEquivalent == "q" && $0.keyEquivalentModifierMask == mask }?.representedObject as? MenuCommand
        }
        XCTAssertEqual(command(.command), .closeWindows)
        XCTAssertEqual(command([.command, .option]), .quit)
        let keys = items.map { "\($0.keyEquivalentModifierMask.rawValue) \($0.keyEquivalent)" }
        XCTAssertEqual(Set(keys).count, keys.count, "\(keys)")
    }
}
