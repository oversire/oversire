import OverSireCore
import XCTest
@testable import OverSireApp

/// Two tracked projects never share a key (OVERSIRE-680).
final class ProjectKeyConflictTests: XCTestCase {
    private final class Dir: TrackerDirectory {
        var trackerIds: [String] { ["w1", "w2"] }
        func tracker(_ id: String) -> (any Tracker)? { nil }
        func trackerError(_ id: String) -> String? { nil }
    }

    private let one = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "w1"), id: "p1", key: "MCPQ"),
                                     identifier: "MCPQ", title: "mcp-query", url: "", closed: false)
    private let two = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "bigtimer", id: "w2"), id: "b1", key: "MCPQ"),
                                     identifier: "mcpq", title: "MCPQ", url: "", closed: false)
    private let other = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "bigtimer", id: "w2"), id: "b2", key: "BT"),
                                       identifier: "BT", title: "Big-Timer", url: "", closed: false)

    private func catalog() -> ProjectCatalog {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("plane-cache-\(UUID().uuidString).json").path
        ProjectCatalogCache(workspaces: [.init(slug: "w1", projects: [one], fetchedAt: Date()),
                                         .init(slug: "w2", projects: [two, other], fetchedAt: Date())]).write(atPath: path)
        return ProjectCatalog(trackers: Dir(), path: path)
    }

    func testResolveKeepsTheFirstPickOfASharedKey() {
        var cfg = ProjectsConfig()
        cfg.picked = [two.ref.storeKey, one.ref.storeKey, other.ref.storeKey]
        XCTAssertEqual(Set(catalog().resolve(cfg).map(\.ref)), [two.ref, other.ref])
        cfg.picked = [one.ref.storeKey, two.ref.storeKey]
        XCTAssertEqual(catalog().resolve(cfg).map(\.ref), [one.ref])
    }

    func testResolvePrefersAPickOverAnAllOfProject() {
        var cfg = ProjectsConfig()
        cfg.allOf = ["w1"]
        cfg.picked = [two.ref.storeKey]
        XCTAssertEqual(catalog().resolve(cfg).map(\.ref), [two.ref])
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
