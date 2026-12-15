import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class DescriptionEditorPageTests: XCTestCase {
    private func snap(body: String) -> ProjectSnapshot {
        let item = Item(id: "1", key: "ENG-1", title: "Item 1", url: "https://plane.example/ENG-1", statusOptionId: "p", fields: [:], assignees: [], labels: [],
                        author: "ada", updatedBy: "ada", updatedAt: Date(timeIntervalSince1970: 0), activityAt: Date(timeIntervalSince1970: 0),
                        commentCount: 0, lastComment: nil, mentionsMe: false, body: body)
        return ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "acme", id: "w"), identifier: "ENG", title: "Board", url: "", closed: false),
                               statusOptions: [StatusOption(id: "p", name: "In progress", color: "#F59E0B", group: "started")], items: [item],
                               fetchedAt: Date(), me: "ada")
    }

    private func page(_ data: TestAppData, body: String = "A short description.") -> ItemPage {
        data.projectStore.seed(snap(body: body))
        let p = ItemPage(.item("ENG-1", .overview), data: data, router: Router())
        _ = p.view
        return p
    }

    private func buttons(_ v: NSView) -> [NSButton] {
        (v as? NSButton).map { [$0] } ?? [] + v.subviews.flatMap(buttons)
    }

    private func labels(_ p: ItemPage) -> [String] {
        buttons(p.view).compactMap { $0.accessibilityLabel() }
    }

    private func type(_ e: DescriptionEditor, _ s: String) {
        let t = e.textView
        t.setSelectedRange(NSRange(location: (t.string as NSString).length, length: 0))
        t.insertText(s, replacementRange: t.selectedRange())
    }

    func testEditOpensTheEditorWithTheTextOnly() {
        let block = "\(OverSireBlock.start)\nstate\n\(OverSireBlock.end)"
        let p = page(TestAppData(), body: "Text.\n\n" + block)
        XCTAssertNil(p.descEditor)
        p.beginDescriptionEdit()
        let e = try! XCTUnwrap(p.descEditor)
        XCTAssertEqual(e.textView.string, "Text.")
        XCTAssertFalse(e.textView.string.contains(OverSireBlock.start))
        XCTAssertNotNil(e.block)
        XCTAssertTrue(p.isEditing)
        XCTAssertFalse(p.hasDraft, "the editor has its own draft store, so the leave prompt stays off")
    }

    func testDraftSurvivesALeaveAndTheButtonReadsDraft() {
        let data = TestAppData()
        let p = page(data)
        XCTAssertTrue(labels(p).contains("Edit the description"))
        p.beginDescriptionEdit()
        type(p.descEditor!, " More.")
        XCTAssertEqual(data.descriptionDrafts["ENG-1"]?.text, "A short description. More.")

        let again = ItemPage(.item("ENG-1", .overview), data: data, router: Router())
        _ = again.view
        XCTAssertNil(again.descEditor)
        XCTAssertTrue(labels(again).contains("Open the unsaved draft of the description"))
        again.beginDescriptionEdit()
        XCTAssertEqual(again.descEditor?.textView.string, "A short description. More.")
    }

    func testTextThatEqualsTheBaseLeavesNoDraft() {
        let data = TestAppData()
        let p = page(data)
        p.beginDescriptionEdit()
        type(p.descEditor!, "x")
        XCTAssertNotNil(data.descriptionDrafts["ENG-1"])
        p.descEditor!.textView.string = "A short description."
        p.descEditor!.textDidChange(Notification(name: NSText.didChangeNotification))
        XCTAssertNil(data.descriptionDrafts["ENG-1"])
    }

    func testTypingDoesNotRebuildTheDescriptionRow() {
        let p = page(TestAppData())
        p.beginDescriptionEdit()
        let e = p.descEditor
        p.reload()
        let base = p.lastResult?.changed
        type(p.descEditor!, " typed")
        p.reload()
        XCTAssertTrue(p.descEditor === e)
        XCTAssertEqual(p.lastResult?.changed, base, "typed text is not in the row hash")
        XCTAssertEqual(p.descEditor?.textView.string, "A short description. typed")
    }

    func testCancelDropsTheDraft() {
        let data = TestAppData()
        let p = page(data)
        p.beginDescriptionEdit()
        type(p.descEditor!, "x")
        p.descEditor!.onCancel?()
        XCTAssertNil(p.descEditor)
        XCTAssertNil(data.descriptionDrafts["ENG-1"])
        XCTAssertFalse(p.isEditing)
    }

    func testTitleFieldReturnSavesTheNormalizedTitle() {
        var saved: [String] = []
        let f = TitleField("Old title") { saved.append($0) }
        f.begin()
        f.stringValue = "  New   title  "
        XCTAssertTrue(f.control(f, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(saved.count, 1)
        XCTAssertEqual(f.stringValue, saved.first)
        XCTAssertFalse(saved[0].hasPrefix(" "))
    }

    func testTitleFieldEscapeRestoresAndSavesNothing() {
        var saved: [String] = []
        let f = TitleField("Old title") { saved.append($0) }
        f.begin()
        f.stringValue = "Something else"
        _ = f.control(f, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(f.stringValue, "Old title")
        f.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertTrue(saved.isEmpty)
    }

    func testTitleFieldUnchangedTitleSavesNothing() {
        var saved: [String] = []
        let f = TitleField("Old title") { saved.append($0) }
        f.begin()
        f.controlTextDidEndEditing(Notification(name: NSControl.textDidEndEditingNotification))
        XCTAssertTrue(saved.isEmpty)
    }

    func testDisabledTitleFieldDoesNotEdit() {
        let f = TitleField("Old title", enabled: false) { _ in XCTFail() }
        f.begin()
        XCTAssertFalse(f.isEditable)
    }

    private func allViews(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(allViews) }

    func testLongDescriptionHasNoSummaryCardAndShowsFullText() {
        let saved = AI_CFG
        defer { AI_CFG = saved }
        AI_CFG.enabled = true
        let body = String(repeating: "A long description line. ", count: 90).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertGreaterThan(body.count, 1_500)
        let p = page(TestAppData(), body: body)
        let views = allViews(p.view)
        let markdown = views.compactMap { $0 as? MarkdownView }
        XCTAssertTrue(markdown.contains { $0.text == body }, "the description shows the full text")
        let labels = views.compactMap { $0 as? NSTextField }.map(\.stringValue)
        XCTAssertFalse(labels.contains("Show full description"))
        XCTAssertFalse(labels.contains("Hide full description"))
        XCTAssertFalse(labels.contains("Summary"))
        let titles = buttons(p.view).map(\.title)
        XCTAssertFalse(titles.contains("Summarize"))
        XCTAssertFalse(titles.contains("Refresh"))
    }
}
