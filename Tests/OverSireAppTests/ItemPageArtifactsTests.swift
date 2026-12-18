import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The Artifacts row of the item page (OVERSIRE-702).
@MainActor
final class ItemPageArtifactsTests: XCTestCase {
    override func setUp() async throws {
        ARTIFACTS.clear()
        ARTIFACTS.reads = false
    }

    override func tearDown() async throws {
        ARTIFACTS.reads = true
        ARTIFACTS.clear()
    }

    private func snap() -> ProjectSnapshot {
        let item = Item(id: "1", key: "ENG-1", title: "Fix the sync", url: "https://plane.example/ENG-1", statusOptionId: "p", fields: [:], assignees: [], labels: [],
                        author: "ada", updatedBy: "ada", updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false,
                        body: "A short description.")
        return ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "acme", id: "w"), identifier: "ENG", title: "Board", url: "", closed: false),
                               statusOptions: [StatusOption(id: "p", name: "In progress", color: "#F59E0B", group: "started")], items: [item],
                               fetchedAt: Date(), me: "ada")
    }

    private func page(_ data: TestAppData, files: Bool = false) -> ItemPage {
        data.projectStore.seed(snap())
        if files {
            data.attachments.sample = { _ in [ItemAttachment(id: "a1", name: "shot.png", size: 1200, mimeType: "image/png", createdAt: Date())] }
        }
        let p = ItemPage(.item("ENG-1", .overview), data: data, router: Router())
        _ = p.view
        return p
    }

    private func rows(_ p: ItemPage) -> [PageRow] { p.sections()?.first { $0.id == "overview" }?.rows ?? [] }

    private func row(_ name: String, _ state: ArtifactCopyState = .published, target: String = "claude:btd") -> ArtifactRow {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        return ArtifactRow(id: "eng-1.\(name)", name: name, tickets: ["ENG-1"], machine: "mba", kind: "html", tier: "A", latest: 1, target: target,
                           copy: ArtifactCopy(target: target, state: state, version: 1, url: "https://claude.ai/public/artifacts/9f2c", at: at),
                           local: "http://127.0.0.1:7690/artifacts/0123", path: "/tmp/\(name)", comments: 0, updatedAt: at)
    }

    private func texts(_ v: NSView) -> [String] { ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts) }

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    func testNoRowsGiveNoArtifactsRow() {
        let p = page(TestAppData())
        XCTAssertFalse(rows(p).contains { $0.id == "artifacts" })
        XCTAssertEqual(ARTIFACTS.rows("ENG-1"), [])
    }

    func testRowsGiveTheArtifactsRowAfterTheAttachments() throws {
        ARTIFACTS.set("ENG-1", ["mba": [row("plan")]])
        let p = page(TestAppData(), files: true)
        let ids = rows(p).map(\.id)
        let at = try XCTUnwrap(ids.firstIndex(of: "artifacts"))
        XCTAssertEqual(ids[at - 1], "attachments", "after the attachments row")
        let card = try XCTUnwrap(rows(p).first { $0.id == "artifacts" }).make()
        let t = texts(card)
        XCTAssertTrue(t.contains("ARTIFACTS"), "the section title")
        XCTAssertTrue(t.contains("1"), "the count")
        XCTAssertTrue(t.contains("plan"))
        XCTAssertTrue(t.contains("Claude · Btd (no account)"), "no account in the test catalog")
        XCTAssertTrue(t.contains("Published · v1 · shared with the org"))
        XCTAssertNotNil(find(card) { (b: NSButton) in b.title == "Open" })
        XCTAssertNotNil(find(card) { (b: NSButton) in b.accessibilityLabel() == "More for plan" })
        XCTAssertNotNil(find(card) { (v: NSView) in v.accessibilityLabel() == "plan, HTML, Claude · Btd (no account), Published · v1 · shared with the org" },
                       "one element names the artifact")
    }

    func testAChangeOfOneStateChangesTheHash() throws {
        ARTIFACTS.set("ENG-1", ["mba": [row("plan")]])
        let p = page(TestAppData())
        func hash() throws -> Int { try XCTUnwrap(rows(p).first { $0.id == "artifacts" }).hash }
        let h1 = try hash()
        ARTIFACTS.set("ENG-1", ["mba": [row("plan")]])
        XCTAssertEqual(try hash(), h1, "the same rows give the same hash")
        ARTIFACTS.set("ENG-1", ["mba": [row("plan", .waiting)]])
        let h2 = try hash()
        XCTAssertNotEqual(h2, h1, "a change of one state changes the hash")
        let card = try XCTUnwrap(rows(p).first { $0.id == "artifacts" }).make()
        XCTAssertTrue(texts(card).contains("Waiting for Claude · Btd (no account) · v1"))
        XCTAssertNotNil(find(card) { (b: NSButton) in b.title == "Open local" })
        ARTIFACTS.set("ENG-1", ["mba": [row("plan", .waiting)]], error: "mba: The daemon is busy")
        XCTAssertNotEqual(try hash(), h2, "an error changes the hash")
        XCTAssertTrue(texts(try XCTUnwrap(rows(p).first { $0.id == "artifacts" }).make()).contains { $0.contains("The daemon is busy") })
    }

    func testOnlyAnErrorGivesTheRow() throws {
        ARTIFACTS.set("ENG-1", [:], error: "mba: The daemon is busy")
        let p = page(TestAppData())
        let r = try XCTUnwrap(rows(p).first { $0.id == "artifacts" })
        XCTAssertTrue(texts(r.make()).contains { $0.contains("The daemon is busy") })
    }
}
