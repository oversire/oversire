import XCTest
@testable import OverSireApp

final class DescriptionPartsTests: XCTestCase {
    private let block = "\(OverSireBlock.start)\n\n- Status: working\n- Branch: `x`\n\n\(OverSireBlock.end)"

    func testNoBlock() {
        let p = DescriptionParts.split("Hello\n\nWorld")
        XCTAssertEqual(p, DescriptionParts(text: "Hello\n\nWorld", block: nil, gap: ""))
        XCTAssertEqual(p.joined("New"), "New")
    }

    func testRoundTripIsByteForByte() {
        for body in ["Text\n\n\(block)", "Text\n\n\(block)\n", "Text\n\n\n\(block)\n\n", "Text\n\(block)"] {
            let p = DescriptionParts.split(body)
            XCTAssertEqual(p.text, "Text")
            XCTAssertEqual(p.joined(p.text), body, body)
        }
    }

    func testEditKeepsBlockBytes() {
        let p = DescriptionParts.split("Old\n\n\(block)")
        let out = p.joined("New text\n")
        XCTAssertEqual(out, "New text\n\n\(block)")
        XCTAssertEqual(DescriptionParts.split(out).block, block)
    }

    func testOnlyBlock() {
        let p = DescriptionParts.split(block)
        XCTAssertEqual(p.text, "")
        XCTAssertEqual(p.block, block)
        XCTAssertEqual(p.joined(""), block)
        XCTAssertEqual(p.joined("Added"), "Added\n\n\(block)")
    }

    func testLegacyMarkers() {
        let legacy = "Cat Eye block ▾ (Cat Eye updates this part)\n\n- Old\n\nCat Eye block ▴"
        let p = DescriptionParts.split("Text\n\n\(legacy)")
        XCTAssertEqual(p.text, "Text")
        XCTAssertEqual(p.block, legacy)
    }

    func testMarkerInProseIsNoBlock() {
        let body = "See \(OverSireBlock.start) here\n\nand \(OverSireBlock.end) there"
        XCTAssertNil(DescriptionParts.split(body).block)
    }

    func testStartWithoutEndIsNoBlock() {
        let body = "Text\n\n\(OverSireBlock.start)\n\n- Status"
        let p = DescriptionParts.split(body)
        XCTAssertNil(p.block)
        XCTAssertEqual(p.text, body)
    }

    func testTextAfterBlockMovesBeforeIt() {
        let p = DescriptionParts.split("Top\n\n\(block)\n\nBottom\n")
        XCTAssertEqual(p.text, "Top\n\nBottom")
        XCTAssertEqual(p.block, block)
        XCTAssertEqual(p.joined(p.text), "Top\n\nBottom\n\n\(block)")
    }

    func testLastStartMarkerWins() {
        let p = DescriptionParts.split("\(block)\n\nMiddle\n\n\(block)")
        XCTAssertEqual(p.block, block)
        XCTAssertTrue(p.text.contains("Middle"))
    }

    func testWindowsLineEndings() {
        let body = "Text\r\n\r\n\(OverSireBlock.start)\r\n\r\n- A\r\n\r\n\(OverSireBlock.end)"
        XCTAssertNotNil(DescriptionParts.split(body).block)
    }
}
