import XCTest

@testable import OverSireShim

final class LinkTests: XCTestCase {
    private let home = Home(machine: "mbp", api: HomeLink.local, token: nil, pages: URL(string: "https://mbp.example.ts.net:7443")!)

    func testAddresses() {
        let cases: [(String, String?)] = [
            ("mbp.example.ts.net", "http://mbp.example.ts.net:7690"),
            (" mbp ", "http://mbp:7690"),
            ("mbp:8000", "http://mbp:8000"),
            ("100.64.0.1", "http://100.64.0.1:7690"),
            ("fd7a:115c:a1e0::1", "http://[fd7a:115c:a1e0::1]:7690"),
            ("[fd7a:115c:a1e0::1]:8000", "http://[fd7a:115c:a1e0::1]:8000"),
            ("https://mbp.example.ts.net", "https://mbp.example.ts.net:7443"),
            ("https://a.example:443", "https://a.example:443"),
            ("http://mbp.example.ts.net:7690/ui/pair", "http://mbp.example.ts.net:7690"),
            ("", nil),
            ("ftp://mbp", nil),
            ("http://", nil),
            (":8000", nil),
            ("mbp:x", nil),
        ]
        for (address, want) in cases { XCTAssertEqual(Home.base(address: address)?.absoluteString, want, address) }
    }

    func testLinks() {
        let base = "https://mbp.example.ts.net:7443/ui/"
        let cases: [(String, String?)] = [
            ("oversire://item/OVERSIRE-400/changes", "item/OVERSIRE-400/changes"),
            ("oversire:item/OVERSIRE-400", "item/OVERSIRE-400"),
            ("cateye:///runs", "runs"),
            ("oversire://epic/OVERSIRE-1#OVERSIRE-2", "epic/OVERSIRE-1?focus=OVERSIRE-2"),
            ("oversire://settings/agents#queue", "settings/agents/queue"),
            ("oversire://needs/daemon:mbp:q1", "needs/daemon:mbp:q1"),
            ("oversire://run/flarco/_/1", "run/flarco/_/1"),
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

    func testPlaces() {
        let base = "https://mbp.example.ts.net:7443"
        func page(_ text: String) -> Place { .page(URL(string: text)!) }
        let cases: [(String, Place)] = [
            ("\(base)/ui/", page("\(base)/ui/")),
            ("\(base)/ui/work?new=item", page("\(base)/ui/work?new=item")),
            ("https://MBP.example.ts.net:7443/ui/", page("https://MBP.example.ts.net:7443/ui/")),
            ("oversire://item/OVERSIRE-400", page("\(base)/ui/item/OVERSIRE-400")),
            ("oversire://a/b/c/d/e/f", .refuse),
            ("\(base)/artifacts/x", .browser),
            ("\(base)/go/runs", .browser),
            ("\(base)/uix", .browser),
            ("\(base)/ui/../v1/store", .browser),
            ("https://mbp.example.ts.net:7691/ui/", .browser),
            ("http://mbp.example.ts.net:7443/ui/", .browser),
            ("\(base)@evil.example/ui/", .browser),
            ("https://github.com/x", .browser),
            ("mailto:a@b.c", .browser),
            ("file:///etc/hosts", .refuse),
            ("javascript:alert(1)", .refuse),
            ("data:text/html,x", .refuse),
            ("orca://pair", .refuse),
        ]
        for (link, want) in cases { XCTAssertEqual(home.place(URL(string: link)!), want, link) }
    }

    func testSavedPages() {
        let base = "https://mbp.example.ts.net:7443"
        let cases: [(String, Bool)] = [
            ("/ui/item/A-1?x=1", true), ("//evil.example/ui/", false), ("@evil.example/ui/", false),
            ("/v1/store", false), ("/ui/../v1/store", false),
        ]
        for (path, opens) in cases {
            XCTAssertEqual(home.page(saved: path)?.absoluteString, opens ? base + path : nil, path)
        }
    }
}
