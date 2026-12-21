import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The Arbor controls of a review file and a part (OVERSIRE-1063).
@MainActor
final class ReviewArborMenuTests: XCTestCase {
    private let base = ArborBase(machine: "mba", url: URL(string: "http://127.0.0.1:7691")!)

    private func tempRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oversire-arbor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("app"), withIntermediateDirectories: true)
        try Data("package app\n".utf8).write(to: dir.appendingPathComponent("app/a.go"))
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func desk(_ root: String = "/srv/ws", path: String? = nil) -> ReviewDesk {
        let repo = ReviewRepo(name: "app", branch: "app-1", base: "main", ahead: 1, path: path)
        let s = ReviewSummary(key: "APP-1", kind: .code, machine: "mba", state: .ready, root: root, group: ".wt/app-1",
                              repos: [repo], updatedAt: Date())
        let f = ReviewFile(repo: "app", path: "a.go", status: .modified, added: 1, removed: 0)
        return ReviewDesk(detail: ReviewDetail(summary: s, files: [f]))
    }

    private func item(_ menu: [NSMenuItem], _ title: String) -> NSMenuItem? {
        menu.first { $0.title == title && !$0.isSeparatorItem }
    }

    private func titles(_ menu: [NSMenuItem]) -> [String] {
        menu.filter { !$0.isSeparatorItem }.map(\.title)
    }

    func testLocalFileMenuHasArborRightAfterRevealInFinder() throws {
        let root = try tempRoot()
        let d = desk(root.path, path: root.appendingPathComponent("app").path)
        d.local = true
        d.arbor = base
        let menu = FilePanel.menu(d.files[0], desk: d)
        let names = titles(menu)
        let reveal = try XCTUnwrap(names.firstIndex(of: "Reveal in Finder"))
        XCTAssertEqual(names.firstIndex(of: "Open in Arbor"), reveal + 1)
        let arbor = try XCTUnwrap(item(menu, "Open in Arbor"))
        XCTAssertTrue(arbor.isEnabled)
        XCTAssertEqual(arbor.toolTip, "http://127.0.0.1:7691\(root.path)/app/-/diff/a.go?base=checkout")
    }

    func testRemoteFileMenuHasArborWithoutTheEditorItems() {
        let d = desk()
        d.local = false
        d.arbor = base
        let names = titles(FilePanel.menu(d.files[0], desk: d))
        XCTAssertTrue(names.contains("Open in Arbor"))
        XCTAssertFalse(names.contains("Open in Editor"))
        XCTAssertFalse(names.contains("Reveal in Finder"))
    }

    func testNoBaseGivesAnOffArborItemWithTheRefusal() {
        let d = desk()
        d.arborRefusal = "Arbor is off on mba."
        let arbor = item(FilePanel.menu(d.files[0], desk: d), "Open in Arbor")
        XCTAssertNotNil(arbor)
        XCTAssertEqual(arbor?.isEnabled, false)
        XCTAssertEqual(arbor?.toolTip, "Arbor is off on mba.")
    }

    func testThePickedLineGoesIntoTheHash() {
        let d = desk()
        d.arbor = base
        d.pick = LinePick(repo: "app", path: "a.go", side: .new, line: 41)
        let arbor = item(FilePanel.menu(d.files[0], desk: d), "Open in Arbor")
        XCTAssertEqual(arbor?.toolTip?.hasSuffix("#L41"), true, arbor?.toolTip ?? "")
        d.pick = LinePick(repo: "app", path: "a.go", side: .old, line: 7)
        let old = item(FilePanel.menu(d.files[0], desk: d), "Open in Arbor")
        XCTAssertEqual(old?.toolTip?.hasSuffix("#O7"), true, old?.toolTip ?? "")
    }

    func testTheFirstChangedLineIsUsedWithNoPick() {
        let s = ReviewSummary(key: "APP-1", kind: .code, machine: "mba", state: .ready, root: "/srv/ws", group: ".wt/app-1",
                              repos: [ReviewRepo(name: "app", branch: "app-1", base: "main", ahead: 1, path: "/srv/ws/.wt/app-1/app")],
                              updatedAt: Date())
        let f = ReviewFile(repo: "app", path: "a.go", status: .modified, added: 1, removed: 1)
        let diff = FileDiff(repo: "app", path: "a.go", status: .modified, hunks: [
            DiffHunk(oldStart: 3, oldLines: 1, newStart: 3, newLines: 1, lines: [
                DiffLine(kind: .del, old: 3, text: "old"),
                DiffLine(kind: .add, new: 3, text: "new"),
            ]),
        ])
        let d = ReviewDesk(detail: ReviewDetail(summary: s, files: [f]), diffs: [diff])
        XCTAssertEqual(d.arborLine(f)?.line, 3)
        XCTAssertEqual(d.arborLine(f)?.side, .old)
        d.arbor = ArborBase(machine: "mba", url: URL(string: "http://127.0.0.1:7691")!)
        let arbor = item(FilePanel.menu(f, desk: d), "Open in Arbor")
        XCTAssertEqual(arbor?.toolTip?.hasSuffix("#O3"), true, arbor?.toolTip ?? "")
    }

    func testArborButtonOpensOneLinkOrAMenu() {
        let one = ReviewChangesTab.arborButton(links: [.init(title: "ws on mba", url: URL(string: "http://127.0.0.1:7691/a")!)],
                                               refusal: nil, label: "Open", emptyTip: "none")
        XCTAssertTrue(one.isEnabled)
        XCTAssertNil(one.menu)
        XCTAssertEqual(one.toolTip, "http://127.0.0.1:7691/a")
        let two = ReviewChangesTab.arborButton(links: [
            .init(title: "ws-a on mba", url: URL(string: "http://127.0.0.1:7691/a")!),
            .init(title: "ws-b on mba", url: URL(string: "http://127.0.0.1:7691/b")!),
        ], refusal: nil, label: "Open", emptyTip: "none")
        XCTAssertEqual(two.menu?.items.map(\.title), ["ws-a on mba", "ws-b on mba"])
        let off = ReviewChangesTab.arborButton(links: [], refusal: "Arbor is off on mba.", label: "Open", emptyTip: "none")
        XCTAssertFalse(off.isEnabled)
        XCTAssertEqual(off.toolTip, "Arbor is off on mba.")
    }

    func testPartRowMenuHasOpenInArbor() {
        let s = ReviewSummary(key: "OVERSIRE-1", kind: .code, machine: "mba", state: .ready, root: "/srv/ws", group: ".wt/oversire-1",
                              repos: [ReviewRepo(name: "cli", branch: "b", base: "main", ahead: 1, item: "OVERSIRE-2")],
                              updatedAt: Date(), parts: [
                                ReviewPart(key: "OVERSIRE-2", root: "/srv/ws", group: ".wt/oversire-2", state: .ready),
                                ReviewPart(key: "OVERSIRE-1", root: "/srv/ws", group: ".wt/oversire-1", state: .ready),
                              ])
        let d = ReviewDesk(detail: ReviewDetail(summary: s))
        d.arbor = base
        let tab = ReviewChangesTab()
        let card = tab.rows(d).first { $0.id == "repos" }!.make()
        func rows(_ v: NSView) -> [Row] { ((v as? Row).map { [$0] } ?? []) + v.subviews.flatMap(rows) }
        let partRows = rows(card).filter { ($0.accessibilityLabel() ?? "").contains("OVERSIRE-2") }
        let menu = try? XCTUnwrap(partRows.first?.menuItems?())
        let arbor = menu?.first { $0.title == "Open in Arbor" }
        XCTAssertNotNil(arbor)
        XCTAssertEqual(arbor?.toolTip, "http://127.0.0.1:7691/srv/ws/-/changes?base=checkout&part=.wt%2Foversire-2")
        let button = buttons(card).first { $0.title == "Arbor ↗" }
        XCTAssertNotNil(button)
        XCTAssertEqual(button?.accessibilityLabel(), "Open the changes of OVERSIRE-1 in Arbor on mba")
    }

    private func buttons(_ v: NSView) -> [NSButton] {
        ((v as? NSButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons)
    }
}
