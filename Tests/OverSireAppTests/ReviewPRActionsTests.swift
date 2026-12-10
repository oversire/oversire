import OverSireAssistant
import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

// OVERSIRE-617
final class ReviewPRActionsTests: XCTestCase {
    private var saved = ProjectsConfig()

    override func setUp() { saved = PROJECTS_CFG }
    override func tearDown() { PROJECTS_CFG = saved }

    private struct Rig {
        let rig: EpicRig
        let host: FakeCodeHost
        let actions: ReviewPRActions

        func call(_ id: String, _ args: [String: JSONValue], caller: ActionCaller = .cli(agent: "codex s1")) async -> ActionResult {
            let spec = actions.specs.first { $0.id == id }!
            return await spec.perform(ActionArgs(.object(args), caller: caller))
        }

        func item() async -> Item? { await MainActor.run { rig.d.projectStore.item(key: "FAKE-1")?.item } }
    }

    private func make(github: [String] = ["fake/app"], review: ProjectReviewSettings = ProjectReviewSettings(), prs: [ReviewPR] = []) async throws -> Rig {
        var l = ProjectLocalSettings()
        l.github = github
        l.review = review
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let host = FakeCodeHost()
        let ref = host.repo
        let actions = ReviewPRActions(link: ActionLink(rig.d), host: { _ in (host, ref) }, prs: { _ in prs })
        return Rig(rig: rig, host: host, actions: actions)
    }

    private func open(_ extra: [String: JSONValue] = [:]) -> [String: JSONValue] {
        ["key": .string("FAKE-1"), "remote": .string("git@github.com:fake/app.git"), "folder": .string("app"), "branch": .string("FAKE-1/work"),
         "title": .string("Add the work"), "body": .string("The body."), "headSha": .string("abc123")].merging(extra) { $1 }
    }

    func testOpensANewPR() async throws {
        let r = try await make()
        let res = await r.call("review.openPR", open())
        guard case .ok(let summary, let data, _) = res else { return XCTFail("\(res)") }
        XCTAssertTrue(summary.hasPrefix("PR #2 is open"), summary)
        XCTAssertEqual(r.host.opened.count, 1)
        XCTAssertEqual(r.host.opened.first?.head, "FAKE-1/work")
        XCTAssertEqual(r.host.opened.first?.base, nil, "no base set: the host picks its default")
        XCTAssertEqual(data?["number"]?.int, 2)
        XCTAssertEqual(data?["state"]?.string, "open")
        XCTAssertEqual(data?["repo"]?.string, "fake/app")

        let row = await r.rig.row(.prOpened)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        let link = await r.rig.row(.itemLinkAdded)
        XCTAssertEqual(link?.payload?["title"], .string("PR #2"))
        XCTAssertEqual(r.rig.fake.addedLinks.count, 1)
        let status = await r.item()?.statusOptionId
        XCTAssertEqual(status, "s-review", "the item is In review")
    }

    func testTheBaseComesFromTheSetting() async throws {
        var s = ProjectReviewSettings()
        s.bases = ["app": "dev"]
        let r = try await make(review: s)
        _ = await r.call("review.openPR", open())
        XCTAssertEqual(r.host.opened.first?.base, "dev")
        let other = await r.call("review.openPR", open(["branch": .string("FAKE-1/two"), "base": .string("next")]))
        guard case .ok = other else { return XCTFail("\(other)") }
        XCTAssertEqual(r.host.opened.last?.base, "next", "the arg wins")
    }

    func testUpdatesTheOpenPR() async throws {
        let r = try await make()
        _ = await r.call("review.openPR", open())
        let again = await r.call("review.openPR", open(["title": .string("New title"), "headSha": .string("def456")]))
        guard case .ok(_, let data, _) = again else { return XCTFail("\(again)") }
        XCTAssertEqual(r.host.opened.count, 1, "no second PR")
        XCTAssertEqual(r.host.updated.map(\.number), [2])
        XCTAssertEqual(r.host.updated.first?.draft.title, "New title")
        XCTAssertEqual(data?["number"]?.int, 2)
        let row = await r.rig.row(.prUpdated)
        XCTAssertNotNil(row)
        XCTAssertEqual(r.rig.fake.addedLinks.count, 1, "the link is added once")
    }

