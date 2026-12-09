import AppKit
import XCTest
@testable import OverSireApp

/// The page scrolls inside the window: it never makes the window taller, and its pinned rows stay in view.
final class PageScrollContainTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func setUp() { Page.deferBuilds = false }
    override func tearDown() { Page.deferBuilds = true; windows.forEach { $0.close() }; windows = [] }

    /// A page with a pinned header and tabs, and a body of a fixed height.
    private final class TallPage: Page {
        var body: CGFloat = 900
        var fills = true
        override var fillsHeight: Bool { fills }
        override func sections() -> [PageSection]? {
            let h = body
            return [PageSection("top", pinned: true, rows: [PageRow("header", 0) { PageHeader("Item", caption: "A caption.") },
                                                            PageRow("tabs", 0) { TabStrip(["Overview", "Changes"], selected: 1) }]),
                    PageSection("body", rows: [PageRow("tall", h) {
                        let v = NSView()
                        v.translatesAutoresizingMaskIntoConstraints = false
                        v.heightAnchor.constraint(equalToConstant: h).isActive = true
                        return v
                    }])]
        }
    }

    private func shown(_ p: Page, height: CGFloat = 500) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: height), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentViewController = p
        w.setContentSize(NSSize(width: 900, height: height))
        w.contentView!.layoutSubtreeIfNeeded()
        windows.append(w)
        return w
    }

    func testTallFillingPageDoesNotGrowTheWindow() {
        let w = shown(TallPage(.home, data: TestAppData(), router: Router()))
        XCTAssertEqual(w.contentView!.frame.height, 500, accuracy: 1)
    }

    func testTallPageDoesNotGrowTheWindow() {
        let p = TallPage(.home, data: TestAppData(), router: Router())
        p.fills = false
        let w = shown(p)
        XCTAssertEqual(w.contentView!.frame.height, 500, accuracy: 1)
    }

    func testWindowCanShrinkBelowAFillingPage() {
        let p = TallPage(.home, data: TestAppData(), router: Router())
        p.body = 600
        let w = shown(p, height: 900)
        w.setContentSize(NSSize(width: 900, height: 450))
        w.contentView!.layoutSubtreeIfNeeded()
        XCTAssertEqual(w.contentView!.frame.height, 450, accuracy: 1)
    }

    func testWindowGrowsWiderThanThePinnedColumn() throws {
        let p = TallPage(.home, data: TestAppData(), router: Router())
        let w = shown(p)
        w.setContentSize(NSSize(width: 1600, height: 500))
        w.contentView!.layoutSubtreeIfNeeded()
        XCTAssertEqual(w.contentView!.frame.width, 1600, accuracy: 1)
        try assertHeadOverBody(p)
        XCTAssertLessThan(try XCTUnwrap(p.scroll.row("header")).frame.width, 1100)
    }

    /// A legacy scroller takes width from the body. The head column follows, wide and narrow.
    func testHeadFollowsTheBodyWithALegacyScroller() throws {
        let p = TallPage(.home, data: TestAppData(), router: Router())
        p.scroll.scrollerStyle = .legacy
        let w = shown(p)
        XCTAssertLessThan(p.scroll.contentView.bounds.width, p.scroll.bounds.width, "the scroller takes width")
        try assertHeadOverBody(p)
        w.setContentSize(NSSize(width: 1600, height: 500))
        w.contentView!.layoutSubtreeIfNeeded()
        try assertHeadOverBody(p)
    }

    private func assertHeadOverBody(_ p: Page, line: UInt = #line) throws {
        let header = try XCTUnwrap(p.scroll.row("header"))
        let tall = try XCTUnwrap(p.scroll.row("tall"))
        let h = header.convert(header.bounds, to: nil), b = tall.convert(tall.bounds, to: nil)
        XCTAssertEqual(h.minX, b.minX, accuracy: 1, "the head starts with the body", line: line)
        XCTAssertEqual(h.width, b.width, accuracy: 1, "the head has the width of the body", line: line)
    }

    func testPinnedRowsStayAboveTheScroll() throws {
        let p = TallPage(.home, data: TestAppData(), router: Router())
        _ = shown(p)
        let tabs = try XCTUnwrap(p.scroll.row("tabs"))
        XCTAssertTrue(tabs.isDescendant(of: p.scroll.head), "the tabs are pinned")
        XCTAssertNil(tabs.enclosingScrollView)
        XCTAssertGreaterThanOrEqual(p.scroll.head.frame.minY, p.scroll.frame.maxY - 1, "the head is above the scroll view")
        XCTAssertTrue(try XCTUnwrap(p.scroll.row("tall")).isDescendant(of: p.scroll.documentView!))
        let header = try XCTUnwrap(p.scroll.row("header"))
        let tall = try XCTUnwrap(p.scroll.row("tall"))
        XCTAssertEqual(header.convert(header.bounds, to: nil).minX, tall.convert(tall.bounds, to: nil).minX, accuracy: 1, "the head has the side insets of the body")
        XCTAssertEqual(header.frame.width, tall.frame.width, accuracy: 1)
        XCTAssertEqual(p.scroll.rows.map(\.id), ["top/header", "top/tabs", "body/tall", "rest"])
        p.scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
        XCTAssertGreaterThan(p.scroll.documentView!.frame.height, p.scroll.contentView.bounds.height, "the body scrolls")
    }

    func testRebuildClearsThePinnedRows() {
        let s = PageScroll()
        s.apply([PageSection("top", pinned: true, rows: [PageRow("a", 0) { NSView() }])])
        XCTAssertEqual(s.head.reconciler.ids, ["top/a"])
        s.rebuild { _ in }
        XCTAssertEqual(s.head.reconciler.ids, [])
    }
}
