import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class EventDeskTests: XCTestCase {
    actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
    }

    let start = Date(timeIntervalSince1970: 1_793_000_000)

    func desk(_ o: Outlet, clock: @escaping () -> Date) -> EventDesk {
        let d = EventDesk(outlet: o)
        d.machine = { "mba" }
        d.email = { "fritz@example.com" }
        d.now = clock
        return d
    }

    func rows(_ o: Outlet, count: Int) async -> [EventDraft] {
        for _ in 0..<200 {
            let r = await o.rows
            if r.count >= count { return r }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return await o.rows
    }

    // OVERSIRE-612
    func testEditRowSummary() {
        let old = Item(id: "i1", key: "K-1", title: "Old", url: "", statusOptionId: nil, fields: [:], assignees: [], labels: [],
                       author: nil, updatedBy: nil, updatedAt: start, activityAt: start, commentCount: 0, lastComment: nil,
                       mentionsMe: false, body: "12345")
        func edit(_ title: String? = nil, _ body: String? = nil) -> (fields: [String], summary: String)? {
            EventDesk.editRow(old: old, patch: ItemPatch(title: title, bodyMarkdown: body))
        }
        XCTAssertEqual(edit(nil, "1234567890")?.summary, "Description (+5 characters)")
        XCTAssertEqual(edit(nil, "12")?.summary, "Description (\u{2212}3 characters)")
        XCTAssertEqual(edit(nil, "abcde")?.summary, "Description (changed)")
        XCTAssertEqual(edit("New", nil)?.fields, ["title"])
        XCTAssertEqual(edit("New", "12345678")?.fields, ["title", "body"])
        XCTAssertEqual(edit("New", "12345678")?.summary, "Title, Description (+3 characters)")
        XCTAssertNil(edit("Old", "12345"))
        XCTAssertNil(edit())
    }

    func testStateSetWritesOneHumanRow() async {
        let o = Outlet()
        let d = desk(o) { self.start }
        let p = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        let item = Item(id: "i1", key: "OVERSIRE-382", title: "Capture", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                        author: "fritz", updatedBy: "fritz", updatedAt: start, activityAt: start, commentCount: 0, lastComment: nil,
                        mentionsMe: false, parentId: nil)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: p, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "s1", name: "Todo", color: "", group: "unstarted"),
                                                   StatusOption(id: "s2", name: "Done", color: "", group: "completed")],
                                   items: [item], fetchedAt: start)
        d.stateSet(item, in: snap, to: "s2")
        let r = await rows(o, count: 1)
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].kind, .itemStateChanged)
        XCTAssertEqual(r[0].item, "OVERSIRE-382")
        XCTAssertEqual(r[0].project, "oversire")
        XCTAssertEqual(r[0].actorType, .human)
        XCTAssertEqual(r[0].actor, "fritz@example.com")
        XCTAssertEqual(r[0].via, "app@mba")
        XCTAssertEqual(r[0].payload, ["from": .string("Todo"), "to": .string("Done"), "group": .string("completed")])
        XCTAssertEqual(r[0].summary, "Todo → Done")
        XCTAssertEqual(EventCatalog.repo.problems(r[0]), [])
    }

    func testStateSetWithAgent() async {
        let o = Outlet()
        let d = desk(o) { self.start }
        let p = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        let item = Item(id: "i1", key: "OVERSIRE-382", title: "Capture", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                        author: "fritz", updatedBy: "fritz", updatedAt: start, activityAt: start, commentCount: 0, lastComment: nil,
                        mentionsMe: false, parentId: nil)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: p, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "s1", name: "Todo", color: "", group: "unstarted"),
                                                   StatusOption(id: "s2", name: "Done", color: "", group: "completed")],
                                   items: [item], fetchedAt: start)
        d.stateSet(item, in: snap, to: "s2", actor: EventActor(type: .agent, name: "codex s1"))
        let r = await rows(o, count: 1)
        XCTAssertEqual(r[0].actorType, .agent)
        XCTAssertEqual(r[0].actor, "codex s1")
        XCTAssertEqual(EventCatalog.repo.problems(r[0]), [])
    }

    func testStateSetUsesActorVia() async {
        let o = Outlet()
        let d = desk(o) { self.start }
        let p = ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE")
        let item = Item(id: "i1", key: "OVERSIRE-382", title: "Capture", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                        author: "fritz", updatedBy: "fritz", updatedAt: start, activityAt: start, commentCount: 0, lastComment: nil,
                        mentionsMe: false, parentId: nil)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: p, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "s1", name: "Todo", color: "", group: "unstarted"),
                                                   StatusOption(id: "s2", name: "Done", color: "", group: "completed")],
                                   items: [item], fetchedAt: start)
        d.stateSet(item, in: snap, to: "s2", actor: EventActor(type: .human, name: nil, via: "app@mba"))
        let r = await rows(o, count: 1)
        XCTAssertEqual(r[0].via, "app@mba")
        XCTAssertEqual(r[0].actorType, .human)
        XCTAssertEqual(EventCatalog.repo.problems(r[0]), [])
    }

    let pollAt = Date(timeIntervalSince1970: 1_790_849_160)

    func testRerunMarksNameTheActorForOneHourForTheNamedRepos() {
        let clock = CIOpsTests.Box(pollAt)
        let d = desk(Outlet()) { clock.get() }
        let agent = EventActor(type: .agent, name: "codex", via: "cli@mba")
        d.ciRerunBy(repo: "o/r", run: "9", attempt: 2, actor: agent)
        d.ciRerunBy(repo: "o/other", run: "4", attempt: 1, actor: agent)
        XCTAssertEqual(d.rerunMarks(["o/r"]), [VendorMark(kind: .run, id: "9", attempt: 2, actor: agent)])
        clock.set(pollAt.addingTimeInterval(EventDesk.rerunKept + 1))
        XCTAssertEqual(d.rerunMarks(["o/r"]), [])
    }

    func testViewedAtMostOnceEachTenMinutes() async {
        let o = Outlet()
        var t = start
        let d = desk(o) { t }
        d.viewed("oversire-382", page: "overview")
        t += 60
        d.viewed("OVERSIRE-382", page: "timeline")
        t += EventDesk.viewEvery
        d.viewed("OVERSIRE-382", page: "timeline")
        let r = await rows(o, count: 2)
        try? await Task.sleep(nanoseconds: 20_000_000)
        let all = await o.rows
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(r.map(\.kind), [.itemViewed, .itemViewed])
        XCTAssertEqual(Set(all.map(\.id)).count, 2)
    }

    func testHeldOnlyOnANewReason() async {
        let o = Outlet()
        var t = start
        let d = desk(o) { t }
        d.held("OVERSIRE-384", project: "OVERSIRE", lane: "plane:ocral:p1", reason: "Waits for OVERSIRE-383")
        t += 1
        d.held("OVERSIRE-384", project: "OVERSIRE", lane: "plane:ocral:p1", reason: "Waits for OVERSIRE-383")
        d.released("OVERSIRE-384")
        t += 1
        d.held("OVERSIRE-384", project: "OVERSIRE", lane: "plane:ocral:p1", reason: "Waits for OVERSIRE-383")
        let r = await rows(o, count: 2)
        XCTAssertEqual(r.count, 2)
        XCTAssertEqual(r[0].actorType, .system)
        XCTAssertEqual(r[0].onBehalf, "fritz@example.com")
        XCTAssertEqual(EventCatalog.repo.problems(r[0]), [])
    }

    /// OVERSIRE-1099: a row of the autopilot engine keeps its fixed id, so a second owner writes no second row.
    func testPilotKeepsTheFixedId() async {
        let o = Outlet()
        let d = desk(o) { self.start }
        d.pilot(.autopilotResumed, id: "autopilot:oversire:resumed:1797862320", item: nil, project: "OVERSIRE", "Autopilot of OVERSIRE resumed: the pause ended",
                payload: ["project": .string("OVERSIRE"), "reason": .string("pause-ended")])
        d.pilot(.autopilotResumedAll, id: "autopilot:all:resumed:1797930000", item: nil, project: nil, "All projects resumed: the pause ended",
                payload: ["reason": .string("pause-ended")])
        let r = await rows(o, count: 2)
        XCTAssertEqual(r.map(\.id), ["autopilot:oversire:resumed:1797862320", "autopilot:all:resumed:1797930000"])
        XCTAssertEqual(r.map(\.actorType), [.system, .system])
        XCTAssertEqual(r.map(\.actor), ["autopilot", "autopilot"])
        XCTAssertEqual(r.map(\.via), ["app@mba", "app@mba"])
        XCTAssertEqual(r.map(\.project), ["oversire", nil])
        XCTAssertEqual(r.map(\.onBehalf), ["fritz@example.com", "fritz@example.com"])
        for x in r { XCTAssertEqual(EventCatalog.repo.problems(x), []) }
    }
}