    // OVERSIRE-644
    func testOpenKeepsThePushedHead() async throws {
        let r = try await make()
        let res = await r.call("review.openPR", open())
        guard case .ok(_, let data, _) = res else { return XCTFail("\(res)") }
        XCTAssertEqual(data?["headSha"]?.string, "abc123", "GitHub answers with head fake2, the push is abc123")
        let again = await r.call("review.openPR", open(["headSha": .string("def456")]))
        guard case .ok(_, let next, _) = again else { return XCTFail("\(again)") }
        XCTAssertEqual(next?["headSha"]?.string, "def456", "the update answer keeps the old head")
    }

    func testOpenGivesTheMergedPRWithTheSameHead() async throws {
        let r = try await make()
        _ = await r.call("review.openPR", open(["headSha": .string("fake2")]))
        try await r.host.perform(.merge(.merge), on: ChangeRef(repo: r.host.repo, number: 2, url: r.host.repo.url))
        let links = r.rig.fake.addedLinks.count
        let res = await r.call("review.openPR", open(["headSha": .string("fake2")]))
        guard case .ok(let summary, let data, _) = res else { return XCTFail("\(res)") }
        XCTAssertEqual(summary, "PR #2 of fake/app is merged already.")
        XCTAssertEqual(data?["number"]?.int, 2)
        XCTAssertEqual(data?["state"]?.string, "merged")
        XCTAssertEqual(r.host.opened.count, 1, "no new PR")
        XCTAssertEqual(r.host.updated.count, 0)
        XCTAssertEqual(r.rig.fake.addedLinks.count, links, "no new link")
    }

    func testOpenMakesANewPRAfterAMergedPRWithAnOtherHead() async throws {
        let r = try await make()
        _ = await r.call("review.openPR", open(["headSha": .string("fake2")]))
        try await r.host.perform(.merge(.merge), on: ChangeRef(repo: r.host.repo, number: 2, url: r.host.repo.url))
        let res = await r.call("review.openPR", open(["headSha": .string("new777")]))
        guard case .ok(let summary, let data, _) = res else { return XCTFail("\(res)") }
        XCTAssertTrue(summary.hasPrefix("PR #3 is open"), summary)
        XCTAssertEqual(data?["state"]?.string, "open")
        XCTAssertEqual(data?["headSha"]?.string, "new777")
        XCTAssertEqual(r.host.opened.count, 2)
    }

    func testUntrackedRepoIsNotAllowed() async throws {
        let r = try await make(github: [])
        let res = await r.call("review.openPR", open())
        XCTAssertEqual(res, .notAllowed("Add fake/app in Project settings › Links › GitHub, or run: oversire project links FAKE --add fake/app"))
        XCTAssertEqual(r.host.opened.count, 0)
        let owner = try await make(github: ["Fake"])
        let ok = await owner.call("review.openPR", open())
        guard case .ok = ok else { return XCTFail("an owner entry covers its repos: \(ok)") }
    }

    func testRefusesAnUnknownItem() async throws {
        let r = try await make()
        let res = await r.call("review.openPR", open(["key": .string("FAKE-99")]))
        XCTAssertEqual(res, .notAllowed("OverSire has no loaded item FAKE-99."))
    }

    // MARK: Merge

    private func opened(_ r: Rig, base: String = "main") async throws -> (pr: ReviewPR, change: ChangeRequest) {
        let c = try await r.host.open(r.host.repo, ChangeDraft(head: "FAKE-1/work", base: base, title: "T", body: "B"))
        let pr = ReviewPR(repo: "fake/app", folder: "app", number: c.number, url: c.url, branch: "FAKE-1/work", base: base, headSha: c.headSha ?? "")
        return (pr, c)
    }

