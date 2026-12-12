import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

// OVERSIRE-617
final class ReviewModeDetectTests: XCTestCase {
    // OVERSIRE-826
    func testHomeReviewFromAnswer() {
        let r = ProjectReview(project: "SLING", mode: .pr, effective: .pr, detected: "d", root: "/w", line: "l")
        let update = "Update OverSire on mbp to use this."
        XCTAssertEqual(HomeReview.from(.ok(summary: "l", data: ProjectActions.reviewData(r)), home: "mbp"), .loaded(r))
        XCTAssertEqual(HomeReview.from(.ok(summary: "l"), home: "mbp"), .failed(update))
        XCTAssertEqual(HomeReview.from(.ok(summary: "l", data: .object(["x": .int(1)])), home: "mbp"), .failed(update))
        XCTAssertEqual(HomeReview.from(.failed("mbp is offline. Try again when it is back."), home: "mbp"), .failed("mbp is offline. Try again when it is back."))
        XCTAssertEqual(HomeReview.from(.notAllowed(update), home: "mbp"), .failed(update))
    }

    func testChangeArgs() {
        XCTAssertEqual(ReviewChange(mode: .pr).args(project: "SLING"), ["project": .string("SLING"), "mode": .string("pr")])
        let all = ReviewChange(mode: .local, bases: ["w": "dev"], merge: .rebase, shipMerges: false, cleanup: true).args(project: "SLING")
        XCTAssertEqual(all, ["project": .string("SLING"), "mode": .string("local"), "bases": .object(["w": .string("dev")]),
                             "merge": .string("rebase"), "shipMerges": .bool(false), "cleanup": .bool(true)])
        XCTAssertEqual(ReviewChange().args(project: "SLING"), ["project": .string("SLING")])
    }

    func testGitRootIsPR() {
        let d = ReviewModeDetect.detect(root: "/w/app", exists: { $0 == "/w/app" || $0 == "/w/app/.git" })
        XCTAssertEqual(d.mode, .pr)
        XCTAssertEqual(d.reason, "The workspace folder is one git repo.")
    }

    func testGitFileIsPR() {
        // A worktree has a .git file, not a folder. exists() accepts both.
        let d = ReviewModeDetect.detect(root: "/w/app", exists: { ["/w/app", "/w/app/.git"].contains($0) })
        XCTAssertEqual(d.mode, .pr)
    }

    func testManyReposIsLocal() {
        let d = ReviewModeDetect.detect(root: "/w", exists: { $0 == "/w" })
        XCTAssertEqual(d.mode, .local)
        XCTAssertEqual(d.reason, "The workspace folder holds many repos.")
    }

    func testMissingRoot() {
        XCTAssertNil(ReviewModeDetect.detect(root: nil, exists: { _ in true }).mode)
        XCTAssertEqual(ReviewModeDetect.detect(root: nil, exists: { _ in true }).reason, ReviewModeDetect.noRoot)
        let gone = ReviewModeDetect.detect(root: "/nope", exists: { _ in false })
        XCTAssertEqual(gone.mode, .local)
        XCTAssertEqual(gone.reason, "The workspace folder is not on this Mac.")
    }
}

/// A config with one project and a fake disk.
struct ReviewRig {
    let project = ProjectSummary(ref: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "OVERSIRE"),
                                 identifier: "OVERSIRE", title: "OverSire", url: "", closed: false)
    var config = ProjectsConfig()
    /// Git folders by path, with their owner/name.
    var gits: [String: String] = [:]
    var children: [String: [String]] = [:]

    init(root: String?, mode: ReviewModeChoice = .auto, bases: [String: String] = [:], merge: MergeMethod = .squash, shipMerges: Bool = true) {
        var l = ProjectLocalSettings()
        l.orcaRoot = root
        l.review.mode = mode
        l.review.bases = bases
        l.review.merge = merge
        l.review.shipMerges = shipMerges
        config.setLocal("OVERSIRE", l)
    }

    var files: ReviewFiles {
        let gits = gits, children = children
        return ReviewFiles(exists: { p in p == "/w" || p == "/w/app" || gits.keys.contains { $0 == p || $0 + "/.git" == p } },
                           children: { children[$0] ?? [] }, repo: { gits[$0] ?? "" })
    }

    func review(defaults: [String: String] = [:]) -> ProjectReview { config.review(of: project, githubDefaults: defaults, files: files) }
}

final class ReviewLineTests: XCTestCase {
    func testPRLine() {
        var rig = ReviewRig(root: "/w/app", bases: ["app": "main"])
        rig.gits = ["/w/app": "oversire/app"]
        let r = rig.review()
        XCTAssertEqual(r.effective, .pr)
        XCTAssertEqual(r.line, "- Review: pull request. Base: main. Merge: squash. Ship merges: yes.")
    }

    func testLocalLine() {
        let rig = ReviewRig(root: "/w", mode: .local)
        XCTAssertEqual(rig.review().line, "- Review: in OverSire. Ship merges locally. No push.")
    }

