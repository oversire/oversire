import XCTest
@testable import OverSireApp

final class PastedImageTests: XCTestCase {
    func testName() {
        let c = DateComponents(calendar: .current, year: 2026, month: 5, day: 12, hour: 14, minute: 15, second: 30)
        XCTAssertEqual(PastedImage.name(at: c.date!), "pasted-20260512-141530.png")
    }

    func testPlaceholderAndMarkdown() {
        XCTAssertEqual(PastedImage.placeholder("a.png"), "![Uploading a.png…]()")
        XCTAssertEqual(PastedImage.markdown(name: "a.png", id: "a246509a-505b-46c2-80a1-7e0dd05b475d"), "![a.png](a246509a-505b-46c2-80a1-7e0dd05b475d)")
        XCTAssertEqual(PastedImage.markdown(name: "a]b.png", id: "x"), "![ab.png](x)")
    }

    func testResolveReplacesThePlaceholder() throws {
        let p = PastedImage.placeholder("a.png")
        let text = "before \(p) after"
        let e = try XCTUnwrap(PastedImage.resolve(text, placeholder: p, with: "![a.png](id)"))
        XCTAssertEqual((text as NSString).replacingCharacters(in: e.range, with: e.replacement), "before ![a.png](id) after")
    }

    func testResolveGivesNilWhenTheUserDeletedIt() {
        XCTAssertNil(PastedImage.resolve("nothing", placeholder: PastedImage.placeholder("a.png"), with: "x"))
    }

    func testResolveUsesUTF16() throws {
        let p = PastedImage.placeholder("a.png")
        let text = "😀 \(p)"
        let e = try XCTUnwrap(PastedImage.resolve(text, placeholder: p, with: "X"))
        XCTAssertEqual(e.range.location, 3)
    }
}

final class DescriptionDiffTests: XCTestCase {
    func testChangedLine() {
        let r = DescriptionDiff.lines(from: "a\nb\nc", to: "a\nB\nc")
        XCTAssertEqual(r.lines, [EditDiffLine(kind: .removed, text: "b"), EditDiffLine(kind: .added, text: "B")])
        XCTAssertEqual(r.more, 0)
        XCTAssertEqual(r.lines.map(\.marked), ["− b", "+ B"])
    }

    func testSameTextHasNoLines() {
        XCTAssertTrue(DescriptionDiff.lines(from: "a\nb", to: "a\nb").lines.isEmpty)
    }

    func testLimitCountsTheRest() {
        let old = (1...10).map { "old\($0)" }.joined(separator: "\n")
        let new = (1...10).map { "new\($0)" }.joined(separator: "\n")
        let r = DescriptionDiff.lines(from: old, to: new, limit: 6)
        XCTAssertEqual(r.lines.count, 6)
        XCTAssertEqual(r.more, 14)
    }

    func testAddedAtTheEnd() {
        let r = DescriptionDiff.lines(from: "a", to: "a\nb")
        XCTAssertEqual(r.lines, [EditDiffLine(kind: .added, text: "b")])
    }
}

final class EditCountTests: XCTestCase {
    func testGrow() {
        let old = String(repeating: "a", count: 4441), new = String(repeating: "a", count: 4512)
        XCTAssertEqual(EditCount.text(from: old, to: new), "4,441 → 4,512 characters (+71)")
    }

    func testShrinkUsesMinusSign() {
        XCTAssertEqual(EditCount.text(from: "abcde", to: "ab"), "5 → 2 characters (−3)")
    }

    func testNoChanges() {
        XCTAssertEqual(EditCount.text(from: "abc", to: "abc"), "3 characters · no changes")
    }

    func testSameLengthChange() {
        XCTAssertEqual(EditCount.text(from: "abc", to: "abd"), "3 → 3 characters (changed)")
    }
}

final class TitleEditTests: XCTestCase {
    func testTrimsAndJoinsLines() {
        XCTAssertEqual(TitleEdit.normalized("  New \n title ", old: "Old"), "New title")
    }

    func testEmptyOrSameGivesNil() {
        XCTAssertNil(TitleEdit.normalized("   ", old: "Old"))
        XCTAssertNil(TitleEdit.normalized("Old ", old: "Old"))
    }
}

final class DescriptionDraftsTests: XCTestCase {
    func testKeys() {
        XCTAssertEqual(DescriptionDrafts.key(item: "fritz-17"), "FRITZ-17")
        XCTAssertEqual(DescriptionDrafts.key(intake: "abc"), "intake:abc")
    }

    func testStoreAndDrop() {
        let drafts = DescriptionDrafts()
        let k = DescriptionDrafts.key(item: "a-1")
        drafts[k] = .init(text: "mine", baseBody: "base", startedAt: Date())
        XCTAssertEqual(drafts[k]?.text, "mine")
        drafts[k]?.text = "more"
        XCTAssertEqual(drafts[k]?.text, "more")
        drafts.drop(k)
        XCTAssertNil(drafts[k])
    }

    func testBaseHasNoBlock() {
        let body = "Text\n\n\(OverSireBlock.start)\n\n- A\n\n\(OverSireBlock.end)"
        XCTAssertEqual(DescriptionDrafts.Draft(text: "x", baseBody: body, startedAt: Date()).base, "Text")
    }
}
