import XCTest
@testable import OverSireApp

final class MarkdownFormatTests: XCTestCase {
    private func apply(_ f: MarkdownFormat, _ text: String, _ sel: NSRange) -> (text: String, selection: NSRange) {
        let e = f.edit(text, selection: sel)
        return ((text as NSString).replacingCharacters(in: e.range, with: e.replacement), e.selection)
    }

    private func picked(_ r: (text: String, selection: NSRange)) -> String { (r.text as NSString).substring(with: r.selection) }

    func testWrapAndToggle() {
        for (f, mark) in [(MarkdownFormat.bold, "**"), (.italic, "_"), (.code, "`")] {
            let on = apply(f, "a word b", NSRange(location: 2, length: 4))
            XCTAssertEqual(on.text, "a \(mark)word\(mark) b")
            XCTAssertEqual(picked(on), "word")
            let off = apply(f, on.text, on.selection)
            XCTAssertEqual(off.text, "a word b")
            XCTAssertEqual(picked(off), "word")
        }
    }

    func testToggleOffWhenSelectionHoldsMarks() {
        let r = apply(.bold, "a **word** b", NSRange(location: 2, length: 8))
        XCTAssertEqual(r.text, "a word b")
    }

    func testEmptySelectionGetsPlaceholder() {
        let r = apply(.bold, "ab", NSRange(location: 1, length: 0))
        XCTAssertEqual(r.text, "a**text**b")
        XCTAssertEqual(picked(r), "text")
    }

    func testCodeFenceForManyLines() {
        let r = apply(.code, "x\ny\nz", NSRange(location: 0, length: 5))
        XCTAssertEqual(r.text, "```\nx\ny\nz\n```")
        let off = apply(.code, r.text, r.selection)
        XCTAssertEqual(off.text, "x\ny\nz")
    }

    func testLinkSelectsUrl() {
        let r = apply(.link, "see docs now", NSRange(location: 4, length: 4))
        XCTAssertEqual(r.text, "see [docs](https://) now")
        XCTAssertEqual(picked(r), "https://")
        let empty = apply(.link, "", NSRange(location: 0, length: 0))
        XCTAssertEqual(empty.text, "[text](https://)")
        XCTAssertEqual(picked(empty), "https://")
    }

    func testPastedUrlBecomesLinkTarget() {
        let r = apply(.link, "https://a.dev", NSRange(location: 0, length: 13))
        XCTAssertEqual(r.text, "[link](https://a.dev)")
        XCTAssertEqual(picked(r), "link")
    }

    func testLinePrefixesToggle() {
        let text = "one\ntwo\nthree"
        let on = apply(.list, text, NSRange(location: 0, length: 7))
        XCTAssertEqual(on.text, "- one\n- two\nthree")
        let off = apply(.list, on.text, on.selection)
        XCTAssertEqual(off.text, text)
        XCTAssertEqual(apply(.heading, "Title", NSRange(location: 2, length: 0)).text, "## Title")
        let task = apply(.checklist, "a\nb", NSRange(location: 0, length: 3))
        XCTAssertEqual(task.text, "- [ ] a\n- [ ] b")
        XCTAssertEqual(apply(.checklist, task.text, task.selection).text, "a\nb")
    }

    func testListOnTaskLineMakesNoDoublePrefix() {
        XCTAssertEqual(apply(.checklist, "- [x] done", NSRange(location: 0, length: 0)).text, "done")
    }

    func testCaretMovesWithPrefix() {
        let r = apply(.list, "abc", NSRange(location: 2, length: 0))
        XCTAssertEqual(r.selection, NSRange(location: 4, length: 0))
    }

    func testUTF16RangesWithEmoji() {
        let text = "😀 hi 😀"
        let sel = NSRange(location: 3, length: 2)
        let r = apply(.bold, text, sel)
        XCTAssertEqual(r.text, "😀 **hi** 😀")
        XCTAssertEqual(picked(r), "hi")
        XCTAssertEqual(apply(.list, text, NSRange(location: 0, length: 0)).text, "- 😀 hi 😀")
    }

    func testSelectionPastTheEndIsClamped() {
        XCTAssertEqual(apply(.bold, "ab", NSRange(location: 5, length: 3)).text, "ab**text**")
    }
}
