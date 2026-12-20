import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class HomePageTests: XCTestCase {
    private func texts(_ v: NSView) -> [String] {
        (v as? NSTextField).map { [$0.stringValue] } ?? v.subviews.flatMap(texts)
    }

    private func built(_ page: Page) -> [NSView] { PageSection.flatten(page.sections() ?? []).map { $0.make() } }

    func testMovingNowShowsAPlannedLimit() {
        let data = TestAppData()
        let now = Date()
        let resumeAt = now.addingTimeInterval(14 * 60 + 20)
        let resetsAt = resumeAt.addingTimeInterval(-60)
        data.agentIndex.seed("OVERSIRE-1036", AgentSession(
            phase: .limited, since: now, paneKey: "s-1", repo: "oversire",
            limit: .init(provider: "zai-coding-plan", code: "1308", resetsAt: resetsAt, resume: .planned,
                         resumeAt: resumeAt, inRow: 0, cap: 3), machine: "mbp"))
        let all = built(HomePage(.home, data: data, router: Router())).flatMap(texts)
        let want = "Limited · resets \(clockFmt.string(from: resetsAt)) · resumes \(clockFmt.string(from: resumeAt))"
        XCTAssertTrue(all.contains { $0.contains(want) }, "missing \(want) in \(all)")
        XCTAssertTrue(all.contains("in 14m"), "missing the countdown in \(all)")
    }
}
