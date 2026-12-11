import AppKit
import XCTest
@testable import OverSireApp

@MainActor
final class PageToastTests: XCTestCase {
    private var window: NSWindow!

    override func setUp() {
        super.setUp()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView()
    }

    override func tearDown() {
        PageToast.current?.dismiss()
        super.tearDown()
    }

    func testShowsOverTheLargeViewAndHidesAfterTheTime() throws {
        var timers: [(TimeInterval, () -> Void)] = []
        let t = PageToast.show("ENG-7 approved.", in: window, for: 5) { timers.append(($0, $1)) }
        XCTAssertTrue(t.superview === window.contentView)
        XCTAssertTrue(PageToast.current === t)
        let large = NSView()
        window.contentView?.addSubview(large)
        t.raise()
        XCTAssertTrue(window.contentView?.subviews.last === t, "the toast is above the large view")
        XCTAssertEqual(timers.map(\.0), [5])
        timers[0].1()
        XCTAssertNil(t.superview)
        XCTAssertNil(PageToast.current)
    }

    func testUndoRunsAndHides() throws {
        var undone = 0
        let t = PageToast.show("ENG-7 approved.", action: ("Undo", { undone += 1 }), in: window) { _, _ in }
        let button = try XCTUnwrap(t.button)
        XCTAssertEqual(button.accessibilityLabel(), "Undo: ENG-7 approved.")
        button.performClick(nil)
        XCTAssertEqual(undone, 1)
        XCTAssertNil(t.superview)
        XCTAssertNil(PageToast.current)
    }

    func testANewToastReplacesTheOld() {
        let a = PageToast.show("One.", in: window) { _, _ in }
        let b = PageToast.show("Two.", in: window) { _, _ in }
        XCTAssertNil(a.superview)
        XCTAssertTrue(PageToast.current === b)
        XCTAssertEqual(window.contentView?.subviews.compactMap { $0 as? PageToast }.map(\.text), ["Two."])
    }
}
