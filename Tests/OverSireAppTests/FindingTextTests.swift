import OverSireCore
import XCTest
@testable import OverSireApp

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