    func testUnknownLine() {
        let r = ReviewRig(root: nil).review()
        XCTAssertEqual(r.effective, .unknown)
        XCTAssertEqual(r.line, "- Review: unknown. Set the workspace folder in Project settings › Links, or run: oversire project links --root DIR.")
    }

    func testManyBasesAndTheDefault() {
        var rig = ReviewRig(root: "/w", mode: .pr, bases: ["oversire": "main", "cli": "dev"], merge: .rebase, shipMerges: false)
        rig.gits = ["/w/oversire": "o/oversire", "/w/cli": "o/cli"]
        rig.children = ["/w": ["oversire", "cli"]]
        XCTAssertEqual(rig.review().line, "- Review: pull request. Base: oversire main, cli dev. Merge: rebase. Ship merges: no.")

        var one = ReviewRig(root: "/w/app", mode: .pr)
        one.gits = ["/w/app": "o/app"]
        XCTAssertTrue(one.review(defaults: ["o/app": "trunk"]).line.contains("Base: trunk."))
        XCTAssertTrue(one.review().line.contains("Base: GitHub default."))
    }

    func testAutoReadsTheFolder() {
        var rig = ReviewRig(root: "/w/app")
        rig.gits = ["/w/app": "o/app"]
        XCTAssertEqual(rig.review().effective, .pr)
        XCTAssertEqual(ReviewRig(root: "/w").review().effective, .local)
    }
}

final class ReviewFlowTests: XCTestCase {
    func testShipMergesOff() {
        var on = ReviewRig(root: "/w/app", mode: .pr)
        on.gits = ["/w/app": "o/app"]
        var off = ReviewRig(root: "/w/app", mode: .pr, shipMerges: false)
        off.gits = on.gits
        let a = ReviewFlow.steps(on.review()), b = ReviewFlow.steps(off.review())
        XCTAssertEqual(a.count, 3)
        XCTAssertTrue(a[1].text.contains("merges the PR with squash"))
        XCTAssertTrue(b[1].text.hasSuffix("A person merges."))
        XCTAssertFalse(b[1].text.contains("merges the PR with"))
    }

    func testLocalSteps() {
        let steps = ReviewFlow.steps(ReviewRig(root: "/w", mode: .local).review())
        XCTAssertEqual(steps.map(\.title), ["oversire review ready", "ship", "after the merge"])
        XCTAssertTrue(steps[0].text.contains("Nothing is pushed"))
    }
}

final class ProjectMatchTests: XCTestCase {
    private func summary(_ k: String) -> ProjectSummary {
        ProjectSummary(ref: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: k, key: k),
                       identifier: k, title: k, url: "", closed: false)
    }

    private func config(_ roots: [String: String]) -> ProjectsConfig {
        var c = ProjectsConfig()
        for (k, r) in roots {
            var l = ProjectLocalSettings()
            l.orcaRoot = r
            c.setLocal(k, l)
        }
        return c
    }

    func testKeyWins() {
        let ps = [summary("SLING"), summary("OVERSIRE")]
        let c = config(["SLING": "/w/sling"])
        let p = ProjectMatch.forReview(project: nil, key: "OVERSIRE-12", dirs: ["/w/sling"], config: c, projects: ps)
        XCTAssertEqual(p?.identifier, "OVERSIRE")
        XCTAssertEqual(ProjectMatch.forReview(project: "sling", key: "OVERSIRE-12", dirs: [], config: c, projects: ps)?.identifier, "SLING")
    }

    func testLongestRootWins() {
        let ps = [summary("A"), summary("B")]
        let c = config(["A": "/w", "B": "/w/b"])
        XCTAssertEqual(ProjectMatch.forReview(project: nil, key: nil, dirs: ["/w/b/cli"], config: c, projects: ps)?.identifier, "B")
        XCTAssertEqual(ProjectMatch.forReview(project: nil, key: nil, dirs: ["/w/other"], config: c, projects: ps)?.identifier, "A")
        XCTAssertNil(ProjectMatch.forReview(project: nil, key: nil, dirs: ["/x"], config: c, projects: ps))
    }

    func testTildeAndTrailingSlash() {
        let ps = [summary("A")]
        let c = config(["A": "~/w/a/"])
        let dir = NSHomeDirectory() + "/w/a/cli"
        XCTAssertEqual(ProjectMatch.forReview(project: nil, key: nil, dirs: [dir], config: c, projects: ps)?.identifier, "A")
    }

    func testTieIsNil() {
        let ps = [summary("A"), summary("B")]
        let c = config(["A": "/w/x", "B": "/w/x"])
        XCTAssertNil(ProjectMatch.forReview(project: nil, key: nil, dirs: ["/w/x"], config: c, projects: ps))
    }

    func testPrefixIsNotAMatch() {
        let ps = [summary("A")]
        XCTAssertNil(ProjectMatch.forReview(project: nil, key: nil, dirs: ["/w/abc"], config: config(["A": "/w/a"]), projects: ps))
    }
}
