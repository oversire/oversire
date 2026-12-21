import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class WorkQueueTests: XCTestCase {
    private let lane = QueueLane(project: "plane:ocral:p1", identifier: "OVERSIRE",
                                 entries: [QueueEntry(key: "OVERSIRE-2", title: "Two", condition: .ciPassed, added: Date())])

    private func world(ciPassed: Bool) -> QueueWorld {
        QueueWorld(busy: { _ in 0 }, slots: { _ in 1 }, ciPassed: { _ in ciPassed }, done: { _ in false }, now: Date())
    }

    func testDueReadsTheLaneState() {
        let started = QueueLaneState(project: lane.project, lastStarted: "OVERSIRE-1", updatedAt: Date())
        XCTAssertNil(lane.pick(state: started, world: world(ciPassed: false)).entry)
        XCTAssertEqual(lane.pick(state: started, world: world(ciPassed: true)).entry?.key, "OVERSIRE-2")
        XCTAssertEqual(lane.pick(state: nil, world: world(ciPassed: false)).entry?.key, "OVERSIRE-2")
    }

    func testPickSkipsBlockedEntries() {
        func entry(_ n: Int, _ c: QueueEntry.Condition = .slot) -> QueueEntry { QueueEntry(key: "OVERSIRE-\(n)", title: "\(n)", condition: c, added: Date()) }
        let started = QueueLaneState(project: lane.project, lastStarted: "OVERSIRE-1", updatedAt: Date())
        struct Case { var name: String; var entries: [QueueEntry]; var open: [String: [String]]; var start: String?; var holds: [String: QueueHold] }
        let cases = [
            Case(name: "no blockers", entries: [entry(2), entry(3)], open: [:], start: "OVERSIRE-2", holds: [:]),
            Case(name: "head blocked", entries: [entry(2), entry(3)], open: ["OVERSIRE-2": ["OVERSIRE-9"]],
                 start: "OVERSIRE-3", holds: ["OVERSIRE-2": .waits(on: ["OVERSIRE-9"])]),
            Case(name: "all blocked", entries: [entry(2), entry(3)], open: ["OVERSIRE-2": ["OVERSIRE-9"], "OVERSIRE-3": ["OVERSIRE-2", "OVERSIRE-9"]],
                 start: nil, holds: ["OVERSIRE-2": .waits(on: ["OVERSIRE-9"]), "OVERSIRE-3": .waits(on: ["OVERSIRE-2", "OVERSIRE-9"])]),
            Case(name: "blocker done", entries: [entry(2), entry(3)], open: ["OVERSIRE-2": []], start: "OVERSIRE-2", holds: [:]),
            Case(name: "condition and blocker", entries: [entry(2, .ciPassed), entry(3, .ciPassed), entry(4)], open: ["OVERSIRE-2": ["OVERSIRE-9"]],
                 start: nil, holds: ["OVERSIRE-2": .waits(on: ["OVERSIRE-9"])]),
        ]
        for c in cases {
            var w = world(ciPassed: false)
            w.blockers = { c.open[$0] ?? [] }
            let p = QueueLane(project: lane.project, identifier: "OVERSIRE", entries: c.entries).pick(state: started, world: w)
            XCTAssertEqual(p.entry?.key, c.start, c.name)
            XCTAssertEqual(p.holds, c.holds, c.name)
        }
        var w = world(ciPassed: true)
        w.blockers = { $0 == "OVERSIRE-2" ? nil : [] }
        let p = QueueLane(project: lane.project, identifier: "OVERSIRE", entries: [entry(2), entry(3)]).pick(state: started, world: w)
        XCTAssertEqual(p.holds["OVERSIRE-2"], .unknown, "relations that load hold the entry")
        XCTAssertEqual(p.entry?.key, "OVERSIRE-3")
        w.busy = { _ in 1 }
        XCTAssertNil(QueueLane(project: lane.project, identifier: "OVERSIRE", entries: [entry(3)]).pick(state: started, world: w).entry, "no free slot")
    }

    func testPickSkipsBusyAreas() {
        func entry(_ n: Int) -> QueueEntry { QueueEntry(key: "OVERSIRE-\(n)", title: "\(n)", added: Date()) }
        let areas = ["OVERSIRE-2": ["contract"], "OVERSIRE-3": ["ui", "contract"], "OVERSIRE-4": ["ui"], "OVERSIRE-5": []]
        struct Case { var name: String; var busy: [String: String]; var open: [String: [String]]; var start: String?; var holds: [String: QueueHold] }
        let cases = [
            Case(name: "no busy area", busy: [:], open: [:], start: "OVERSIRE-2", holds: [:]),
            Case(name: "head area busy", busy: ["contract": "OVERSIRE-9"], open: [:], start: "OVERSIRE-4",
                 holds: ["OVERSIRE-2": .area("contract", runs: "OVERSIRE-9"), "OVERSIRE-3": .area("contract", runs: "OVERSIRE-9")]),
            Case(name: "two areas busy", busy: ["contract": "OVERSIRE-9", "ui": "OVERSIRE-8"], open: [:], start: "OVERSIRE-5",
                 holds: ["OVERSIRE-2": .area("contract", runs: "OVERSIRE-9"), "OVERSIRE-3": .area("ui", runs: "OVERSIRE-8"),
                         "OVERSIRE-4": .area("ui", runs: "OVERSIRE-8")]),
            Case(name: "blocker before area", busy: ["contract": "OVERSIRE-9"], open: ["OVERSIRE-2": ["OVERSIRE-1"]], start: "OVERSIRE-4",
                 holds: ["OVERSIRE-2": .waits(on: ["OVERSIRE-1"]), "OVERSIRE-3": .area("contract", runs: "OVERSIRE-9")]),
            Case(name: "own area", busy: ["contract": "OVERSIRE-2"], open: [:], start: "OVERSIRE-2",
                 holds: ["OVERSIRE-3": .area("contract", runs: "OVERSIRE-2")]),
        ]
        for c in cases {
            var w = world(ciPassed: true)
            w.blockers = { c.open[$0] ?? [] }
            w.areas = { areas[$0] ?? [] }
            w.busyAreas = { _ in c.busy }
            let p = QueueLane(project: lane.project, identifier: "OVERSIRE", entries: (2...5).map(entry)).pick(state: nil, world: w)
            XCTAssertEqual(p.entry?.key, c.start, c.name)
            XCTAssertEqual(p.holds, c.holds, c.name)
        }
        XCTAssertEqual(QueueHold.area("contract", runs: "OVERSIRE-63").reason, "⊘ Area busy: contract · OVERSIRE-63 runs")
    }

    // OVERSIRE-448: the queue holds only Backlog and Triage items. A Plan entry starts in each state.
    func testPickHoldsOnlyUnplannedItems() {
        let states = [StatusOption(id: "b", name: "Backlog", color: "#999", group: "backlog"),
                      StatusOption(id: "t", name: "Todo", color: "#999", group: "unstarted"),
                      StatusOption(id: "p", name: "In Progress", color: "#999", group: "started")]
        func item(_ n: Int, _ state: String) -> Item {
            Item(id: "\(n)", key: "OVERSIRE-\(n)", title: "\(n)", url: "", statusOptionId: state, fields: [:], assignees: [], labels: [],
                 author: "ada", updatedBy: "ada", updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let items = ["OVERSIRE-2": item(2, "b"), "OVERSIRE-3": item(3, "t"), "OVERSIRE-4": item(4, "p")]
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ProjectRef(workspace: "ocral", id: "p1"), identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: states, items: Array(items.values), fetchedAt: Date(), me: "ada")
        var w = world(ciPassed: true)
        w.unplanned = { items[$0].flatMap(snap.unplanned) }
        func entry(_ n: Int, runbook: String? = nil) -> QueueEntry { QueueEntry(key: "OVERSIRE-\(n)", title: "\(n)", added: Date(), runbook: runbook) }

        var p = QueueLane(project: lane.project, identifier: "OVERSIRE", entries: [entry(2), entry(4), entry(3)]).pick(state: nil, world: w)
        XCTAssertEqual(p.holds, ["OVERSIRE-2": .planFirst(state: "Backlog")], "only a Backlog item is refused")
        XCTAssertEqual(p.entry?.key, "OVERSIRE-4", "an In Progress item ships")
        XCTAssertEqual(QueueHold.planFirst(state: "Backlog").reason, "◇ Plan first: the item is in Backlog, not planned")
        XCTAssertEqual(QueueBoard.note(.planFirst(state: "Backlog")), "◇ Plan first · Backlog")

        p = QueueLane(project: lane.project, identifier: "OVERSIRE", entries: [entry(2, runbook: Runbook.planID)]).pick(state: nil, world: w)
        XCTAssertEqual(p.entry?.key, "OVERSIRE-2", "a Plan entry starts on a Backlog item")
    }

    func testLoadsTheStateAndKeepsALaneWithAnError() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oversire-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(dir: dir)
        try await store.put(lane)
        try await store.put(QueueLaneState(project: lane.project, error: "No workspace", updatedAt: Date()))

        await MainActor.run {
            let writes = StoreWrites(store: store)
            let projects = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                        statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
            let q = WorkQueue(writes: writes, store: projects, agents: AgentIndex(writes: writes))
            XCTAssertEqual(q.state(lane.project)?.error, "No workspace")
            q.remove("OVERSIRE-2")
            XCTAssertEqual(q.lane(lane.project)?.entries.count, 0, "the error keeps the empty lane")
            XCTAssertEqual(q.count, 0)
        }
    }

    func testAddByKeyAndStartNowWithoutWorkspace() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oversire-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let ref = ProjectRef(workspace: "ocral", id: "p1")
        let item = Item(id: "2", key: "OVERSIRE-2", title: "Two", url: "", statusOptionId: "t", fields: [:], assignees: [], labels: [],
                        author: "ada", updatedBy: "ada", updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [], items: [item], fetchedAt: Date(), me: "ada")
        let disk: [String: Any] = ["snapshots": [ref.storeKey: try JSONSerialization.jsonObject(with: JSONEncoder().encode(snap))],
                                   "readActivity": [], "readItems": []]
        try JSONSerialization.data(withJSONObject: disk).write(to: dir.appendingPathComponent("state.json"))

        await MainActor.run {
            let writes = StoreWrites(store: LocalStore(dir: dir))
            let projects = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                        statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
            let q = WorkQueue(writes: writes, store: projects, agents: AgentIndex(writes: writes))
            XCTAssertFalse(q.add(key: "OVERSIRE-9"), "no tracked item")
            XCTAssertTrue(q.add(key: "oversire-2"))
            XCTAssertTrue(q.contains("OVERSIRE-2"))
            q.add(key: "OVERSIRE-2")
            XCTAssertEqual(q.count, 1, "a second add does nothing")

            let saved = PROJECTS_CFG.orca.roots[ref.storeKey]
            PROJECTS_CFG.orca.roots[ref.storeKey] = nil
            defer { PROJECTS_CFG.orca.roots[ref.storeKey] = saved }
            XCTAssertNotNil(q.start("OVERSIRE-2", project: ref.storeKey))
            XCTAssertTrue(q.contains("OVERSIRE-2"), "no workspace: the entry stays")
            XCTAssertEqual(q.state(ref.storeKey)?.error, "Choose an Orca workspace for OVERSIRE: use Start now once.")
        }
    }

    // OVERSIRE-1092
    func testStartRuleOfTheProjectWinsOverTheEntry() {
        let started = QueueLaneState(project: lane.project, lastStarted: "OVERSIRE-1", updatedAt: Date())
        let entry = QueueEntry(key: "OVERSIRE-2", title: "Two", added: Date())   // the condition of the entry is .slot
        let l = QueueLane(project: lane.project, identifier: "OVERSIRE", entries: [entry])
        var w = world(ciPassed: false)
        XCTAssertEqual(l.pick(state: started, world: w).entry?.key, "OVERSIRE-2", "with no project rule the condition of the entry holds")
        w.startWhen = { _ in .done }
        w.done = { _ in false }
        let waiting = l.pick(state: started, world: w)
        XCTAssertNil(waiting.entry, "the project rule waits while the one above runs")
        XCTAssertEqual(waiting.next, "OVERSIRE-2", "the entry is still the next one")
        w.done = { _ in true }
        XCTAssertEqual(l.pick(state: started, world: w).entry?.key, "OVERSIRE-2", "the one above is done")
    }

    // OVERSIRE-1092: the world of the queue reads the rule by the identifier of the lane, not by its store key.
    func testWorldReadsTheStartRuleOfTheProject() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        var l = ProjectLocalSettings()
        l.queue = ProjectQueueSettings(startWhen: .ciPassed)
        PROJECTS_CFG.setLocal("oversire", l)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oversire-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = LocalStore(dir: dir)
        await MainActor.run {
            let writes = StoreWrites(store: store)
            let projects = ProjectStore(trackers: ENV, notifier: ProjectNotifier(),
                                        statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
            let q = WorkQueue(writes: writes, store: projects, agents: AgentIndex(writes: writes))
            let world = q.world(workstreams: nil)
            XCTAssertEqual(world.startWhen(lane), .ciPassed)
            XCTAssertNil(world.startWhen(QueueLane(project: "plane:ocral:p2", identifier: "SLING")), "a project with no rule gives nil")
        }
    }

    // MARK: OVERSIRE-1091: the map order and the pins

    private actor Rows: EventOutlet {
        var all: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { all += drafts }
        func link(_ links: [ItemLink]) async {}
    }

    /// A queue on a fake tracker with the items OVERSIRE-1 to 3 in one epic. Their estimates are 2, 2 and 6 days,
    /// so the map makes the last item critical. Their priorities are Low, Urgent and None. The queue reads the graph of the project.
    @MainActor
    private func mapRig() -> (d: TestAppData, rows: Rows, project: String) {
        let fake = FakeTracker()
        let d = TestAppData(trackers: EpicRig.Trackers(fake))
        let rows = Rows()
        d.projectStore.events = EventDesk(outlet: rows)
        let ref = fake.project
        let priorities = ["Low", "Urgent", "None"]
        let items = (1...3).map { n in
            Item(id: "i\(n)", key: "OVERSIRE-\(n)", title: "Item \(n)", url: "", statusOptionId: "t",
                 fields: [Item.estimateField: n == 3 ? "6" : "2", "Priority": priorities[n - 1]], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let epic = Epic(id: EpicID(rawValue: "e"), title: "Epic", state: .active, url: "", project: ref)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "OVERSIRE", title: "OverSire", url: "", closed: false),
                                   statusOptions: [StatusOption(id: "t", name: "Todo", color: "", group: "unstarted")],
                                   items: items, fetchedAt: Date(), epics: [epic])
        d.projectStore.seed(snap)
        let g = PlanGraph.build(snap, epics: [epic], relations: [:], signals: PlanSignals(), today: Date(), scope: .project)
        let p = (g, PlanSchedule.build(g))
        d.queue.plan = { _ in p }
        d.queue.mayAct = { false }
        return (d, rows, ref.storeKey)
    }

    private static let mapOrder = ["OVERSIRE-3", "OVERSIRE-1", "OVERSIRE-2"]

    @MainActor
    func testEntriesFollowTheMapOrder() {
        let r = mapRig()
        r.d.queue.add(key: "OVERSIRE-1")
        r.d.queue.add(key: "OVERSIRE-2")
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-1", "OVERSIRE-2"])
        r.d.queue.add(key: "OVERSIRE-3")
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), Self.mapOrder, "add sorts the lane at once")
        r.d.queue.tick(workstreams: WorkstreamIndex())
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), Self.mapOrder, "the critical item is first")
        XCTAssertEqual(r.d.queue.upNext(store: r.d.projectStore).map(\.key), ["OVERSIRE-3"])
    }

    @MainActor
    func testSortWorksWithAutoStartOff() {
        let saved = AGENTS
        AGENTS.autoStart = false
        defer { AGENTS = saved }
        let r = mapRig()
        for n in 1...3 { r.d.queue.add(key: "OVERSIRE-\(n)") }
        r.d.queue.tick(workstreams: WorkstreamIndex())
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), Self.mapOrder, "tick sorts before the auto start switch")
        XCTAssertNil(r.d.queue.state(r.project)?.error, "nothing starts with auto start off")
    }

    // OVERSIRE-1099: the global auto start is gone. Start now and autopilot (QueuePilot) start the entries.
    @MainActor
    func testTickStartsNoEntry() {
        let r = mapRig()
        r.d.queue.mayAct = { true }
        r.d.agentIndex.runtime = { FakeRuntime() }
        var starts = 0
        r.d.queue.startRun = { _, _, _, _ in starts += 1 }
        for n in 1...3 { r.d.queue.add(key: "OVERSIRE-\(n)") }
        r.d.queue.tick(workstreams: WorkstreamIndex())
        XCTAssertEqual(r.d.queue.count, 3, "the entries stay in the lane")
        XCTAssertEqual(starts, 0, "tick starts nothing")
        XCTAssertNil(r.d.queue.state(r.project)?.error, "no start, so no workspace error")
        XCTAssertEqual(r.d.queue.upNext(store: r.d.projectStore).map(\.key), ["OVERSIRE-3"], "the lane still tells what is up next")
    }

    @MainActor
    func testNoGraphKeepsThePriorityOrder() {
        let r = mapRig()
        r.d.queue.plan = { _ in nil }
        for n in 1...3 { r.d.queue.add(key: "OVERSIRE-\(n)") }
        r.d.queue.tick(workstreams: WorkstreamIndex())
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-2", "OVERSIRE-1", "OVERSIRE-3"], "Urgent first, then the others by priority")
        XCTAssertTrue(r.d.queue.pin("OVERSIRE-1", on: true, by: .user))
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-1"])
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-2", "OVERSIRE-1", "OVERSIRE-3"], "with no graph the pin does not sort the entries")
    }

    @MainActor
    func testPinMovesAnItemFirstAndKeepsTheLane() async throws {
        let r = mapRig()
        XCTAssertTrue(r.d.queue.pin("oversire-3", on: true, by: .user), "the key is not case-sensitive")
        XCTAssertEqual(r.d.queue.lane(r.project)?.entries, [], "the pinned item is no entry, and the lane stays")
        XCTAssertEqual(r.d.queue.lane(r.project)?.pins, ["OVERSIRE-3"])
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-3"])
        XCTAssertFalse(r.d.queue.contains("OVERSIRE-3"), "a pin is not an entry")
        XCTAssertFalse(r.d.queue.pin("OVERSIRE-9", on: true, by: .user), "no tracked project has the key")
        await r.d.projectStore.events.settled()
        let rows = await r.rows.all.filter { $0.kind == .queuePinned }
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(rows.count, 1, "one queue.pinned event")
        XCTAssertEqual(row.item, "OVERSIRE-3")
        XCTAssertEqual(row.project, "oversire")
        XCTAssertEqual(row.payload?["on"], .bool(true))
        XCTAssertEqual(row.actorType, .human)
        XCTAssertEqual(row.summary, "Pinned OVERSIRE-3 first in the queue of OVERSIRE")
        XCTAssertEqual(EventCatalog.repo.problems(row), [])
    }

    @MainActor
    func testMoveRefusesAnUnpinnedEntry() {
        let r = mapRig()
        for n in 1...3 { r.d.queue.add(key: "OVERSIRE-\(n)") }
        XCTAssertFalse(r.d.queue.move("OVERSIRE-1", by: -1))
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), Self.mapOrder, "an unpinned entry does not move")
        XCTAssertTrue(r.d.queue.pin("OVERSIRE-2", on: true, by: .user))
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-2", "OVERSIRE-3", "OVERSIRE-1"], "the pinned entry is first")
        XCTAssertTrue(r.d.queue.move("OVERSIRE-2", by: -1), "a pinned entry at the top stays")
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-2"])
        XCTAssertFalse(r.d.queue.move("OVERSIRE-9", by: 1))
    }

    @MainActor
    func testMoveReordersPins() {
        let r = mapRig()
        for n in 1...3 { r.d.queue.add(key: "OVERSIRE-\(n)") }
        for k in ["OVERSIRE-1", "OVERSIRE-2", "OVERSIRE-3"] { XCTAssertTrue(r.d.queue.pin(k, on: true, by: .user)) }
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-3", "OVERSIRE-2", "OVERSIRE-1"], "a new pin goes to the top")
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-3", "OVERSIRE-2", "OVERSIRE-1"])
        XCTAssertTrue(r.d.queue.move("OVERSIRE-1", by: -1))
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-3", "OVERSIRE-1", "OVERSIRE-2"])
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-3", "OVERSIRE-1", "OVERSIRE-2"], "the entries follow the pins")
        XCTAssertTrue(r.d.queue.move("OVERSIRE-3", by: 2))
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-1", "OVERSIRE-2", "OVERSIRE-3"])
        XCTAssertTrue(r.d.queue.pin("OVERSIRE-2", on: false, by: .user))
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-1", "OVERSIRE-3"])
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-1", "OVERSIRE-3", "OVERSIRE-2"], "an unpinned entry is back in the map order")
    }

    @MainActor
    func testReorderSetsPins() {
        let r = mapRig()
        for n in 1...3 { r.d.queue.add(key: "OVERSIRE-\(n)") }
        r.d.queue.reorder(r.project, keys: ["oversire-2", "OVERSIRE-1"])
        XCTAssertEqual(r.d.queue.pins(r.project), ["OVERSIRE-2", "OVERSIRE-1"])
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), ["OVERSIRE-2", "OVERSIRE-1", "OVERSIRE-3"])
        r.d.queue.reorder(r.project, keys: [])
        XCTAssertNil(r.d.queue.lane(r.project)?.pins)
        XCTAssertEqual(r.d.queue.lanes.first?.entries.map(\.key), Self.mapOrder, "the map order again")
    }

    func testLaneWithNoPinsEncodesNoPinsKey() throws {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = .sortedKeys
        let old = String(decoding: try enc.encode(lane), as: UTF8.self)
        XCTAssertFalse(old.contains("pins"), old)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try dec.decode(QueueLane.self, from: Data(old.utf8)).pins, nil, "a lane of the old JSON has no pins")
        XCTAssertNil(QueueLane(project: "p", identifier: "P").pins, "the default is nil, not an empty list")
        let pinned = QueueLane(project: lane.project, identifier: "OVERSIRE", pins: ["OVERSIRE-5"])
        let json = try enc.encode(pinned)
        XCTAssertEqual(String(decoding: json, as: UTF8.self), #"{"entries":[],"identifier":"OVERSIRE","pins":["OVERSIRE-5"],"project":"plane:ocral:p1"}"#)
        XCTAssertEqual(try dec.decode(QueueLane.self, from: json), pinned)
    }

    // MARK: OVERSIRE-1089: many keys in one call

    /// A store that counts the puts of each collection.
    private final class SpyStore: Store, @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [String: Int] = [:]

        func puts(_ collection: String) -> Int { lock.withLock { counts[collection] ?? 0 } }
        func all<R: StoreRecord>(_ type: R.Type) async throws -> [R] { [] }
        func get<R: StoreRecord>(_ type: R.Type, id: String) async throws -> R? { nil }
        func put<R: StoreRecord>(_ record: R) async throws { lock.withLock { counts[R.collection, default: 0] += 1 } }
        func delete<R: StoreRecord>(_ type: R.Type, id: String) async throws {}
        func changes() async -> AsyncStream<StoreChange> { AsyncStream { $0.finish() } }
    }

    /// A queue on a fake tracker with OVERSIRE-1 to 6 (Urgent, Medium, High, High, High, None) and SLING-1 and 2 (High).
    /// The lane has no graph: it keeps the priority order. P1 is Urgent, P2 is High and P3 is Medium.
    @MainActor
    private func manyRig(writes: StoreWrites? = nil) -> (d: TestAppData, over: String, sling: String) {
        let fake = FakeTracker()
        let d = TestAppData(trackers: EpicRig.Trackers(fake))
        func item(_ key: String, _ priority: String) -> Item {
            Item(id: "i" + key, key: key, title: key, url: "", statusOptionId: "t", fields: ["Priority": priority], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        let states = [StatusOption(id: "t", name: "Todo", color: "", group: "unstarted")]
        func snap(_ ref: ProjectRef, _ identifier: String, _ items: [Item]) -> ProjectSnapshot {
            ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: identifier, title: identifier, url: "", closed: false),
                            statusOptions: states, items: items, fetchedAt: Date())
        }
        let sling = ProjectRef(workspace: "ocral", id: "p2")
        d.projectStore.seed(snap(fake.project, "OVERSIRE", [item("OVERSIRE-1", "Urgent"), item("OVERSIRE-2", "Medium"), item("OVERSIRE-3", "High"),
                                                            item("OVERSIRE-4", "High"), item("OVERSIRE-5", "High"), item("OVERSIRE-6", "None")]))
        d.projectStore.seed(snap(sling, "SLING", [item("SLING-1", "High"), item("SLING-2", "High")]))
        if let writes { d.queue = WorkQueue(writes: writes, store: d.projectStore, agents: d.agentIndex) }
        d.queue.plan = { _ in nil }
        d.queue.mayAct = { false }
        return (d, fake.project.storeKey, sling.storeKey)
    }

    @MainActor
    func testAddManyKeepsTheOrderAsOneBlock() {
        let r = manyRig()
        r.d.queue.add(key: "OVERSIRE-1")
        r.d.queue.add(key: "OVERSIRE-2")
        XCTAssertEqual(r.d.queue.lane(r.over)?.entries.map(\.key), ["OVERSIRE-1", "OVERSIRE-2"], "P1, then P3")
        let result = r.d.queue.add(keys: ["OVERSIRE-5", "OVERSIRE-3", "OVERSIRE-4"], runbook: "ship")
        XCTAssertEqual(result, QueueAddResult(added: ["OVERSIRE-5", "OVERSIRE-3", "OVERSIRE-4"], queued: [], unknown: []))
        let entries = r.d.queue.lane(r.over)?.entries
        XCTAssertEqual(entries?.map(\.key), ["OVERSIRE-1", "OVERSIRE-5", "OVERSIRE-3", "OVERSIRE-4", "OVERSIRE-2"], "the block sits after the P1 item, in the given order")
        XCTAssertEqual(entries?.map(\.runbook), [nil, "ship", "ship", "ship", nil])
        XCTAssertEqual(QueueAddResult.line(["A-1"]), "A-1")
        XCTAssertEqual(QueueAddResult.line(["A-1", "A-2"]), "A-1 and A-2")
        XCTAssertEqual(QueueAddResult.line(["A-1", "A-2", "A-3"]), "A-1, A-2 and A-3")
    }

    @MainActor
    func testAddManySkipsQueuedAndUnknownKeys() {
        let r = manyRig()
        r.d.queue.add(key: "OVERSIRE-1")
        let result = r.d.queue.add(keys: ["oversire-1", "OVERSIRE-9", "OVERSIRE-3", "OVERSIRE-3"])
        XCTAssertEqual(result, QueueAddResult(added: ["OVERSIRE-3"], queued: ["OVERSIRE-1", "OVERSIRE-3"], unknown: ["OVERSIRE-9"]), "the key is not case-sensitive")
        XCTAssertEqual(r.d.queue.lane(r.over)?.entries.map(\.key), ["OVERSIRE-1", "OVERSIRE-3"])
        XCTAssertEqual(r.d.queue.add(keys: ["OVERSIRE-9"]).unknown, ["OVERSIRE-9"])
        XCTAssertFalse(r.d.queue.add(key: "OVERSIRE-9"), "no tracked item")
        XCTAssertTrue(r.d.queue.add(key: "oversire-4"), "one key goes through the same path")
        XCTAssertEqual(r.d.queue.lane(r.over)?.entries.map(\.key), ["OVERSIRE-1", "OVERSIRE-3", "OVERSIRE-4"])
    }

    @MainActor
    func testAddManySplitsByLane() {
        let r = manyRig()
        let result = r.d.queue.add(keys: ["OVERSIRE-1", "SLING-2", "OVERSIRE-2", "SLING-1"])
        XCTAssertEqual(result.added, ["OVERSIRE-1", "SLING-2", "OVERSIRE-2", "SLING-1"], "the result keeps the given order")
        XCTAssertEqual(r.d.queue.lane(r.over)?.entries.map(\.key), ["OVERSIRE-1", "OVERSIRE-2"])
        XCTAssertEqual(r.d.queue.lane(r.sling)?.entries.map(\.key), ["SLING-2", "SLING-1"], "each lane keeps its part of the order")
        XCTAssertEqual(r.d.queue.count, 4)
    }

    @MainActor
    func testAddManySavesOnce() async throws {
        let spy = SpyStore()
        let r = manyRig(writes: StoreWrites(store: spy))
        var changes = 0
        let token = NotificationCenter.default.addObserver(forName: WorkQueue.changed, object: r.d.queue, queue: .main) { _ in changes += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        _ = r.d.queue.add(keys: ["OVERSIRE-1", "OVERSIRE-2", "OVERSIRE-3"])
        XCTAssertEqual(r.d.queue.count, 3)
        await until("the store got the trigger rows") { spy.puts(QueueTrigger.collection) == 3 }
        await flush()
        XCTAssertEqual(spy.puts(QueueLane.collection), 1, "one write of the lane")
        XCTAssertEqual(spy.puts(QueueTrigger.collection), 3, "one trigger row for each new key")
        XCTAssertEqual(changes, 1, "one change")
    }
}
