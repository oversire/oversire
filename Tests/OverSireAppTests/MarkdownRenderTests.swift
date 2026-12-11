import XCTest
import OverSireTestKit
@testable import OverSireApp

// The page of MarkdownView with the scripts of assets/markdown: Mermaid diagrams and the folded Technical plan.
@MainActor
final class MarkdownRenderTests: XCTestCase {
    private static let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("assets/markdown")

    private func rendered(_ text: String, until js: String) async -> MarkdownView {
        let v = MarkdownView(width: 600, assets: Self.assets)
        v.show(text, mode: .rendered)
        let ok = await Wait.until(timeout: .seconds(10)) { await v.evaluate(js) as? Bool == true }
        XCTAssertTrue(ok, "The page did not reach: \(js)")
        return v
    }

    func testMermaidFenceDrawsSVG() async {
        let v = await rendered("# T\n\n```mermaid\nflowchart LR\n  A[One] --> B[Two]\n```\n",
                               until: "!!document.querySelector('.mm-body svg')")
        let n = await v.evaluate("document.querySelectorAll('.mm-body svg').length") as? Int
        XCTAssertEqual(n, 1)
        let code = await v.evaluate("document.querySelectorAll('pre.hljs').length") as? Int
        XCTAssertEqual(code, 0, "The fence is not a code block")
    }

    func testMermaidErrorShowsSource() async {
        let v = await rendered("```mermaid\nflowchart LR\n  A --> B\n  B ->> C\n```\n",
                               until: "!!document.querySelector('.mm-failed')")
        let text = await v.evaluate("document.querySelector('.mm-err').textContent") as? String
        XCTAssertEqual(text, "The diagram has an error on line 3. The source shows instead.")
        let bad = await v.evaluate("document.querySelector('.mm-bad').textContent") as? String
        XCTAssertEqual(bad, "3  B ->> C")
    }

    func testTechnicalPlanFolds() async {
        let body = """
        ## Overview

        Short.

        ---

        ## Technical plan

        ### Changes

        - Changed: one
        - New: two

        ### Tests

        - `TestA`: a case.

        ## Original request

        Old text.
        """
        let v = await rendered(body, until: "!!document.querySelector('details.plan')")
        let open = await v.evaluate("document.querySelector('details.plan').open") as? Bool
        XCTAssertEqual(open, false)
        let count = await v.evaluate("document.querySelector('.plan-count').textContent") as? String
        XCTAssertEqual(count, "2 changes · 1 test")
        let outside = await v.evaluate("document.querySelector('#root > h2:last-of-type').textContent") as? String
        XCTAssertEqual(outside, "Original request", "The fold ends at the next h2")
    }

    func testNoPlanHeadingNoFold() async {
        let v = await rendered("## Changes\n\n- one\n", until: "!!document.querySelector('#root h2')")
        let n = await v.evaluate("document.querySelectorAll('details').length") as? Int
        XCTAssertEqual(n, 0)
    }
}
