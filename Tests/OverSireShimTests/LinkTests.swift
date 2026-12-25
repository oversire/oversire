import XCTest

@testable import OverSireShim

final class LinkTests: XCTestCase {
    private let home = Home(machine: "mbp", api: HomeLink.local, token: nil, pages: URL(string: "https://mbp.example.ts.net:7443")!)

    func testLinks() {
        let base = "https://mbp.example.ts.net:7443/ui/"
        let cases: [(String, String?)] = [
            ("oversire://item/OVERSIRE-400/changes", "item/OVERSIRE-400/changes"),
            ("oversire:item/OVERSIRE-400", "item/OVERSIRE-400"),
            ("cateye:///runs", "runs"),
            ("oversire://epic/OVERSIRE-1#OVERSIRE-2", "epic/OVERSIRE-1?focus=OVERSIRE-2"),
            ("oversire://settings/agents#queue", "settings/agents/queue"),
            ("oversire://needs/daemon:mbp:q1", "needs/daemon:mbp:q1"),
            ("oversire://", ""),
            ("oversire://item/..%2F..%2Fv1", nil),
            ("oversire://item/a%20b", nil),
            ("oversire://a/b/c/d/e/f", nil),
            ("https://item/OVERSIRE-400", nil),
        ]
        for (link, want) in cases {
            XCTAssertEqual(home.page(link: URL(string: link)!)?.absoluteString, want.map { base + $0 }, link)
        }
    }

    /// A route of the daemon opens only below `/ui/`.
    func testRoutes() {
        for route in ["../v1/store", "//evil.example", "http://evil.example", "item/a?b=1", "item/x\n"] {
            XCTAssertNil(home.page(route: route), route)
        }
        XCTAssertEqual(home.page(route: "runs", focus: "a b")?.absoluteString, "https://mbp.example.ts.net:7443/ui/runs")
    }
}
