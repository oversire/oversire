import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

private extension ActionResult {
    var data: JSONValue? { if case .ok(_, let d) = self { return d }; return nil }
}

final class RunbookActionsTests: XCTestCase {
    private let summary = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "SLING"),
                                         identifier: "SLING", title: "Sling", url: "", closed: false)
    private var saved = ProjectsConfig()
    private var d: TestAppData!
    private var rt: FakeRuntime!
    private var book: RunbookBook!
    private var actions: RunbookActions!

    override func setUp() {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-max", cli: "claude")
        cfg.runtime.runbooks = cfg.runtime.oldRunbooks
        cfg.setOrcaRoot(summary, "/src/sling")
        PROJECTS_CFG = cfg
        d = TestAppData()
        let items = (1...2).map { n in
            Item(id: "i\(n)", key: "SLING-\(n)", title: "Item \(n)", url: "https://app.plane.so/ocral/browse/SLING-\(n)/", statusOptionId: "s1", fields: [:],
                 assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        d.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted")],
                                            items: items, fetchedAt: Date()))
        let rt = FakeRuntime()
        self.rt = rt
        book = RunbookBook(runtime: { rt }, bus: d.bus)
        var a = RunbookActions(link: ActionLink(d))
        a.runtime = { rt }
        a.book = book
        actions = a
    }

    override func tearDown() { PROJECTS_CFG = saved }

    private func call(_ id: String, _ args: [String: JSONValue] = [:], as caller: ActionCaller = .user) async -> ActionResult {
        guard let s = actions.specs.first(where: { $0.id == id }) else { XCTFail("no action \(id)"); return .failed("") }
        return await s.perform!(ActionArgs(.object(args), caller: caller))
    }

    private func refused(_ r: ActionResult) -> String? { if case .notAllowed(let m) = r { return m }; return nil }

    private func expectRefused(_ id: String, _ args: [String: JSONValue], _ text: String, line: UInt = #line) async {
        let r = await call(id, args)
        XCTAssertEqual(refused(r), text, line: line)
    }

    private func expectRefused(_ id: String, _ text: String, line: UInt = #line) async { await expectRefused(id, [:], text, line: line) }

    // MARK: Runs

    func testStartAndDriveARun() async throws {
        let started = await call("runbook.start", ["key": .string("SLING-1"), "id": .string("small")])
        XCTAssertEqual(started.data?["state"], .string("running"), started.summary)
        XCTAssertEqual(started.data?["runbook"], .string("Small"))
        await expectRefused("runbook.start", ["key": .string("SLING-1")], "SLING-1 has an open run of Small. Stop it first.")
        await expectRefused("runbook.start", ["key": .string("SLING-2"), "at": .string("nope")], "Full has no step nope.")
        await expectRefused("runbook.start", ["key": .string("SLING-9")], "OverSire has no loaded item SLING-9.")

        let paused = await call("runbook.pause", ["key": .string("SLING-1")])
        XCTAssertEqual(paused.data?["state"], .string("paused"))
        XCTAssertEqual(book.run(for: "SLING-1")?.state, .paused, "the reply goes into the book")
        let resumed = await call("runbook.resume", ["key": .string("SLING-1")])
        XCTAssertEqual(resumed.data?["state"], .string("running"))

        let first = try XCTUnwrap(PROJECTS_CFG.runtime.runbook("small")?.steps.first)
        await expectRefused("runbook.markDone", ["key": .string("SLING-1"), "verdict": .string("pass")], "Only a review ends with pass or gaps.")
        let done = await call("runbook.markDone", ["key": .string("SLING-1"), "note": .string("In.")])
        let step = try XCTUnwrap(done.data?["steps"]?.array?.first { $0["id"]?.string == first.id })
        XCTAssertEqual(step["state"], .string("done"))
        XCTAssertEqual(step["note"], .string("In."))
        XCTAssertNil(step["prompt"], "the status has no prompts")

        let status = await call("runbook.status", ["key": .string("SLING-1")])
        XCTAssertEqual(status.data?["current"], done.data?["current"])
        let stopped = await call("runbook.stop", ["key": .string("SLING-1")])
        XCTAssertEqual(stopped.data?["state"], .string("stopped"))
        await expectRefused("runbook.pause", ["key": .string("SLING-1")], "SLING-1 has no open runbook run.")
    }

    func testTheRunActionsNeedRunbooks() {
        let run = Set(["runbook.start", "runbook.status", "runbook.approve", "runbook.pause", "runbook.resume", "runbook.stop",
                       "runbook.retry", "runbook.skip", "runbook.markDone"])
        for s in actions.specs { XCTAssertEqual(s.capability, run.contains(s.id) ? .runbooks : nil, s.id) }
        let kinds = Dictionary(uniqueKeysWithValues: actions.specs.map { ($0.id, $0.kind) })
        XCTAssertEqual(kinds.filter { $0.value == .outward }.keys.sorted(), ["runbook.delete", "runbook.start", "runbook.stop"])
        XCTAssertFalse(kinds.values.contains(.settings), "no runbook action changes a setting")
    }

    func testTheItemPaletteHasTheRunActions() {
        d.caps = [.runbooks]
        let ids = d.actions.palette(.item("SLING-1", .runbook), data: d).map(\.0.id)
        XCTAssertTrue(ids.contains("runbook.start"))
        XCTAssertTrue(ids.contains("runbook.approve"))
        XCTAssertFalse(ids.contains("runbook.status"), "a read is not a palette entry")
    }
}
