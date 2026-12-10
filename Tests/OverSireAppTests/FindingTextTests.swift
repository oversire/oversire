import OverSireCore
import XCTest
@testable import OverSireApp

final class FindingTextTests: XCTestCase {
    private func ranked() throws -> VerifyFinding { try verifyFixture(VerifyFinding.self, "verify-finding", "ranked-in-progress") }

    private var review: ProjectReview {
        ProjectReview(project: "TREBI", mode: .local, effective: .local, detected: "", root: nil, repos: [], merge: .squash, shipMerges: true,
                      cleanup: true, line: "- Review: in OverSire. Ship merges locally. No push.")
    }

    func testItemBodyHasEvidenceReviewLineAndShowCommand() throws {
        let f = try ranked()
        let body = FindingText.itemBody(f, review: review)
        XCTAssertTrue(body.contains("## Evidence"))
        for r in f.evidence.runs ?? [] { XCTAssertTrue(body.contains(r.url), r.url) }
        XCTAssertTrue(body.contains("- Review: in OverSire. Ship merges locally. No push."))
        XCTAssertTrue(body.contains("Read the finding with `oversire verify findings show \(f.id) --json`."))
        XCTAssertTrue(body.contains("proposed, not checked"))
        XCTAssertTrue(body.contains("## Why, from the AI"))
        XCTAssertTrue(body.contains("1. "), "the steps are a list")
        XCTAssertEqual(FindingText.itemTitle(f), "Fix CI waste: \(f.title) (\(f.repo))")
    }

    func testMarkdownHasNoLogText() throws {
        var f = try ranked()
        f.evidence.note = "median 6.5 min"
        let md = FindingText.markdown(f)
        XCTAssertTrue(md.hasPrefix("# Finding: \(f.title)"))
        XCTAssertTrue(md.contains("median 6.5 min"))
        XCTAssertFalse(md.contains("##[error]"))
        XCTAssertFalse(md.contains("oversire verify findings show"), "the assistant reads the finding itself")
        XCTAssertLessThan(md.count, 4000, "summaries only")
    }
}

final class FindingPromptTests: XCTestCase {
    static let detectors = ["passedInputs", "doubleTrigger", "staleRuns", "noTimeout", "coldBuild", "releaseTestsAgain", "fanOut", "flaky",
                            "reruns", "pushBeforePass", "machineSetup", "mapError"]

    func testEveryDetectorHasTemplate() throws {
        var f = try verifyFixture(VerifyFinding.self, "verify-finding", "ranked-in-progress")
        XCTAssertNotNil(FindingPrompt.templates["default"])
        for d in Self.detectors + ["somethingNew"] {
            if d != "somethingNew" { XCTAssertNotNil(FindingPrompt.templates[d], d) }
            f.detector = d
            f.diff = nil
            let t = FindingPrompt.text(f, item: "TREBI-412", review: nil)
            XCTAssertNil(t.range(of: #"\{[a-z]+\}"#, options: .regularExpression), "\(d): \(t)")
            XCTAssertTrue(t.contains("oversire verify --"), d)
            XCTAssertTrue(t.contains("Change only the CI or setup files"), d)
            XCTAssertTrue(t.contains("Item: TREBI-412"), d)
        }
    }

    func testNoTimeoutTemplateUsesP90() throws {
        var f = try verifyFixture(VerifyFinding.self, "verify-finding", "ranked-in-progress")
        f.detector = "noTimeout"
        f.evidence.note = "median 6.5 min, p90 7.5 min"
        f.workflow = nil
        f.subject = ".github/workflows/release.yml"
        let t = FindingPrompt.text(f, item: nil, review: nil)
        XCTAssertTrue(t.hasPrefix("Add `timeout-minutes` to each job of .github/workflows/release.yml in \(f.repo). Use 3x the p90 of the evidence"))
        XCTAssertTrue(t.contains("p90 7.5 min"))
        XCTAssertFalse(t.contains("Item:"), "no item yet")
    }
}
