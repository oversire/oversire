import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The section "From Orca" of the agent menu (OVERSIRE-1077).
@MainActor
final class AgentMenuTests: XCTestCase {
    /// The items of the menu from the section "FROM ORCA" up to its end: the separator, or the end of the menu.
    private func fromOrca(_ menu: NSMenu) -> [NSMenuItem] {
        let items = menu.items
        guard let head = items.firstIndex(where: { $0.title == "FROM ORCA" }) else { return [] }
        let rest = items[(head + 1)...]
        return Array(rest.prefix { !$0.isSeparatorItem && $0.title != "Edit agents…" })
    }

    /// The name of an item: the text before the model detail, which three spaces introduce.
    private func name(_ i: NSMenuItem) -> String { i.title.components(separatedBy: "   ").first ?? i.title }

    private func item(_ menu: NSMenu, _ title: String) -> NSMenuItem? { menu.items.first { name($0) == title } }

    func testFromOrcaListsOnlyOrcaOnlyAgents() {
        let savedCfg = PROJECTS_CFG, savedOrca = OrcaAgentBook.shared.agents()
        defer {
            PROJECTS_CFG = savedCfg
            OrcaAgentBook.shared.seed(savedOrca)
            AgentModelBook.shared.seed([:])
        }
        OrcaAgentBook.shared.seed([RuntimeAgent(id: "claude", name: "Claude Code"), RuntimeAgent(id: "opencode", name: "OpenCode"),
                                   RuntimeAgent(id: "omp", name: "Oh My Pi"), RuntimeAgent(id: "my-agent", name: "My agent")])
        AgentModelBook.shared.seed([:])
        var cfg = ProjectsConfig()
        cfg.runtime.add("my-agent", cli: "claude")
        PROJECTS_CFG = cfg

        let menu = NSMenu()
        AgentMenu.build(into: menu, picked: "orca:opencode", standard: "claude") { _ in }
        let all = menu.items.map(name)
        XCTAssertTrue(all.contains("FROM ORCA"), "\(all)")
        // Only the kinds that only Orca starts with a model: claude is an agent of OverSire with a model flag and stays out,
        // opencode has no model flag in OverSire, omp is not a CLI of OverSire. An agent that the user added with the name of a kind wins.
        XCTAssertEqual(fromOrca(menu).map(name), ["opencode (Orca)", "omp (Orca)"])
        XCTAssertNil(item(menu, "claude (Orca)"))
        XCTAssertTrue(all.contains("my-agent"), "the agent of the user is in its group of OverSire")
        XCTAssertFalse(all.contains("my-agent (Orca)"), "an agent of the user with the name of a kind does not show twice")
        XCTAssertTrue(all.contains("claude") && all.contains("opencode"), "the OverSire agents stay")
        XCTAssertEqual(all.last, "Edit agents…")
        // The pick of the section has a check mark, and the title shows the model detail.
        let picked = item(menu, "opencode (Orca)")
        XCTAssertEqual(picked?.title, "opencode (Orca)   Auto")
        XCTAssertEqual(picked?.state, .on)
        XCTAssertEqual(picked?.accessibilityLabel(), "opencode (Orca), Auto")
        XCTAssertTrue(picked?.toolTip?.hasPrefix("An agent kind of Orca.") == true)
        XCTAssertEqual(item(menu, "omp (Orca)")?.state, .off)

        // With no list from Orca, the menu has no section.
        OrcaAgentBook.shared.seed(nil)
        let plain = NSMenu()
        AgentMenu.build(into: plain, picked: nil, standard: "claude") { _ in }
        XCTAssertFalse(plain.items.map(\.title).contains("FROM ORCA"))
    }

    func testFromOrcaPicksTheOrcaName() throws {
        let savedOrca = OrcaAgentBook.shared.agents()
        defer { OrcaAgentBook.shared.seed(savedOrca); AgentModelBook.shared.seed([:]) }
        OrcaAgentBook.shared.seed([RuntimeAgent(id: "opencode", name: "OpenCode")])
        AgentModelBook.shared.seed([:])
        let menu = NSMenu()
        var picks: [String] = []
        AgentMenu.build(into: menu, picked: nil, standard: "claude") { picks.append($0) }
        let picked = try XCTUnwrap(item(menu, "opencode (Orca)"))
        // The click of the user: the action of the item goes to its target.
        // No NSApplication runs in a test: the action goes to the target of the item by hand.
        let action = try XCTUnwrap(picked.action)
        let target = try XCTUnwrap(picked.target)
        XCTAssertNotNil(target.perform(action, with: picked), "the target takes the action")
        XCTAssertEqual(picks, ["orca:opencode"], "a pick gives the name of the app, not the label")
    }
}
