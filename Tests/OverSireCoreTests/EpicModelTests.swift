import XCTest
@testable import OverSireCore

final class EpicModelTests: XCTestCase {
    let todo = StatusOption(id: "s1", name: "Todo", color: "", group: "unstarted")
    let doing = StatusOption(id: "s2", name: "In Progress", color: "", group: "started")
    let review = StatusOption(id: "s3", name: "In Review", color: "", group: "started")
    let done = StatusOption(id: "s4", name: "Done", color: "", group: "completed")
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let project = ProjectRef(account: AccountID(provider: "plane", id: "acme"), id: "4", key: "ENG")

    func epic(_ id: String, _ title: String = "Epic", state: EpicState = .active, target: Date? = nil, key: String? = nil) -> Epic {
        Epic(id: EpicID(rawValue: id), key: key, title: title, state: state, targetDate: target, url: "https://plane/\(id)", project: project)
    }

    func item(_ id: String, _ status: String, epic: String? = nil, priority: String? = nil, title: String? = nil) -> Item {
        Item(id: id, key: "ENG-\(id)", title: title ?? "Item \(id)", url: "https://plane/\(id)", statusOptionId: status,
             fields: priority.map { ["Priority": $0] } ?? [:], assignees: [], labels: [], author: "bea", updatedBy: "bea",
             updatedAt: now, activityAt: now, commentCount: 0, lastComment: nil, mentionsMe: false, epicId: epic.map(EpicID.init(rawValue:)))
    }

    func stub(_ id: String, _ status: String, epic: String?, key: String? = nil) -> ItemStub {
        ItemStub(id: id, parentId: nil, stateId: status, activityAt: nil, epicId: epic.map(EpicID.init(rawValue:)), key: key)
    }

    func snap(_ items: [Item] = [], index: [ItemStub]? = nil, epics: [Epic]? = nil) -> ProjectSnapshot {
        ProjectSnapshot(summary: ProjectSummary(ref: project, identifier: "ENG", title: "Board", url: "", closed: false),
                        statusOptions: [todo, doing, review, done], items: items, fetchedAt: now, index: index, epics: epics)
    }

