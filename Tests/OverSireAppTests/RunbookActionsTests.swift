import OverSireCore
import XCTest
@testable import OverSireApp

final class RunbookActionsTests: XCTestCase {
    func testTheRunActionsNeedRunbooks() {
        let run = Set(["runbook.start", "runbook.status", "runbook.approve", "runbook.pause", "runbook.resume", "runbook.stop",
                       "runbook.retry", "runbook.skip", "runbook.markDone"])
        let specs = RunbookActions().specs
        for s in specs { XCTAssertEqual(s.capability, run.contains(s.id) ? .runbooks : nil, s.id) }
        XCTAssertTrue(specs.allSatisfy { $0.perform == nil }, "the daemon runs each runbook action")
        let kinds = Dictionary(uniqueKeysWithValues: specs.map { ($0.id, $0.kind) })
        XCTAssertEqual(kinds.filter { $0.value == .outward }.keys.sorted(), ["runbook.delete", "runbook.start", "runbook.stop"])
        XCTAssertFalse(kinds.values.contains(.settings), "no runbook action changes a setting")
    }

    func testTheItemPaletteHasTheRunActions() {
        let d = TestAppData()
        d.caps = [.runbooks]
        let ids = d.actions.palette(.item("SLING-1", .runbook), data: d).map(\.0.id)
        XCTAssertTrue(ids.contains("runbook.start"))
        XCTAssertTrue(ids.contains("runbook.approve"))
        XCTAssertFalse(ids.contains("runbook.status"), "a read is not a palette entry")
    }
}
