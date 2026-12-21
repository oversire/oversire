import XCTest
@testable import OverSireApp

final class PlanCanvasTransformTests: XCTestCase {
    typealias T = PlanCanvasTransform

    private func near(_ a: CGPoint, _ b: CGPoint) -> Bool { abs(a.x - b.x) < 1e-6 && abs(a.y - b.y) < 1e-6 }

    func testZoomKeepsThePointUnderThePointer() {
        var t = T(k: 1, tx: 20, ty: 10)
        let p = CGPoint(x: 300, y: 140), before = t.toContent(p)
        t.zoom(by: 1.6, at: p)
        XCTAssertEqual(t.k, 1.6)
        XCTAssertTrue(near(t.toContent(p), before), "the pointer stays on the same content point")
        XCTAssertTrue(near(t.toView(before), p))
    }

    func testZoomClampsTo035And3() {
        var t = T(k: 1, tx: 0, ty: 0)
        t.zoom(by: 100, at: .zero)
        XCTAssertEqual(t.k, T.maxK)
        XCTAssertEqual(t.k, 3)
        t.zoom(by: 10, at: .zero)
        XCTAssertEqual(t.k, 3, "the top of the range")
        t.zoom(by: 0.001, at: .zero)
        XCTAssertEqual(t.k, T.minK)
        XCTAssertEqual(t.k, 0.35)
    }

    func testFitClampsTo09And14() {
        XCTAssertEqual(T.fit(content: CGSize(width: 100, height: 100), in: CGSize(width: 2000, height: 2000)).k, 1.4)
        XCTAssertEqual(T.fit(content: CGSize(width: 10_000, height: 10_000), in: CGSize(width: 500, height: 500)).k, 0.9)
        let t = T.fit(content: CGSize(width: 800, height: 200), in: CGSize(width: 1000, height: 600))
        XCTAssertEqual(t.k, 976.0 / 840.0, accuracy: 0.0001, "the width limits the fit: (1000 − 24) / (800 + 40)")
        XCTAssertEqual(t.tx, 8)
        XCTAssertEqual(t.ty, 6)
    }

    func testTitlesShowFrom160Percent() {
        XCTAssertFalse(T(k: 1.59, tx: 0, ty: 0).showsTitles)
        XCTAssertTrue(T(k: 1.6, tx: 0, ty: 0).showsTitles)
        XCTAssertFalse(T.fit(content: CGSize(width: 10, height: 10), in: CGSize(width: 2000, height: 2000)).showsTitles, "140 percent is under the limit")
    }

    func testToContentInvertsToView() {
        var t = T(k: 1.75, tx: -40, ty: 6)
        let p = CGPoint(x: 123.5, y: 77)
        XCTAssertTrue(near(t.toContent(t.toView(p)), p))
        t.pan(dx: 10, dy: -4)
        XCTAssertEqual(t.toView(p), CGPoint(x: 123.5 * 1.75 - 30, y: 77 * 1.75 + 2))
    }

    func testClampKeepsTheContentInTheCanvas() {
        var t = T(k: 1, tx: -500, ty: 6)
        t.clamp(content: CGSize(width: 800, height: 100), in: CGSize(width: 600, height: 400))
        XCTAssertEqual(t.tx, 600 - 800 - 8, "a wide content pans to its right edge, and no further")
        XCTAssertEqual(t.ty, 6, "a short content stays at the top")
        t.tx = -50
        t.clamp(content: CGSize(width: 100, height: 100), in: CGSize(width: 600, height: 400))
        XCTAssertEqual(t.tx, 8, "a narrow content starts at 8")
    }
}