    func testEpicIDCodesAsAString() throws {
        let id = try JSONDecoder().decode(EpicID.self, from: Data(#""m1""#.utf8))
        XCTAssertEqual(id, "m1")
        XCTAssertEqual(String(decoding: try JSONEncoder().encode(id), as: UTF8.self), #""m1""#)
    }

    func testEventKeyFollowsTheKeyPattern() {
        let e = epic("m1")
        XCTAssertEqual(e.eventKey, "EPIC-3EA344900703", "the first 12 hex characters of SHA-256(\"acme/4m1\")")
        XCTAssertNotNil(e.eventKey.wholeMatch(of: /[A-Z0-9][A-Z0-9_-]*/))
        XCTAssertLessThanOrEqual(e.eventKey.count, 60)
        XCTAssertEqual(e.eventKey, epic("m1").eventKey)
        let other = Epic(id: "m1", title: "Epic", state: .active, url: "", project: ProjectRef(account: project.account, id: "5"))
        XCTAssertNotEqual(e.eventKey, other.eventKey)
        XCTAssertEqual(epic("m1", key: "proj-5").eventKey, "PROJ-5")
    }

    func testSnapshotDecodesWithoutEpics() throws {
        let json = """
        {"summary":{"ref":{"account":{"provider":"plane","id":"acme"},"id":"4"},"identifier":"ENG","title":"Board","url":"","closed":false},
         "statusOptions":[],"fetchedAt":0,
         "items":[{"id":"1","key":"ENG-1","title":"T","url":"u","fields":{},"assignees":[],"labels":[],"updatedAt":0,"activityAt":0,
                   "commentCount":0,"mentionsMe":false}],
         "index":[{"id":"1"}]}
        """
        let s = try JSONDecoder().decode(ProjectSnapshot.self, from: Data(json.utf8))
        XCTAssertNil(s.epics)
        XCTAssertNil(s.items[0].epicId)
        XCTAssertNil(s.items[0].otherEpicIds)
        XCTAssertNil(s.index?[0].key)
        XCTAssertNil(s.index?[0].epicId)
    }

    func testSnapshotRoundTripsEpics() throws {
        var i = item("1", "s1", epic: "m1")
        i.otherEpicIds = ["m2"]
        let s = snap([i], epics: [epic("m1", target: now)])
        let back = try JSONDecoder().decode(ProjectSnapshot.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(back.epics, s.epics)
        XCTAssertEqual(back.items[0].epicId, "m1")
        XCTAssertEqual(back.items[0].otherEpicIds, ["m2"])
    }

    func testEpicIdOfReadsItemsThenIndex() {
        let s = snap([item("1", "s1", epic: "m1")], index: [stub("1", "s1", epic: "m9"), stub("2", "s1", epic: "m2"), stub("3", "s1", epic: nil)])
        XCTAssertEqual(s.epicId(of: "1"), "m1", "the loaded item wins")
        XCTAssertEqual(s.epicId(of: "2"), "m2")
        XCTAssertNil(s.epicId(of: "3"))
        XCTAssertNil(s.epicId(of: "unknown"))
        XCTAssertEqual(s.members(of: "m2").map(\.id), ["2"])
    }

    func testRollupCountsIndexOnlyMembers() {
        let e = epic("m1")
        let loaded = (1...4).map { item("a\($0)", "s4", epic: "m1") } + [item("a5", "s2", epic: "m1")]
        let index = loaded.map { stub($0.id, $0.statusOptionId!, epic: "m1") }
            + [stub("b1", "s4", epic: "m1", key: "ENG-11"), stub("b2", "s4", epic: "m1"), stub("b3", "s1", epic: "m1")]
        let r = snap(loaded, index: index, epics: [e]).rollup(e, now: now)
        XCTAssertEqual([r.done, r.total, r.started, r.open], [6, 8, 1, 2])
        XCTAssertFalse(r.readyToClose)
    }

    func testRollupPrefersServerCounts() {
        var e = epic("m1")
        e.counts = EpicCounts(total: 10, done: 4, inProgress: 2, blocked: 1, estimateMinutes: 90)
        let loaded = [item("1", "s4", epic: "m1"), item("2", "s1", epic: "m1")]
        let r = snap(loaded, epics: [e]).rollup(e, now: now)
        XCTAssertEqual([r.total, r.done, r.started, r.open], [10, 4, 3, 6])
        XCTAssertEqual(r.next, ["2"], "the next items come from the snapshot")
        XCTAssertFalse(r.readyToClose)
        e.counts = EpicCounts(total: 3, done: 3)
        XCTAssertTrue(snap(loaded, epics: [e]).rollup(e, now: now).readyToClose, "all counted items are done")
        e.counts = EpicCounts(total: 0, done: 0)
        XCTAssertFalse(snap(loaded, epics: [e]).rollup(e, now: now).readyToClose, "no items")
        let past = Calendar.current.date(byAdding: .day, value: -2, to: now)!
        e.counts = EpicCounts(total: 5, done: 2)
        e.targetDate = past
        XCTAssertEqual(snap([], epics: [e]).rollup(e, now: now).lateDays, 2, "the counts open an epic with no loaded item")
    }

    func testDecodesWithoutHealth() throws {
        let old = #"{"id":"m1","title":"E","state":"active","nativeState":"","url":"u","project":{"account":{"provider":"plane","id":"acme"},"id":"4"}}"#
        let e = try JSONDecoder().decode(Epic.self, from: Data(old.utf8))
        XCTAssertNil(e.health)
        XCTAssertNil(e.counts)
        var full = epic("m2")
        full.health = .offTrack
        full.counts = EpicCounts(total: 2, done: 1, inProgress: 1, blocked: 0, estimateMinutes: 30)
        let back = try JSONDecoder().decode(Epic.self, from: JSONEncoder().encode(full))
        XCTAssertEqual(back, full)
        XCTAssertEqual(EpicHealth.allCases.map(\.label), ["On track", "At risk", "Off track"])
        XCTAssertEqual(EpicHealth.atRisk.rawValue, "at_risk")
    }

    func testRollupLate() {
        let cal = Calendar.current
        let past = cal.date(byAdding: .day, value: -2, to: now)!
        func rollup(_ e: Epic, _ status: String = "s1") -> EpicRollup {
            snap([item("1", status, epic: "m1")], epics: [e]).rollup(e, now: now)
        }
        XCTAssertEqual(rollup(epic("m1", target: past)).lateDays, 2)
        XCTAssertNil(rollup(epic("m1", target: past), "s4").lateDays, "all done")
        XCTAssertNil(rollup(epic("m1")).lateDays, "no target")
        XCTAssertNil(rollup(epic("m1", state: .canceled, target: past)).lateDays)
        XCTAssertNil(rollup(epic("m1", target: now)).lateDays, "the target is today")
    }

    func testReadyToClose() {
        func ready(_ e: Epic, _ items: [Item]) -> Bool { snap(items, epics: [e]).rollup(e, now: now).readyToClose }
        let closed = [item("1", "s4", epic: "m1"), item("2", "s4", epic: "m1")]
        XCTAssertTrue(ready(epic("m1"), closed))
        XCTAssertFalse(ready(epic("m1"), []))
        XCTAssertFalse(ready(epic("m1", state: .done), closed))
        XCTAssertFalse(ready(epic("m1"), closed + [item("3", "s1", epic: "m1")]))
    }

    func testNextReadyOrder() {
        let items = [item("started", "s2", epic: "m1", priority: "Urgent"), item("review", "s3", epic: "m1", priority: "Urgent"),
                     item("done", "s4", epic: "m1", priority: "Urgent"), item("blocked", "s1", epic: "m1", priority: "Urgent"),
                     item("other", "s1", epic: "m2", priority: "Urgent"),
                     item("high", "s1", epic: "m1", priority: "High"), item("urgent", "s1", epic: "m1", priority: "Urgent"),
                     item("b-low", "s1", epic: "m1", priority: "Low", title: "B"), item("a-low", "s1", epic: "m1", priority: "Low", title: "A")]
        let s = snap(items, epics: [epic("m1")])
        XCTAssertEqual(s.nextReady(in: "m1", blocked: ["blocked"]).map(\.id), ["urgent", "high", "a-low", "b-low"])
        XCTAssertEqual(s.rollup(epic("m1"), blocked: ["blocked"], now: now).next, ["urgent", "high", "a-low", "b-low"])
    }

    func testEpicGroupsPutNoEpicLast() {
        let t = { (d: Int) in Calendar.current.date(byAdding: .day, value: d, to: self.now)! }
        let epics = [epic("a", "Zed", target: t(20)), epic("b", "Beta", target: t(5)), epic("c", "Alpha"),
                     epic("d", "Old", state: .done), epic("e", "Empty and closed", state: .canceled)]
        let items = [item("1", "s1", epic: "b"), item("2", "s1", epic: "a"), item("3", "s4", epic: "d"), item("4", "s1"),
                     item("5", "s1", epic: "gone")]
        let groups = snap(items, epics: epics).epicGroups(items)
        XCTAssertEqual(groups.map { $0.epic?.id.rawValue }, ["b", "a", "c", "d", nil])
        XCTAssertEqual(groups.map { $0.items.map(\.id) }, [["1"], ["2"], [], ["3"], ["4", "5"]])
        XCTAssertEqual(snap(items).epicGroups(items).map { $0.epic?.id }, [nil], "no epics loaded: one group")
    }

    func testEpicPatchIsEmpty() {
        XCTAssertTrue(EpicPatch().isEmpty)
        XCTAssertFalse(EpicPatch(clear: [.lead]).isEmpty)
        XCTAssertFalse(EpicPatch(state: .done).isEmpty)
    }

    func testBurnUpFromRows() {
        let key = "EPIC-3EA344900703"
        var seq: Int64 = 0
        func row(_ kind: Event.Kind, _ item: String, _ minute: Int, parent: String? = nil, group: String? = nil) -> Event {
            seq += 1
            let d = EventDraft(id: "x:\(seq)", at: now.addingTimeInterval(Double(minute) * 60), kind: kind, item: item, parentItem: parent,
                               actorType: .provider, actor: "plane", via: "poll", summary: "",
                               payload: group.map { ["group": .string($0)] })
            return Event(seq: seq, seenAt: now, draft: d)
        }
        let rows = [row(.epicItemAdded, "ENG-1", 1, parent: key), row(.epicItemAdded, "ENG-2", 2, parent: key),
                    row(.epicItemAdded, "ENG-3", 3, parent: key), row(.itemStateChanged, "ENG-1", 4, group: "completed"),
                    row(.epicItemRemoved, "ENG-3", 5, parent: key), row(.itemStateChanged, "ENG-2", 6, group: "cancelled"),
                    row(.itemStateChanged, "ENG-9", 7, group: "completed"),
                    row(.epicItemAdded, "ENG-8", 8, parent: "EPIC-OTHER")]
        let e = epic("m1", target: now)
        let current = snap([item("1", "s4", epic: "m1"), item("2", "s4", epic: "m1")], epics: [e]).rollup(e, now: now)
        // The rows come in a different order than their times.
        let b = EpicBurnUp.build(epicKey: key, rows: rows.reversed(), now: now.addingTimeInterval(3600), current: current)
        XCTAssertEqual(b.points.map(\.scope), [1, 2, 3, 3, 2, 2, 2])
        XCTAssertEqual(b.points.map(\.done), [0, 0, 0, 1, 1, 2, 2])
        XCTAssertEqual(b.points.last, EpicBurnUp.Point(at: now.addingTimeInterval(3600), scope: 2, done: 2))
        XCTAssertEqual(b.target, now)
        XCTAssertEqual(b.start, now, "the first row is later than one hour before the end")
        XCTAssertEqual(b.end, now.addingTimeInterval(3600))
        XCTAssertFalse(b.closed)
    }

    private let burnKey = "EPIC-3EA344900703"
    private var burnSeq: Int64 = 0

    private func burnRow(_ kind: Event.Kind, _ item: String, _ second: Int, group: String? = nil) -> Event {
        burnSeq += 1
        let d = EventDraft(id: "x:\(burnSeq)", at: now.addingTimeInterval(Double(second)), kind: kind, item: item,
                           parentItem: kind == .itemStateChanged ? nil : burnKey, actorType: .provider, actor: "plane", via: "poll",
                           summary: "", payload: group.map { ["group": .string($0)] })
        return Event(seq: burnSeq, seenAt: now, draft: d)
    }

    private func rollup(_ e: Epic, done: Int, of total: Int) -> EpicRollup {
        let items = (0..<total).map { item("\($0)", $0 < done ? "s4" : "s1", epic: e.id.rawValue) }
        return snap(items, epics: [e]).rollup(e, now: now)
    }

    func testBurnUpRemoveAndReAddKeepsDone() {
        let e = epic("m1")
        let current = rollup(e, done: 1, of: 1)
        // Same minute: remove and re-add give no point.
        var rows = [burnRow(.epicItemAdded, "ENG-1", 0), burnRow(.itemStateChanged, "ENG-1", 60, group: "completed"),
                    burnRow(.epicItemRemoved, "ENG-1", 120), burnRow(.epicItemAdded, "ENG-1", 130)]
        var b = EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now.addingTimeInterval(3600), current: current)
        XCTAssertEqual(b.points.map(\.scope), [1, 1, 1])
        XCTAssertEqual(b.points.map(\.done), [0, 1, 1], "no point for the minute of the remove and the re-add")
        XCTAssertEqual(b.points.map(\.at), [now, now.addingTimeInterval(60), now.addingTimeInterval(3600)])
        // 10 minutes apart: the scope drops and returns, and done stays with the item.
        rows = [burnRow(.epicItemAdded, "ENG-1", 0), burnRow(.itemStateChanged, "ENG-1", 60, group: "completed"),
                burnRow(.epicItemRemoved, "ENG-1", 120), burnRow(.epicItemAdded, "ENG-1", 720)]
        b = EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now.addingTimeInterval(3600), current: current)
        XCTAssertEqual(b.points.map(\.scope), [1, 1, 0, 1, 1])
        XCTAssertEqual(b.points.map(\.done), [0, 1, 0, 1, 1])
    }

    func testBurnUpDoneNeverAboveScope() {
        let e = epic("m1")
        let rows = [burnRow(.epicItemAdded, "ENG-1", 0), burnRow(.itemStateChanged, "ENG-7", 60, group: "completed"),
                    burnRow(.itemStateChanged, "ENG-8", 120, group: "completed")]
        let b = EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now.addingTimeInterval(3600), current: rollup(e, done: 1, of: 1))
        XCTAssertEqual(b.points.map(\.scope), [1, 1])
        XCTAssertEqual(b.points.map(\.done), [0, 1], "rows of non-members add no point and no done")
        XCTAssertTrue(b.points.allSatisfy { $0.done <= $0.scope })
        // The vendor rollup can count done above total. The last point clamps it.
        let c = EpicRollup(epic: e, total: 1, done: 3, started: 0, open: 0, lateDays: nil, readyToClose: false, next: [])
        XCTAssertEqual(EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now, current: c).points.last?.done, 1)
    }

