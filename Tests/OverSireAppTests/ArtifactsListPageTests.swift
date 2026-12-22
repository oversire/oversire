import OverSireCore
import XCTest
@testable import OverSireApp

/// The Artifacts page (OVERSIRE-977).
@MainActor
final class ArtifactsListPageTests: XCTestCase {
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUp() { Page.deferBuilds = false }
    override func tearDown() { Page.deferBuilds = true; ARTIFACTS.clear() }

    private func copy(_ state: ArtifactCopyState, _ v: Int = 1) -> ArtifactCopy {
        ArtifactCopy(target: "mac", state: state, version: v, at: at)
    }

    private func row(_ name: String, machine: String = "mbp", copy: ArtifactCopy? = nil, tickets: [String] = ["FRITZ-17"],
                     draft: Date? = nil, session: ArtifactSessionLink? = nil) -> ArtifactRow {
        ArtifactRow(id: "\(name)-7k2q", name: name, tickets: tickets, machine: machine, kind: "html", tier: "A",
                    latest: copy?.version ?? 0, target: "mac", copy: copy, local: "http://127.0.0.1:7690/artifacts/\(name)",
                    comments: 0, updatedAt: at, draft: draft.map { ArtifactDraft(files: 1, bytes: 10, at: $0) },
                    live: draft == nil ? nil : "http://127.0.0.1:7690/artifacts/\(name)/live", session: session)
    }

    private func page(_ rows: [ArtifactRow], errors: [String: String] = [:], show: @escaping (ArtifactRow) -> Void = { _ in }) -> ArtifactsListPage {
        ARTIFACTS.reads = false
        ARTIFACTS.setRecent(["mbp": rows], errors: errors)
        let p = ArtifactsListPage(nil, data: TestAppData(), router: Router())
        p.show = show
        _ = p.view
        return p
    }

    /// The table rows of the view, in order.
    private func tableRows(_ v: NSView) -> [TableRow] {
        (v as? TableRow).map { [$0] } ?? [] + v.subviews.flatMap(tableRows)
    }

    func testStateText() {
        let rows = [
            row("none", copy: nil),
            row("wait", copy: copy(.waiting)),
            row("pub", copy: copy(.published)),
            row("refused", copy: copy(.refused)),
            row("failed", copy: copy(.failed)),
        ]
        let p = page(rows)
        let labels = tableRows(p.view).compactMap { $0.accessibilityLabel() }
        XCTAssertEqual(labels.count, 5)
        for r in rows {
            let m = ArtifactRowModel(r, thisMachine: "mbp", targets: ArtifactsPopupModel(current: "mac", accounts: []))
            XCTAssertTrue(labels.contains { $0.contains(m.state.text) }, "\(r.name): \(labels)")
        }
    }

    func testSameNameShowsMachine() {
        let p = page([row("login-flow", machine: "mbp"), row("login-flow", machine: "mba")])
        let labels = tableRows(p.view).compactMap { $0.accessibilityLabel() }
        XCTAssertEqual(labels.count, 2)
        XCTAssertTrue(labels.contains { $0.contains("mbp") && $0.contains("login-flow") }, labels.joined(separator: " | "))
        XCTAssertTrue(labels.contains { $0.contains("mba") && $0.contains("login-flow") }, labels.joined(separator: " | "))
    }

    func testReturnOpensViewer() {
        var seen: [String] = []
        let p = page([row("a")]) { seen.append($0.name) }
        let rows = tableRows(p.view)
        XCTAssertEqual(rows.count, 1)
        rows[0].onClick?()
        XCTAssertEqual(seen, ["a"])
    }

    func testRowMenuHasOpenInBrowser() {
        let p = page([row("a", draft: at)])
        guard let items = tableRows(p.view).first?.menuItems?() else {
            return XCTFail("no row menu")
        }
        let open = items.first { $0.title == "Open in Browser" }
        XCTAssertEqual(open?.keyEquivalent, "o")
        XCTAssertEqual(open?.keyEquivalentModifierMask, .command)
    }

    /// The Session column shows the text of the link of the row (OVERSIRE-1124). A row of a daemon before the link has an empty cell.
    func testSessionColumn() {
        let p = page([row("a", session: ArtifactSessionLink(state: .live, session: ArtifactSession(id: "s1", harness: "claude", title: "plan X"))),
                      row("b")])
        let rows = tableRows(p.view)
        XCTAssertEqual(rows.first?.cells.layout.columns.map(\.title), ["", "Name", "Tickets", "Machine", "Changed", "Session", "State"])
        XCTAssertEqual(rows[0].cells.boxes["session"].map(labels), ["Linked · claude · “plan X” · live"])
        XCTAssertEqual(rows[1].cells.boxes["session"].map(labels), [])
        XCTAssertTrue(rows[0].accessibilityLabel()?.contains("Linked · claude · “plan X” · live") == true, rows[0].accessibilityLabel() ?? "")
    }

    func testRowMenuHasLinkSession() {
        let p = page([row("a", session: ArtifactSessionLink(state: .none)), row("b")])
        XCTAssertEqual(tableRows(p.view).map { $0.menuItems?().map(\.title) ?? [] }, [["Open in Browser", "Link a session…"], ["Open in Browser"]])
    }

    func testEmptyNoteAndReadError() {
        let p = page([], errors: ["mini": "The daemon is busy"])
        let texts = labels(p.view)
        XCTAssertTrue(texts.contains { $0.contains("No artifacts yet") }, texts.joined(separator: " | "))
        XCTAssertTrue(texts.contains { $0.contains("mini did not load") }, texts.joined(separator: " | "))
        XCTAssertEqual(p.parts.count, 1)
        XCTAssertEqual(p.parts.first?.title, "Artifacts on mini")
    }

    private func labels(_ v: NSView) -> [String] {
        (v as? NSTextField).map { [$0.stringValue] } ?? [] + v.subviews.flatMap(labels)
    }
}