    private func merge(_ pr: ReviewPR, sha: String? = nil, _ extra: [String: JSONValue] = [:]) -> [String: JSONValue] {
        ["key": .string("FAKE-1"), "repo": .string(pr.repo), "number": .int(pr.number), "headSha": .string(sha ?? pr.headSha)].merging(extra) { $1 }
    }

    private func makeWithPR(review: ProjectReviewSettings = ProjectReviewSettings()) async throws -> (Rig, ReviewPR) {
        let probe = try await make(review: review)
        let first = try await opened(probe)
        let r = Rig(rig: probe.rig, host: probe.host,
                    actions: ReviewPRActions(link: ActionLink(probe.rig.d), host: { _ in (probe.host, probe.host.repo) }, prs: { _ in [first.pr] }))
        return (r, first.pr)
    }

    func testMergeUsesTheMethodOfTheProject() async throws {
        var s = ProjectReviewSettings()
        s.merge = .rebase
        let (r, pr) = try await makeWithPR(review: s)
        await MainActor.run { r.rig.d.prLanding.mayAct = { true } }
        let res = await r.call("review.mergePR", merge(pr))
        guard case .ok(let summary, let data, _) = res else { return XCTFail("\(res)") }
        XCTAssertEqual(summary, "PR #2 of fake/app is merged (rebase).")
        XCTAssertEqual(r.host.performed.map(\.0), [.merge(.rebase)])
        XCTAssertEqual(data?["merged"]?.bool, true)
        XCTAssertEqual(data?["done"]?.bool, true)
        let row = await r.rig.row(.prMerged)
        XCTAssertEqual(row?.actorType, .agent)
        let status = await r.item()?.statusOptionId
        XCTAssertEqual(status, "s-done")

        let (r2, pr2) = try await makeWithPR(review: s)
        _ = await r2.call("review.mergePR", merge(pr2, ["method": .string("merge")]))
        XCTAssertEqual(r2.host.performed.map(\.0), [.merge(.merge)], "the arg wins")
    }

    func testMergeRefusedWhenShipMergesIsOff() async throws {
        var s = ProjectReviewSettings()
        s.shipMerges = false
        let (r, pr) = try await makeWithPR(review: s)
        let agent = await r.call("review.mergePR", merge(pr))
        guard case .notAllowed(let m) = agent else { return XCTFail("\(agent)") }
        XCTAssertTrue(m.contains("A person merges PR #2 on GitHub."), m)
        XCTAssertEqual(r.host.performed.count, 0)
        let human = await r.call("review.mergePR", merge(pr), caller: .user)
        guard case .ok = human else { return XCTFail("a person may merge: \(human)") }
        XCTAssertEqual(r.host.performed.count, 1)
    }

    func testMergeRefusedWhenTheHeadMoved() async throws {
        let (r, pr) = try await makeWithPR()
        let res = await r.call("review.mergePR", merge(pr, sha: "zzz9999999"))
        XCTAssertEqual(res, .failed("The PR head moved: GitHub has fake2, the review has zzz9999. Run oversire review ready again."))
        XCTAssertEqual(r.host.performed.count, 0)
    }

    func testMergeOfAMergedPRFails() async throws {
        let (r, pr) = try await makeWithPR()
        _ = await r.call("review.mergePR", merge(pr))
        let again = await r.call("review.mergePR", merge(pr))
        XCTAssertEqual(again, .failed("PR #2 of fake/app is merged already."))
        XCTAssertEqual(r.host.performed.count, 1)
    }

    func testMergeNeedsAKnownPR() async throws {
        let r = try await make()
        let pr = ReviewPR(repo: "fake/app", number: 9, url: "u", branch: "b", base: "main", headSha: "x")
        let res = await r.call("review.mergePR", merge(pr))
        XCTAssertEqual(res, .failed("OverSire does not know PR #9. Run oversire review ready first."))
    }
}