    func testBurnUpRangeOpenAndClosed() {
        let rows = [burnRow(.epicItemAdded, "ENG-1", 600), burnRow(.itemStateChanged, "ENG-1", 7200, group: "completed")]
        let open = epic("m1")
        var b = EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now.addingTimeInterval(86_400), current: rollup(open, done: 1, of: 1))
        XCTAssertEqual(b.start, now.addingTimeInterval(600))
        XCTAssertEqual(b.end, now.addingTimeInterval(86_400))
        XCTAssertFalse(b.closed)
        var closed = epic("m1", state: .done)
        b = EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now.addingTimeInterval(86_400), current: rollup(closed, done: 1, of: 1))
        XCTAssertEqual(b.end, now.addingTimeInterval(7200), "the last row")
        XCTAssertTrue(b.closed)
        XCTAssertEqual(b.points.map(\.at), [now.addingTimeInterval(600), now.addingTimeInterval(7200)], "the last row point is the end point")
        XCTAssertEqual(b.points.last?.done, 1)
        closed.createdAt = now.addingTimeInterval(-5000)
        b = EpicBurnUp.build(epicKey: burnKey, rows: rows, now: now.addingTimeInterval(86_400), current: rollup(closed, done: 1, of: 1))
        XCTAssertEqual(b.start, now.addingTimeInterval(-5000), "createdAt before the first row")
        closed.createdAt = nil
        closed.updatedAt = now.addingTimeInterval(9000)
        b = EpicBurnUp.build(epicKey: burnKey, rows: [], now: now.addingTimeInterval(86_400), current: rollup(closed, done: 1, of: 1))
        XCTAssertEqual(b.end, now.addingTimeInterval(9000), "no rows: updatedAt")
        XCTAssertEqual(b.start, now.addingTimeInterval(9000 - 3600), "at least one hour")
    }

    func child(_ id: String, parent: String?, epic: String? = nil, key: String? = nil) -> Item {
        Item(id: id, key: key ?? "ENG-\(id)", title: "Item \(id)", url: "https://plane/\(id)", statusOptionId: "s1", fields: [:], assignees: [],
             labels: [], author: "bea", updatedBy: "bea", updatedAt: now, activityAt: now, commentCount: 0, lastComment: nil,
             mentionsMe: false, parentId: parent, epicId: epic.map(EpicID.init(rawValue:)))
    }

    func testEpicSourceOwnWins() {
        let s = snap([child("1", parent: nil, epic: "m1"), child("2", parent: "1", epic: "m2")], epics: [epic("m1"), epic("m2")])
        XCTAssertEqual(s.epicSource(of: "2"), EpicSource(epicId: "m2"))
        XCTAssertNil(s.epicSource(of: "2")?.fromItemId)
    }

    func testEpicSourceFromNearestAncestor() {
        let s = snap([child("1", parent: nil, epic: "m1"), child("2", parent: "1"), child("3", parent: "2")], epics: [epic("m1")])
        let src = s.epicSource(of: "3")
        XCTAssertEqual(src?.epicId, "m1")
        XCTAssertEqual(src?.fromItemId, "1")
        XCTAssertEqual(src?.fromKey, "ENG-1")
        XCTAssertNil(snap([child("1", parent: nil)], epics: [epic("m1")]).epicSource(of: "1"))
    }

    func testEpicSourceSkipsUnknownEpic() {
        let s = snap([child("1", parent: nil, epic: "m1"), child("2", parent: "1", epic: "gone")], epics: [epic("m1")])
        XCTAssertEqual(s.epicSource(of: "2")?.epicId, "m1")
        XCTAssertEqual(s.epicSource(of: "2")?.fromItemId, "1")
    }

    func testEpicSourceStopsOnLoop() {
        let s = snap([child("1", parent: "2"), child("2", parent: "1")], epics: [epic("m1")])
        XCTAssertNil(s.epicSource(of: "1"))
    }

    func testParentIdAndKeyFromIndex() {
        let idx = [ItemStub(id: "p", parentId: nil, stateId: "s1", activityAt: nil, key: "ENG-77"),
                   ItemStub(id: "c", parentId: "p", stateId: "s1", activityAt: nil, key: "ENG-78")]
        let s = snap([child("1", parent: "p")], index: idx)
        XCTAssertEqual(s.parentId(of: "1"), "p")
        XCTAssertEqual(s.parentId(of: "c"), "p")
        XCTAssertEqual(s.key(of: "p"), "ENG-77", "an unloaded parent gives its key from the index")
        XCTAssertEqual(s.key(of: "1"), "ENG-1")
        XCTAssertNil(s.key(of: "none"))
    }

    func testSubItemsByKeyOrder() {
        let s = snap([child("1", parent: nil), child("a", parent: "1", key: "ENG-10"), child("b", parent: "1", key: "ENG-9"),
                      child("c", parent: "other", key: "ENG-5")])
        XCTAssertEqual(s.subItemsByKey(of: "1").map(\.key), ["ENG-9", "ENG-10"])
    }
}
