import XCTest
import OverSireCore
@testable import OverSireApp

/// The options of the "Artifacts go to" popup (OVERSIRE-700).
final class ArtifactsPopupModelTests: XCTestCase {
    private let btd = AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)
    private let personal = AgentAccountDef(id: "claude:personal", harness: "claude", provider: .anthropic, login: .oauth)
    private let codex = AgentAccountDef(id: "codex:work", harness: "codex", provider: .openai, login: .apiKey, secretKey: "OPENAI_API_KEY")

    func testNoSettingSelectsTheDefault() {
        let m = ArtifactsPopupModel(current: nil, accounts: [personal, codex, btd], trebi: false)
        XCTAssertEqual(m.titles, ["This Mac (default)", "Claude · BTD", "Claude · Personal"])
        XCTAssertEqual(m.targets, [nil, "claude:btd", "claude:personal"])
        XCTAssertEqual(m.selected, 0)
    }

    func testACurrentTargetSelectsItsOption() {
        let m = ArtifactsPopupModel(current: "claude:personal", accounts: [btd, personal], trebi: false)
        XCTAssertEqual(m.titles.first, "This Mac")
        XCTAssertEqual(m.selected, 2)
        XCTAssertEqual(m.targets[m.selected], "claude:personal")
        let mac = ArtifactsPopupModel(current: "mac", accounts: [btd], trebi: false)
        XCTAssertEqual(mac.titles.first, "This Mac")
        XCTAssertEqual(mac.selected, 0)
        XCTAssertEqual(ArtifactTargetText.title(mac.targets[0], accounts: []), "This Mac")
    }

    func testACurrentTargetWithNoAccountStaysInThePopup() {
        let m = ArtifactsPopupModel(current: "claude:old", accounts: [btd], trebi: false)
        XCTAssertEqual(m.titles, ["This Mac", "Claude · BTD", "Claude · Old (no account)"])
        XCTAssertEqual(m.targets.last, "claude:old")
        XCTAssertEqual(m.selected, 2)
    }

    func testTrebiShowsOnlyWhenInstalled() {
        let off = ArtifactsPopupModel(current: nil, accounts: [btd], trebi: false)
        XCTAssertFalse(off.titles.contains("Trebi"))
        let on = ArtifactsPopupModel(current: nil, accounts: [btd], trebi: true)
        XCTAssertEqual(on.titles.last, "Trebi")
        XCTAssertEqual(on.targets.last, "trebi")
        let set = ArtifactsPopupModel(current: "trebi", accounts: [], trebi: true)
        XCTAssertEqual(set.selected, 1)
    }

    func testNoTokenText() {
        let m = ArtifactsPopupModel(current: nil, accounts: [btd, personal], trebi: true)
        for t in m.titles { XCTAssertFalse(t.lowercased().contains("token"), t) }
    }

    func testTitleForATarget() {
        let m = ArtifactsPopupModel(current: nil, accounts: [btd, personal], trebi: false)
        XCTAssertEqual(m.title(for: "claude:btd"), "Claude · BTD")
        XCTAssertEqual(m.title(for: "claude:personal"), "Claude · Personal")
        XCTAssertEqual(m.title(for: "claude:gone"), "Claude · Gone (no account)")
        XCTAssertEqual(m.title(for: "mac"), "This Mac")
        XCTAssertEqual(m.title(for: "trebi"), "Trebi")
    }
}
