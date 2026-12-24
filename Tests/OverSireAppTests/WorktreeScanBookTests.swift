import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

final class WorktreeScanBookTests: XCTestCase {
    private func book(_ rig: EpicRig, _ src: FakeWorktreeSource) async -> WorktreeScanBook {
        await MainActor.run {
            WorktreeScanBook(sources: { [src] }, bindings: rig.d.bindings)
        }
    }

    private func info(_ path: String, repo: String = "/w/app", uncommitted: Int = 1) -> WorktreeInfo {
        WorktreeInfo(path: path, repo: repo, branch: "quick", base: "main", uncommitted: uncommitted)
    }

    func testAWorktreeInsideABoundFolderIsNotUnlinked() async throws {
        let rig = try await EpicRig()
        await MainActor.run {
            rig.d.bindings.seed(WorktreeBinding(key: "X-1", machine: "mbp", root: "/w", group: ".wt/x-1"))
        }
        let src = FakeWorktreeSource(machine: "mbp", [info("/w/.wt/x-1/app"), info("/w/.claude/worktrees/quick"),
                                                      info("/w/.claude/worktrees/clean", uncommitted: 0)])
        let b = await book(rig, src)
        await b.refresh()
        let paths = await MainActor.run { b.unlinked.map(\.info.path) }
        XCTAssertEqual(paths, ["/w/.claude/worktrees/quick"])
    }

    func testTheStateSumsTheReposOfTheGroup() async throws {
        let rig = try await EpicRig()
        let bind = WorktreeBinding(key: "X-1", machine: "mbp", root: "/w", group: ".wt/x-1")
        let src = FakeWorktreeSource(machine: "mbp", [info("/w/.wt/x-1/app", uncommitted: 2), info("/w/.wt/x-1/cli", repo: "/w/cli", uncommitted: 3)])
        let b = await book(rig, src)
        await b.refresh()
        let (s, none) = await MainActor.run {
            (b.state(of: bind), b.state(of: WorktreeBinding(key: "X-2", machine: "mbp", root: "/w", group: ".wt/x-2")))
        }
        XCTAssertEqual(s?.uncommitted, 5)
        XCTAssertEqual(s?.exists, true)
        XCTAssertEqual(none?.exists, false)
    }

    func testTheLinkFolderIsTheGroupWhenTwoReposShareTheParent() {
        let all = [info("/w/.claude/quick/app"), info("/w/.claude/quick/cli", repo: "/w/cli"),
                   info("/w/.claude/worktrees/a"), info("/w/.claude/worktrees/b")]
        XCTAssertEqual(WorktreeScanBook.groupDir(all[0], in: all), "/w/.claude/quick")
        XCTAssertEqual(WorktreeScanBook.groupDir(all[2], in: all), "/w/.claude/worktrees/a")
    }

    func testAnOldDaemonIsMarked() async throws {
        let rig = try await EpicRig()
        let src = FakeWorktreeSource(machine: "mini")
        src.failure = ProviderError.notFound
        let b = await book(rig, src)
        await b.refresh()
        let old = await MainActor.run { b.old }
        XCTAssertEqual(old, ["mini"])
    }
}
