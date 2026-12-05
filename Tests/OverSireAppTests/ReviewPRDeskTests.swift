import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The desk of a merged pull request review reads the files from the code host (OVERSIRE-676).
@MainActor
final class ReviewPRDeskTests: XCTestCase {
    private let pr = ReviewPR(repo: "ada/app", folder: "app", number: 7, url: "https://github.com/ada/app/pull/7", branch: "fritz-22", base: "main",
                              headSha: "abc", state: .merged)
    private let patch = "@@ -1,2 +1,3 @@\n a\n-b\n+c\n+d"

    private func summary(_ state: ReviewState = .merged) -> ReviewSummary {
        ReviewSummary(key: "FRITZ-22", kind: .code, machine: "mba", state: state, root: "/src", updatedAt: Date(), mode: .pr,
                      prs: [pr], mergedAt: Date(timeIntervalSince1970: 1_793_000_000))
    }

    private func files() -> [ChangeFile] {
        [ChangeFile(path: "a.go", status: .modified, added: 2, removed: 1, patch: patch),
         ChangeFile(path: "logo.png", status: .added, added: 0, removed: 0, binary: true)]
    }

    func testMergedPRReadsFilesFromCodeHost() async throws {
        let asked = Asked()
        let daemon = FakeReviewSource(machine: "mba")
        for withDaemon in [true, false] {
            let desk = ReviewDesk(summary: summary(), source: withDaemon ? daemon : nil, tracker: nil)
            desk.prFiles = { p in
                await asked.add(p.number)
                return self.files()
            }
            await desk.load()
            XCTAssertEqual(desk.files.map(\.id), ["app/a.go", "app/logo.png"])
            XCTAssertEqual(desk.files.map(\.added), [2, 0])
            XCTAssertEqual(desk.file, "app/a.go")
            await desk.diff(desk.files[0])
            let d = try XCTUnwrap(desk.shownDiff(desk.files[0]))
            XCTAssertEqual(d.hunks.first?.lines.map(\.kind), [.ctx, .del, .add, .add])
            await desk.diff(desk.files[1])
            XCTAssertTrue(try XCTUnwrap(desk.shownDiff(desk.files[1])).binary)
        }
        let n = await asked.numbers
        XCTAssertEqual(n, [7, 7])
        XCTAssertFalse(daemon.calls.contains { $0.hasPrefix("diff") }, "the daemon gets no diff call")
    }

    func testTheDaemonGivesCommentsAndRounds() async {
        let daemon = FakeReviewSource(machine: "mba")
        let c = ReviewComment(id: "c_1", key: "FRITZ-22", round: 1, state: .answered, anchor: .code(repo: "app", path: "a.go", line: 2, side: .new),
                              text: "Why?", reply: "Because.", createdAt: Date(), answeredAt: Date())
        let round = ReviewRound(n: 1, verdict: .requestChanges, count: 1, submittedAt: Date(), delivery: .sent, deliveredAt: Date(), answeredAt: Date())
        daemon.seed([ReviewDetail(summary: summary(), comments: [c], rounds: [round])])
        let desk = ReviewDesk(summary: summary(), source: daemon, tracker: nil)
        desk.prFiles = { _ in self.files() }
        await desk.load()
        XCTAssertEqual(desk.comments.map(\.id), ["c_1"])
        XCTAssertEqual(desk.rounds.count, 1)
        XCTAssertEqual(desk.files.count, 2, "the files come from GitHub, not from the daemon")
    }

    func testAnOpenPRDeskKeepsTheDaemonPath() async {
        let daemon = FakeReviewSource(machine: "mba")
        daemon.seed([ReviewDetail(summary: summary(.ready), files: [ReviewFile(repo: "app", path: "z.go", status: .modified, added: 1, removed: 0)])])
        let desk = ReviewDesk(summary: summary(.ready), source: daemon, tracker: nil)
        desk.prFiles = { _ in XCTFail("an open review does not read GitHub"); return [] }
        await desk.load()
        XCTAssertEqual(desk.files.map(\.path), ["z.go"])
    }

    func testAFailedReadShowsTheError() async {
        let desk = ReviewDesk(summary: summary(), source: nil, tracker: nil, schedule: { _, _ in })
        desk.prFiles = { _ in throw ProviderError.rateLimited(retryAfter: nil) }
        await desk.load()
        XCTAssertTrue(desk.review.state.didFail)
    }

    func testBookMakesADeskForAMergedPRWithNoDaemon() {
        let book = ReviewBook(sources: { [] })
        XCTAssertNotNil(book.desk(summary()), "a merged pull request needs no daemon")
        XCTAssertNil(book.desk(ReviewSummary(key: "FRITZ-23", kind: .code, machine: "mba", state: .ready, root: "/src", updatedAt: Date(), mode: .pr)),
                     "an open review needs its daemon")
    }

    func testPrFilesUseTheFolderOrTheRepoName() {
        var p = pr
        p.folder = nil
        XCTAssertEqual(ReviewDesk.prFiles(p, files()).map(\.0.repo), ["app", "app"])
        p.folder = "app-2"
        XCTAssertEqual(ReviewDesk.prFiles(p, files()).map(\.0.id), ["app-2/a.go", "app-2/logo.png"])
    }
}

private actor Asked {
    private(set) var numbers: [Int] = []
    func add(_ n: Int) { numbers.append(n) }
}
