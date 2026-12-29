import XCTest

@testable import OverSireShim

final class TabTests: XCTestCase {
    /// Three tabs: a, b and c, with the ids 1, 2 and 3. `*` is the selected tab, `!` is a pinned tab.
    func testTabs() {
        let cases: [(String, (inout TabList) -> Void, String)] = [
            ("add selects the new tab", { _ in }, "a b c*"),
            ("close selects the next tab", { $0.select(1); $0.close(1) }, "b* c"),
            ("close of the last tab selects the one before", { $0.close(3) }, "a b*"),
            ("close of another tab keeps the selection", { $0.close(1) }, "b c*"),
            ("close keeps a pinned tab", { $0.pin(3, true); $0.close(3) }, "c*! a b"),
            ("close the others keeps the pins", { $0.pin(1, true); _ = $0.closeOthers(2) }, "a! b*"),
            ("pin goes to the end of the pins", { $0.pin(2, true); $0.pin(3, true) }, "b! c*! a"),
            ("unpin goes to the start of the others", { $0.pin(1, true); $0.pin(2, true); $0.pin(1, false) }, "b! a c*"),
            ("move", { $0.move(3, by: -1) }, "a c* b"),
            ("no move across the line of the pins", { $0.pin(1, true); $0.move(2, by: -1); $0.move(1, by: 1) }, "a! b c*"),
            ("the ends join", { $0.step(1) }, "a* b c"),
            ("a step back", { $0.step(-1) }, "a b* c"),
        ]
        for (name, run, want) in cases {
            var list = TabList()
            for page in ["a", "b", "c"] { _ = list.add(page) }
            run(&list)
            let got = list.tabs.map { $0.page + ($0.id == list.selected ? "*" : "") + ($0.pinned ? "!" : "") }
            XCTAssertEqual(got.joined(separator: " "), want, name)
        }
    }

    func testPins() throws {
        let suite = "TabTests-\(UUID().uuidString)"
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        var list = TabList()
        for page in ["/ui/a", "/ui/b", "/ui/c"] { list.update(list.add(page), title: page.uppercased()) }
        list.pin(3, true)
        list.pin(1, true)
        list.save(defaults)
        let back = TabList(defaults: defaults)
        XCTAssertEqual(back.tabs.map { "\($0.page) \($0.title) \($0.pinned)" }, ["/ui/c /UI/C true", "/ui/a /UI/A true"])
        XCTAssertNil(back.selected)
    }

    func testBackList() {
        func url(_ name: String) -> URL { URL(string: "https://mbp/ui/\(name)")! }
        let many = (0..<12).map(String.init)
        let cases: [(String, [String], String, [Int])] = [
            ("the nearest page is first", ["a", "b", "c"], "d", [2, 1, 0]),
            ("neighbors join, also with the page itself", ["a", "b", "b", "c", "c"], "c", [2, 0]),
            ("a page can come two times", ["a", "b", "a"], "c", [2, 1, 0]),
            ("ten rows at most", many, "x", Array((2..<12).reversed())),
        ]
        for (name, pages, current, want) in cases {
            XCTAssertEqual(BackList.rows(pages.map { (url($0), $0) }, current: url(current)), want, name)
        }
    }

    func testTabMessage() {
        let home = Home(machine: "mbp", api: HomeLink.local, token: nil, pages: URL(string: "https://mbp.example.ts.net:7443")!)
        let ui = "https://mbp.example.ts.net:7443/ui/project/A"
        let artifact = "https://mbp.example.ts.net:7443/artifacts/x"
        let png = "data:image/png;base64,iVBORw0="
        let large = "data:image/png;base64," + Data(count: 65_537).base64EncodedString()
        let mark: [String: Any] = ["view": "Map", "icon": png, "template": true]
        let cases: [([String: Any], Bool, String, TabMessage?)] = [
            (mark, true, ui, .mark(view: "Map", icon: Data(base64Encoded: "iVBORw0="), template: true)),
            (["view": "Map", "icon": large], true, ui, .mark(view: "Map", icon: nil, template: false)),
            (["view": "", "icon": "https://evil.example/a.png"], true, ui, .mark(view: "", icon: nil, template: false)),
            (["open": "/ui/work"], true, ui, .open(URL(string: "https://mbp.example.ts.net:7443/ui/work")!)),
            (["open": "/v1/store"], true, ui, nil),
            (mark, false, ui, nil),
            (mark, true, artifact, nil),
            (["icon": png], true, ui, nil),
        ]
        for (body, mainFrame, from, want) in cases {
            XCTAssertEqual(TabMessage(body, mainFrame: mainFrame, from: URL(string: from), home: home), want, "\(body.keys) \(mainFrame) \(from)")
        }
    }
}
