import OverSireCore
import XCTest
@testable import OverSireApp

/// Two tracked projects never share a key (OVERSIRE-680).
final class ProjectKeyConflictTests: XCTestCase {
    private let one = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "w1"), id: "p1", key: "MCPQ"),
                                     identifier: "MCPQ", title: "mcp-query", url: "", closed: false)
    private let two = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "bigtimer", id: "w2"), id: "b1", key: "MCPQ"),
                                     identifier: "mcpq", title: "MCPQ", url: "", closed: false)
    private let other = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "bigtimer", id: "w2"), id: "b2", key: "BT"),
                                       identifier: "BT", title: "Big-Timer", url: "", closed: false)

    private func catalog() -> ProjectCatalog {
        let c = ProjectCatalog()
        c.mirrored = ClientCatalog(projects: [CatalogProject(summary: one, capabilities: [])], capabilities: [:], trackers: ["w1", "w2"],
                                   workspaces: [CatalogWorkspace(id: "w1", projects: [one]), CatalogWorkspace(id: "w2", projects: [two, other])])
        return c
    }

    func testToggleRefusesASharedKey() {
        let c = catalog()
        var cfg = ProjectsConfig()
        cfg.picked = [one.ref.storeKey]
        XCTAssertEqual(c.holder(of: two, in: cfg)?.ref, one.ref)
        XCTAssertNil(c.holder(of: one, in: cfg), "a project does not block itself")
        XCTAssertNil(c.holder(of: other, in: cfg))
        XCTAssertEqual(ProjectListView.toggled(cfg, key: two.ref.storeKey, on: true, catalog: c).picked, [one.ref.storeKey])
        XCTAssertEqual(ProjectListView.toggled(cfg, key: other.ref.storeKey, on: true, catalog: c).picked, [one.ref.storeKey, other.ref.storeKey])
    }

    func testRefusalNamesBothProjectsAndTheKey() {
        let text = ProjectListView.keyTaken(two, by: one)
        for part in ["MCPQ (", "has the key MCPQ", "OverSire tracks mcp-query (", "Untrack mcp-query"] {
            XCTAssertTrue(text.contains(part), "\(part) in: \(text)")
        }
    }
}
