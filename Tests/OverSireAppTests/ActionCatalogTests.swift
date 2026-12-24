import XCTest
import OverSireCore
import OverSireAI
import OverSireTestKit
@testable import OverSireApp

final class ActionCatalogTests: XCTestCase {
    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "SLING")

    private func seeded() -> TestAppData {
        let d = TestAppData()
        let items = (1...3).map { n in
            Item(id: "i\(n)", key: "SLING-\(n)", title: "Item \(n)", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                 author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        }
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false),
                                            statusOptions: [StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted"),
                                                            StatusOption(id: "s2", name: "Done", color: "#000", group: "completed")],
                                            items: items, fetchedAt: Date()))
        return d
    }

    func testIdsAreUnique() {
        let ids = TestAppData().actions.all.map(\.id)
        XCTAssertEqual(ids.count, Set(ids).count, "repeated: \(Dictionary(grouping: ids) { $0 }.filter { $1.count > 1 }.keys.sorted())")
    }

    func testVendorActionsAreNotSpecs() {
        XCTAssertTrue(TestAppData().actions.all.filter { $0.id.hasPrefix("vendor.") }.isEmpty)
    }

    func testSchemasAreValid() {
        let types: Set<String> = ["string", "integer", "number", "boolean", "array", "object"]
        for s in TestAppData().actions.all {
            XCTAssertTrue(s.id.contains("."), s.id)
            XCTAssertFalse(s.help.isEmpty, s.id)
            XCTAssertEqual(s.input["type"]?.string, "object", s.id)
            let props = s.input["properties"]?.object ?? [:]
            for (k, v) in props {
                XCTAssertTrue(types.contains(v["type"]?.string ?? ""), "\(s.id).\(k)")
                if v["type"]?.string == "array" { XCTAssertNotNil(v["items"], "\(s.id).\(k) has no items") }
            }
            let required = s.input["required"]?.array?.compactMap(\.string) ?? []
            XCTAssertTrue(Set(required).isSubset(of: props.keys), s.id)
        }
    }

    func testKinds() {
        let kind = Dictionary(uniqueKeysWithValues: TestAppData().actions.all.map { ($0.id, $0.kind) })
        for id in ["session.start", "session.plan", "session.send", "pr.approve", "pr.merge", "pr.deleteBranch", "worktree.remove", "intake.delete",
                   "item.closeSubItems", "queue.start"] {
            XCTAssertEqual(kind[id], .outward, id)
        }
        for id in ["queue.setSlots", "machine.installHooks", "machine.remove", "machine.setHome"] { XCTAssertEqual(kind[id], .settings, id) }
        for id in ["session.history", "session.tail", "run.log", "run.explain", "machine.list"] { XCTAssertEqual(kind[id], .read, id) }
    }

    func testEachDomainRowCommandHasASpec() {
        let catalog = TestAppData().actions
        let commands: [RowCommand] = [
            .status(itemId: "i1", optionId: "s2"), .priority(itemId: "i1", priorityId: "high"), .assignMe(itemId: "i1"),
            .startSession(key: "SLING-1"), .run(repo: "o/r", runId: "9", .rerun), .run(repo: "o/r", runId: "9", .rerunFailed),
            .run(repo: "o/r", runId: "9", .cancel), .ignoreFailure(repo: "o/r", runId: "9", true),
            .rerunJob(repo: "o/r", runId: "9", jobId: "3"), .approve(repo: "o/r", number: 1), .merge(repo: "o/r", number: 1),
            .revealCard("c1"), .refreshProject("k"), .favorite(key: "SLING-1", true),
        ]
        for c in commands {
            guard let (id, args) = c.action(key: { _ in "SLING-1" }) else { XCTFail("\(c) has no action"); continue }
            guard let s = catalog.spec(id) else { XCTFail("no spec \(id)"); continue }
            let props = Set(s.input["properties"]?.object?.keys ?? [:].keys)
            let required = Set(s.input["required"]?.array?.compactMap(\.string) ?? [])
            XCTAssertTrue(Set(args.keys).isSubset(of: props), "\(id): \(args.keys.sorted())")
            XCTAssertTrue(required.isSubset(of: args.keys), "\(id) misses \(required.subtracting(args.keys))")
        }
        XCTAssertNil(RowCommand.status(itemId: "gone", optionId: "s2").action(key: { _ in nil }))
        for c: RowCommand in [.open(.home), .copy("x"), .openURL("u"), .sendInput(key: "K"), .explain(repo: "o/r", runId: "1", jobId: nil)] {
            XCTAssertNil(c.action(key: { _ in "K" }), "\(c)")
        }
    }

    func testCapabilityHidesActions() {
        let d = TestAppData()
        XCTAssertFalse(d.actions.supported(d).contains { $0.id == "run.cancel" })
        d.caps = [.cancel]
        XCTAssertTrue(d.actions.supported(d).contains { $0.id == "run.cancel" })
    }

    func testPaletteGivesTheActionsOfThePage() {
        let d = TestAppData()
        let entries = d.actions.palette(.item("SLING-1", .overview), data: d)
        XCTAssertTrue(entries.contains { $0.0.id == "item.setStatus" } == false, "item.setStatus needs a status the route does not give")
        let assign = entries.first { $0.0.id == "item.assignMe" }
        XCTAssertEqual(assign?.1, ["key": .string("SLING-1")])
        XCTAssertFalse(entries.contains { $0.0.kind == .read })
        XCTAssertTrue(d.actions.palette(.home, data: d).isEmpty)
    }

    func testPaletteOnEpicRoute() {
        let d = TestAppData()
        d.caps = [.epics]
        let entries = d.actions.palette(.epic("FAKE", "e1", .overview), data: d)
        let close = entries.first { $0.0.id == "epic.close" }
        XCTAssertEqual(close?.1, ["project": .string("FAKE"), "epic": .string("e1")])
        XCTAssertFalse(entries.contains { $0.0.id == "epic.addItems" }, "epic.addItems needs keys")
    }

    func testQueueActions() async {
        let d = seeded()
        let add = await d.actions.run("queue.add", ActionArgs(.object(["key": .string("sling-1")])))
        XCTAssertEqual(add.summary, "SLING-1 is in the queue of SLING.")
        _ = await d.actions.run("queue.add", ActionArgs(.object(["key": .string("SLING-2")])))
        // OVERSIRE-1091: the lane follows the map, so the queue reads the graph of the project.
        await MainActor.run { Self.followsTheMap(d) }
        let refused = await d.actions.run("queue.move", ActionArgs(.object(["key": .string("SLING-2"), "by": .int(-1)])))
        XCTAssertEqual(refused, .notAllowed("SLING-2 follows the map order. Pin it first: oversire queue pin SLING-2."))
        _ = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("SLING-1")])))
        _ = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("SLING-2")])))
        let order = await MainActor.run { d.queue.lanes.first?.entries.map(\.key) }
        XCTAssertEqual(order, ["SLING-2", "SLING-1"])
        let moved = await d.actions.run("queue.move", ActionArgs(.object(["key": .string("SLING-1"), "by": .int(-1)])))
        XCTAssertEqual(moved, .ok(summary: "SLING-1 is pin 1 of 2 in SLING."))
        let after = await MainActor.run { d.queue.lanes.first?.entries.map(\.key) }
        XCTAssertEqual(after, ["SLING-1", "SLING-2"])
        let stays = await d.actions.run("queue.move", ActionArgs(.object(["key": .string("SLING-1"), "by": .int(-1)])))
        XCTAssertEqual(stays, .ok(summary: "SLING-1 did not move: it is already at that end of the pins."))
        _ = await d.actions.run("queue.remove", ActionArgs(.object(["key": .string("SLING-2")])))
        let left = await MainActor.run { d.queue.contains("SLING-2") }
        XCTAssertFalse(left)
        let none = await d.actions.run("queue.remove", ActionArgs(.object(["key": .string("SLING-9")])))
        guard case .notAllowed = none else { return XCTFail("\(none)") }
    }

    /// Gives the queue of the data the graph of its project, as the app does.
    @MainActor
    private static func followsTheMap(_ d: TestAppData) {
        guard let snap = d.projectStore.snapshots.values.first else { return }
        let g = PlanGraph.build(snap, epics: snap.epics ?? [], relations: [:], signals: PlanSignals(), today: Date(), scope: .project)
        d.queue.plan = { _ in (g, PlanSchedule.build(g)) }
    }

    // OVERSIRE-1091
    func testQueuePinAction() async {
        actor Outlet: EventOutlet {
            var rows: [EventDraft] = []
            func append(_ drafts: [EventDraft]) async { rows += drafts }
            func link(_ links: [ItemLink]) async {}
        }
        let d = seeded()
        let outlet = Outlet()
        d.projectStore.events = EventDesk(outlet: outlet)
        let on = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("sling-2")]), caller: .cli(agent: "codex s1")))
        XCTAssertEqual(on, .ok(summary: "SLING-2 is first in the queue of SLING."), "the key is not case-sensitive")
        let pins = await MainActor.run { d.queue.pins(ref.storeKey) }
        XCTAssertEqual(pins, ["SLING-2"])
        let again = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("SLING-2")])))
        XCTAssertEqual(again, .ok(summary: "SLING-2 is first in the queue of SLING."))
        let off = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("SLING-2"), "off": .bool(true)])))
        XCTAssertEqual(off, .ok(summary: "SLING-2 is not pinned."))
        let none = await MainActor.run { d.queue.pins(ref.storeKey) }
        XCTAssertEqual(none, [])
        let twice = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("SLING-2"), "off": .bool(true)])))
        XCTAssertEqual(twice, .ok(summary: "SLING-2 is not pinned."))
        let unknown = await d.actions.run("queue.pin", ActionArgs(.object(["key": .string("SLING-9")])))
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded item SLING-9."))
        let noKey = await d.actions.run("queue.pin", ActionArgs(.object([:])))
        XCTAssertEqual(noKey, .notAllowed("Give the key of an item, for example OVERSIRE-12."))
        await d.projectStore.events.settled()
        let rows = await outlet.rows
        XCTAssertEqual(rows.map(\.kind), [.queuePinned, .queuePinned], "a pin with no change writes no row")
        XCTAssertEqual(rows.map { $0.payload?["on"] }, [.bool(true), .bool(false)])
        XCTAssertEqual(rows.first?.actorType, .agent)
        XCTAssertEqual(rows.first?.actor, "codex s1")
        XCTAssertEqual(rows.first?.item, "SLING-2")
        XCTAssertEqual(rows.first?.project, "sling")
        XCTAssertEqual(rows.map { EventCatalog.repo.problems($0) }, [[], []])
    }

    // MARK: OVERSIRE-1089: queue.add takes many keys

    private func keys(_ range: ClosedRange<Int>, _ project: String = "SLING") -> JSONValue {
        .array(range.map { .string("\(project)-\($0)") })
    }

    private func queueState(_ d: TestAppData) async -> (count: Int, lanes: [QueueLane]) {
        await MainActor.run { (d.queue.count, d.queue.lanes) }
    }

    func testQueueAddKeysWithShipRunbook() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        let d = seeded()
        let r = await d.actions.run("queue.add", ActionArgs(.object(["keys": keys(1...3), "runbook": .string("ship")])))
        let data: JSONValue = .object(["added": keys(1...3), "queued": .array([]), "unknown": .array([])])
        XCTAssertEqual(r, .ok(summary: "SLING-1, SLING-2 and SLING-3 are in the queue of SLING with Ship.", data: data))
        let entries = await MainActor.run { d.queue.lanes.first?.entries }
        XCTAssertEqual(entries?.map(\.key), ["SLING-1", "SLING-2", "SLING-3"], "the given order")
        XCTAssertEqual(entries?.map(\.runbook), ["ship", "ship", "ship"])
        // Keys of two projects make one sentence for each project.
        let other = ProjectRef(account: ref.account, id: "p2", key: "OTHER")
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: other, identifier: "OTHER", title: "Other", url: "", closed: false),
                                            statusOptions: [], items: [Item(id: "o1", key: "OTHER-1", title: "One", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                                                                         author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)],
                                            fetchedAt: Date()))
        let both = await d.actions.run("queue.add", ActionArgs(.object(["keys": .array([.string("OTHER-1"), .string("sling-4")])]), caller: .cli(agent: "codex s1")))
        XCTAssertEqual(both, .ok(summary: "OTHER-1 is in the queue of OTHER. OverSire has no loaded item SLING-4.",
                                 data: .object(["added": .array([.string("OTHER-1")]), "queued": .array([]), "unknown": .array([.string("SLING-4")])])), "the key is not case-sensitive")
        let state = await queueState(d)
        XCTAssertEqual(state.lanes.map(\.identifier), ["SLING", "OTHER"])
        XCTAssertEqual(state.count, 4)
    }

    func testQueueAddNeedsKeyOrKeys() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        let d = seeded()
        let none = await d.actions.run("queue.add", ActionArgs(.object(["runbook": .string("ship")])))
        XCTAssertEqual(none, .notAllowed("Give key or keys."))
        let both = await d.actions.run("queue.add", ActionArgs(.object(["key": .string("SLING-1"), "keys": keys(2...2)])))
        XCTAssertEqual(both, .notAllowed("Give key or keys."))
        let blank = await d.actions.run("queue.add", ActionArgs(.object(["key": .string(""), "keys": .array([.string("")])])))
        XCTAssertEqual(blank, .notAllowed("Give key or keys."))
        let many = await d.actions.run("queue.add", ActionArgs(.object(["keys": keys(1...51)])))
        XCTAssertEqual(many, .notAllowed("Give at most 50 keys."))
        var state = await queueState(d)
        XCTAssertEqual(state.count, 0, "a refusal adds nothing")
        XCTAssertEqual(state.lanes, [], "a refusal makes no lane")
        // One key stays: it is not case-sensitive.
        let one = await d.actions.run("queue.add", ActionArgs(.object(["key": .string("sling-1")])))
        XCTAssertEqual(one, .ok(summary: "SLING-1 is in the queue of SLING.", data: .object(["added": keys(1...1), "queued": .array([]), "unknown": .array([])])))
        // A comma list is an array too.
        let list = await d.actions.run("queue.add", ActionArgs(.object(["keys": .string("SLING-3, SLING-2")])))
        XCTAssertEqual(list, .ok(summary: "SLING-3 and SLING-2 are in the queue of SLING.", data: .object(["added": .array([.string("SLING-3"), .string("SLING-2")]), "queued": .array([]), "unknown": .array([])])))
        let again = await d.actions.run("queue.add", ActionArgs(.object(["keys": keys(1...2)])))
        XCTAssertEqual(again, .ok(summary: "SLING-1 and SLING-2 are in the queue.", data: .object(["added": .array([]), "queued": keys(1...2), "unknown": .array([])])))
        state = await queueState(d)
        XCTAssertEqual(state.lanes.first?.entries.map(\.key), ["SLING-1", "SLING-3", "SLING-2"])
    }

    func testQueueAddUnknownRunbookAddsNothing() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        let d = seeded()
        let r = await d.actions.run("queue.add", ActionArgs(.object(["keys": keys(1...3), "runbook": .string("nope")])))
        XCTAssertEqual(r, .notAllowed("There is no runbook nope. The runbooks: plan, ship, fix."))
        let state = await queueState(d)
        XCTAssertEqual(state.count, 0)
        XCTAssertEqual(state.lanes, [])
    }

    func testQueueAddWritesOneEventForEachAddedKey() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        actor Outlet: EventOutlet {
            var rows: [EventDraft] = []
            func append(_ drafts: [EventDraft]) async { rows += drafts }
            func link(_ links: [ItemLink]) async {}
        }
        let d = seeded()
        let outlet = Outlet()
        d.projectStore.events = EventDesk(outlet: outlet)
        let r = await d.actions.run("queue.add", ActionArgs(.object(["keys": keys(1...3), "runbook": .string("ship")]), caller: .cli(agent: "codex s1")))
        XCTAssertEqual(r.summary, "SLING-1, SLING-2 and SLING-3 are in the queue of SLING with Ship.")
        await d.projectStore.events.settled()
        var rows = await outlet.rows.filter { $0.kind == .queueAdded }
        XCTAssertEqual(rows.map(\.item), ["SLING-1", "SLING-2", "SLING-3"], "one row for each added key")
        XCTAssertEqual(rows.map { $0.payload?["position"] }, [.int(0), .int(1), .int(2)])
        XCTAssertEqual(rows.map { $0.payload?["batch"] }, [.int(3), .int(3), .int(3)])
        XCTAssertEqual(rows.map { $0.payload?["lane"] }, [.string("SLING"), .string("SLING"), .string("SLING")])
        XCTAssertEqual(rows.map { $0.payload?["runbook"] }, [.string("ship"), .string("ship"), .string("ship")])
        XCTAssertEqual(rows.map(\.project), ["sling", "sling", "sling"])
        XCTAssertEqual(rows.map(\.summary), ["Added SLING-1 to the queue of SLING with Ship", "Added SLING-2 to the queue of SLING with Ship", "Added SLING-3 to the queue of SLING with Ship"])
        XCTAssertEqual(Set(rows.map(\.actorType)), [.agent])
        XCTAssertEqual(Set(rows.map(\.actor)), ["codex s1"])
        XCTAssertEqual(rows.map { EventCatalog.repo.problems($0) }, [[], [], []])
        XCTAssertEqual(Set(rows.map(\.id)).count, 3)
        // A key that the queue had writes no row. One key with no runbook writes one row without `runbook`.
        _ = await d.actions.run("queue.add", ActionArgs(.object(["keys": keys(1...2)])))
        await d.projectStore.events.settled()
        rows = await outlet.rows.filter { $0.kind == .queueAdded }
        XCTAssertEqual(rows.count, 3, "no new row")
        let one = await d.actions.run("queue.add", ActionArgs(.object(["key": .string("OTHER-1")])))
        XCTAssertEqual(one, .notAllowed("OverSire has no loaded item OTHER-1."))
        await d.projectStore.events.settled()
        rows = await outlet.rows.filter { $0.kind == .queueAdded }
        XCTAssertEqual(rows.count, 3, "an unknown key writes no row")
    }

    // OVERSIRE-1092
    func testQueueSetRulesWritesTheProjectSettingAndAnEvent() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let args = ActionArgs(.object(["project": .string("fake"), "startWhen": .string("done"), "afterPlan": .string("stop")]), caller: .cli(agent: "codex s1"))
        let line = "FAKE starts the next item after the one above is done. A plan that passes its review stops for you."
        let r = await rig.d.actions.run("queue.setRules", args)
        XCTAssertEqual(r, .ok(summary: line), "the project key is not case-sensitive")
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").queue, ProjectQueueSettings(startWhen: .done, afterPlan: .stop))
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["fields"], .array([.string("startWhen"), .string("afterPlan")]))
        XCTAssertEqual(row?.payload?["project"], .string("FAKE"))
        XCTAssertEqual(row?.project, "fake")
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])

        // The same value makes no row. A rule that stays makes no field.
        let same = await rig.d.actions.run("queue.setRules", ActionArgs(.object(["project": .string("FAKE"), "startWhen": .string("done")])))
        XCTAssertEqual(same, .ok(summary: line))
        await rig.d.projectStore.events.settled()
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(rows.count, 1, "no change, no row")
        let one = await rig.d.actions.run("queue.setRules", ActionArgs(.object(["project": .string("FAKE"), "afterPlan": .string("ship")])))
        XCTAssertEqual(one, .ok(summary: "FAKE starts the next item after the one above is done. A plan that passes its review goes on to Ship."))
        await rig.d.projectStore.events.settled()
        let after = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after.last?.payload?["fields"], .array([.string("afterPlan")]))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").queue, ProjectQueueSettings(startWhen: .done, afterPlan: .ship), "the other rule stays")

        // queue.list shows the rules of the lane.
        _ = await rig.d.actions.run("queue.add", ActionArgs(.object(["key": .string("fake-1")])))
        let list = await rig.d.actions.run("queue.list", ActionArgs(.object(["project": .string("FAKE")])))
        guard case .ok(_, let data?) = list else { return XCTFail("\(list)") }
        let lanes = try XCTUnwrap(data["lanes"]?.array)
        XCTAssertEqual(lanes.count, 1)
        XCTAssertEqual(lanes.first?["project"], .string("FAKE"))
        XCTAssertEqual(lanes.first?["startWhen"], .string("done"))
        XCTAssertEqual(lanes.first?["afterPlan"], .string("ship"))
    }

    func testQueueSetRulesRefusesAnUnknownValue() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        actor Outlet: EventOutlet {
            var rows: [EventDraft] = []
            func append(_ drafts: [EventDraft]) async { rows += drafts }
            func link(_ links: [ItemLink]) async {}
        }
        let d = seeded()
        let outlet = Outlet()
        d.projectStore.events = EventDesk(outlet: outlet)
        let before = PROJECTS_CFG.local("SLING")
        let start = await d.actions.run("queue.setRules", ActionArgs(.object(["project": .string("SLING"), "startWhen": .string("later")])))
        XCTAssertEqual(start, .notAllowed("startWhen is slot, ciPassed, done or tonight."))
        let plan = await d.actions.run("queue.setRules", ActionArgs(.object(["project": .string("SLING"), "afterPlan": .string("later")])))
        XCTAssertEqual(plan, .notAllowed("afterPlan is ship or stop."))
        let none = await d.actions.run("queue.setRules", ActionArgs(.object(["project": .string("SLING")])))
        XCTAssertEqual(none, .notAllowed("Give a rule to set."))
        let miss = await d.actions.run("queue.setRules", ActionArgs(.object(["project": .string("NOPE"), "startWhen": .string("done")])))
        XCTAssertEqual(miss, .notAllowed("OverSire has no loaded project NOPE."))
        XCTAssertEqual(PROJECTS_CFG.local("SLING"), before, "nothing changes")
        await d.projectStore.events.settled()
        let rows = await outlet.rows
        XCTAssertTrue(rows.isEmpty, "a refusal writes no row")
    }

    func testItemActionsExplainBadArgs() async {
        let d = seeded()
        let missing = await d.actions.run("item.setStatus", ActionArgs(.object(["status": .string("Done")])))
        guard case .notAllowed = missing else { return XCTFail("\(missing)") }
        let unknown = await d.actions.run("item.setStatus", ActionArgs(.object(["key": .string("SLING-404"), "status": .string("Done")])))
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded item SLING-404."))
        let status = await d.actions.run("item.setStatus", ActionArgs(.object(["key": .string("SLING-1"), "status": .string("Shipped")])))
        XCTAssertEqual(status, .notAllowed("SLING has no status Shipped. It has: Todo, Done."))
        let action = await d.actions.run("no.such", ActionArgs(.object([:])))
        XCTAssertEqual(action, .notAllowed("No action no.such."))
    }

    func testSetStatusRefusesAParentWithOpenSubItems() async {
        let d = seeded()
        let snap = d.projectStore.snapshots.values.first!
        let child = Item(id: "i9", key: "SLING-9", title: "Child", url: "", statusOptionId: "s1", fields: [:], assignees: [], labels: [],
                         author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false,
                         parentId: "i1")
        d.projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: snap.items + [child], fetchedAt: Date()))
        let r = await d.actions.run("item.setStatus", ActionArgs(.object(["key": .string("SLING-1"), "status": .string("Done")])))
        XCTAssertEqual(r, .notAllowed("SLING-1 has 1 open sub-item. Close it first. Set subItems to true (CLI: --sub-items), or set force to true."))
        let forced = await d.actions.run("item.setStatus", ActionArgs(.object(["key": .string("SLING-1"), "status": .string("Done"), "force": .bool(true)])))
        if case .notAllowed = forced { XCTFail("force passes the check: \(forced)") }
        let open = await d.actions.run("item.setStatus", ActionArgs(.object(["key": .string("SLING-1"), "status": .string("Todo")])))
        if case .notAllowed = open { XCTFail("an open state passes the check: \(open)") }
    }

    func testPageActionsMapToSpecs() {
        let catalog = TestAppData().actions
        let pr: [ChangeAction] = [.approve(nil), .approve("ok"), .requestChanges("fix"), .comment("hi"), .merge(.rebase), .close]
        let intake: [IntakeAction] = [.accept, .decline, .delete, .snooze(until: Date()), .duplicate(of: "i9"),
                                      .update(IntakeEdit(patch: ItemPatch(priority: "high", bodyMarkdown: "## Body")))]
        let pairs = pr.map { $0.action(repo: "o/r", number: 3) } + intake.compactMap { $0.action(project: "k", id: "w1") }
        XCTAssertEqual(pairs.count, pr.count + intake.count)
        for (id, args) in pairs {
            guard let s = catalog.spec(id) else { XCTFail("no spec \(id)"); continue }
            let required = Set(s.input["required"]?.array?.compactMap(\.string) ?? [])
            XCTAssertTrue(required.isSubset(of: args.keys), "\(id) misses \(required.subtracting(args.keys))")
            XCTAssertTrue(Set(args.keys).isSubset(of: s.input["properties"]?.object?.keys ?? [:].keys), id)
        }
        XCTAssertEqual(ChangeAction.merge(.rebase).action(repo: "o/r", number: 3).args["method"], .string("rebase"))
        XCTAssertEqual(IntakeAction.update(IntakeEdit(patch: ItemPatch(priority: "low"))).action(project: "k", id: "w1")?.args["priority"], .string("low"))
        let wide = IntakeAction.update(IntakeEdit(patch: ItemPatch(title: "x"))).action(project: "k", id: "w1")
        XCTAssertEqual(wide?.id, "intake.edit")
        XCTAssertEqual(wide?.args["patch"]?["title"], .string("x"))
        let other = ItemRef(project: ProjectRef(workspace: "w", id: "p"), id: "i2", key: "K-2", url: URL(string: "https://x/K-2")!)
        let related = IntakeAction.update(IntakeEdit(patch: ItemPatch(priority: "low"), relations: [ItemRelation(kind: .blocks, item: other)])).action(project: "k", id: "w1")
        XCTAssertEqual(related?.id, "intake.edit")
        XCTAssertEqual(related?.args["patch"]?["priority"], .string("low"))
        XCTAssertEqual(related?.args["relations"]?.array?.count, 1)
        XCTAssertNil(related?.args["priority"], "an edit with relations sends one patch")
    }

    func testDomainActionsRefuseUnknownTargets() async {
        let d = seeded()
        let cases: [(String, [String: JSONValue], String)] = [
            ("worktree.remove", ["key": .string("SLING-1")], "SLING-1 has nothing to remove that is safe."),
            ("question.answer", ["id": .string("q9"), "answer": .string("yes")], "No open question q9."),
            ("status.approve", ["key": .string("SLING-1")], "No session result for SLING-1."),
            ("pr.deleteBranch", ["repo": .string("o/r"), "number": .int(4)], "OverSire has no loaded PR o/r#4."),
            ("plan.accept", ["id": .string("s9")], "No open plan change s9."),
            ("intake.accept", ["project": .string("SLING"), "id": .string("w1")], "Plane has no intake."),
            ("session.start", ["key": .string("SLING-1"), "machine": .string("far-away-mac")], "session.start runs on this Mac. Use order.start for far-away-mac."),
            ("queue.setSlots", ["project": .string("NOPE"), "slots": .int(2)], "OverSire has no loaded project NOPE."),
        ]
        for (id, args, want) in cases {
            let r = await d.actions.run(id, ActionArgs(.object(args)))
            XCTAssertEqual(r, .notAllowed(want), id)
        }
    }

    // OVERSIRE-1088: Plan N together is one interactive session. The keys are not case-sensitive, and they belong to one project.
    func testSessionPlanActionStarts() async throws {
        let d = seeded()
        let rt = FakeRuntime()
        let saved = PROJECTS_CFG
        PROJECTS_CFG = ProjectsConfig()
        defer { PROJECTS_CFG = saved }
        await MainActor.run {
            d.agentIndex.runtime = { rt }
            d.agentIndex.hold = true
            PROJECTS_CFG.orca.roots[ref.storeKey] = "/src/sling"
        }
        let args = ActionArgs(.object(["keys": .array([.string("sling-1"), .string("SLING-2")]), "why": .string("They ship together.")]))
        let r = await d.actions.run("session.plan", args)
        XCTAssertEqual(r, .ok(summary: "One Plan session for SLING-1 and SLING-2 starts in sling."), "the keys are not case-sensitive")
        let sent = try XCTUnwrap(rt.launches.first)
        XCTAssertEqual(rt.launches.count, 1)
        XCTAssertEqual(sent.key, "plan:SLING-1+SLING-2")
        XCTAssertEqual(sent.title, "Plan · SLING-1 +1")
        XCTAssertEqual(sent.tab?.key, "plan:SLING-1+SLING-2", "no shared epic: an own tab")
        XCTAssertEqual(sent.repo, "/src/sling")
        XCTAssertTrue(sent.prompt.contains("Plan SLING-1 and SLING-2 together, in this order. They ship together. Do not write code."), sent.prompt)
        let spec = try XCTUnwrap(d.actions.spec("session.plan"))
        XCTAssertEqual(spec.kind, .outward)
        XCTAssertEqual(spec.input["required"], .array([.string("keys")]))
        XCTAssertEqual(spec.input["properties"]?["keys"]?["type"], .string("array"))
        XCTAssertTrue(AppCalls.humanOnly.contains("session.plan"), "a human starts a session")
    }

    func testSessionPlanActionRefusesKeysOfTwoProjects() async {
        let d = seeded()
        let car = ProjectRef(account: ref.account, id: "p2", key: "CAR")
        let other = Item(id: "c1", key: "CAR-1", title: "Adapter", url: "", statusOptionId: nil, fields: [:], assignees: [], labels: [],
                         author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
        d.projectStore.seed(ProjectSnapshot(summary: ProjectSummary(ref: car, identifier: "CAR", title: "Carromator", url: "", closed: false),
                                            statusOptions: [], items: [other], fetchedAt: Date()))
        let plan: ([String]) -> ActionArgs = { ActionArgs(.object(["keys": .array($0.map(JSONValue.string))])) }
        let two = await d.actions.run("session.plan", plan(["SLING-1", "car-1"]))
        XCTAssertEqual(two, .notAllowed("CAR-1 is not an item of the same project."))
        let many = await d.actions.run("session.plan", plan((1...21).map { "SLING-\($0)" }))
        XCTAssertEqual(many, .notAllowed("Plan together takes at most 20 items. Give fewer keys."))
        let unknown = await d.actions.run("session.plan", plan(["SLING-9"]))
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded item SLING-9."))
        let none = await d.actions.run("session.plan", ActionArgs(.object([:])))
        XCTAssertEqual(none, .notAllowed("Give at least one item key."))
        XCTAssertTrue(d.actions.palette(.item("SLING-1", .overview), data: d).filter { $0.0.id == "session.plan" }.isEmpty,
                      "the item page cannot give the keys")
    }

    // MARK: Epics

    private func args(_ o: [String: JSONValue]) -> ActionArgs { ActionArgs(.object(o)) }

    func testEpicActionsNeedTheCapability() {
        let d = TestAppData()
        let ids = ["item.setEpic", "epic.list", "epic.create", "epic.update", "epic.close", "epic.addItems", "epic.removeItems", "epic.show", "epic.plan", "epic.scope", "epic.autoClose"]
        XCTAssertEqual(d.actions.all.filter { $0.id.hasPrefix("epic.") || $0.id == "item.setEpic" }.map(\.id).sorted(), ids.sorted())
        XCTAssertTrue(d.actions.supported(d).filter { ids.contains($0.id) }.isEmpty)
        d.caps = [.epics]
        XCTAssertEqual(d.actions.supported(d).filter { ids.contains($0.id) }.count, ids.count)
    }

    func testSetEpicByTitleAndNone() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        let set = await rig.d.actions.run("item.setEpic", args(["key": .string(key), "epic": .string("review DESK")]))
        XCTAssertEqual(set, .ok(summary: "\(key) is in Review desk."))
        var snap = await rig.snapshot()
        XCTAssertEqual(snap?.epicId(of: rig.items[0].id), rig.epic.id)
        let none = await rig.d.actions.run("item.setEpic", args(["key": .string(key), "epic": .string("none")]))
        XCTAssertEqual(none, .ok(summary: "\(key) is in no epic."))
        snap = await rig.snapshot()
        XCTAssertNil(snap?.epicId(of: rig.items[0].id))
        let bad = await rig.d.actions.run("item.setEpic", args(["key": .string(key), "epic": .string("Nope")]))
        XCTAssertEqual(bad, .notAllowed("FAKE has no epic Nope. It has: e1 Review desk."))
    }

    func testCloseEpicRefusesOpenItems() async throws {
        let rig = try await EpicRig()
        for i in rig.items.prefix(2) { try await rig.fake.setEpic(rig.epic.id, for: i) }
        await rig.reload()
        let close = args(["project": .string("FAKE"), "epic": .string(rig.epic.id.rawValue)])
        let refused = await rig.d.actions.run("epic.close", close)
        XCTAssertEqual(refused, .notAllowed("2 items are open."))
        for i in rig.items.prefix(2) { try await rig.fake.update(i, ItemPatch(status: "s-done")) }
        await rig.reload()
        let ok = await rig.d.actions.run("epic.close", close)
        XCTAssertEqual(ok, .ok(summary: "Epic Review desk is done."))
        let snap = await rig.snapshot()
        XCTAssertEqual(snap?.epic(rig.epic.id)?.state, .done)
    }

    func testCreateItemWithEpic() async throws {
        let rig = try await EpicRig()
        let r = await rig.d.actions.run("item.create", args(["project": .string("FAKE"), "title": .string("New one"), "epic": .string("Review desk")]))
        guard case .ok(let summary, let data) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(summary.hasSuffix(" in Review desk."), summary)
        let key = try XCTUnwrap(data?["key"]?.string)
        await until("the snapshot has the item") { await rig.snapshot()?.items.contains { $0.key == key } == true }
        let snap = await rig.snapshot()
        let made = try XCTUnwrap(snap?.items.first { $0.key == key })
        XCTAssertEqual(made.epicId, rig.epic.id)
        let bad = await rig.d.actions.run("item.create", args(["project": .string("FAKE"), "title": .string("Two"), "epic": .string("Nope")]))
        XCTAssertEqual(bad, .notAllowed("FAKE has no epic Nope. It has: e1 Review desk."))
    }

    func testEpicListCreateUpdateAndAddItems() async throws {
        let rig = try await EpicRig()
        let make = await rig.d.actions.run("epic.create", args(["project": .string("FAKE"), "title": .string("Billing"), "targetDate": .string("2030-01-31")]))
        guard case .ok(_, let data) = make else { return XCTFail("\(make)") }
        let id = try XCTUnwrap(data?["id"]?.string)
        let bad = await rig.d.actions.run("epic.create", args(["project": .string("FAKE"), "title": .string("X"), "targetDate": .string("soon")]))
        XCTAssertEqual(bad, .notAllowed("targetDate must be a date as YYYY-MM-DD."))
        let upd = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Billing"), "state": .string("active"), "targetDate": .string("none")]))
        XCTAssertEqual(upd, .ok(summary: "Epic Billing is updated."))
        let snap = await rig.snapshot()
        XCTAssertEqual(snap?.epic(EpicID(rawValue: id))?.state, .active)
        XCTAssertNil(snap?.epic(EpicID(rawValue: id))?.targetDate)
        let none = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Billing")]))
        XCTAssertEqual(none, .notAllowed("Give a field to change."))
        let keys = rig.items.prefix(2).map { JSONValue.string($0.key) }
        let add = await rig.d.actions.run("epic.addItems", args(["project": .string("FAKE"), "epic": .string(id), "keys": .array(keys)]))
        XCTAssertEqual(add, .ok(summary: "2 items are in Billing."))
        let list = await rig.d.actions.run("epic.list", args(["project": .string("FAKE")]))
        guard case .ok(_, let rows?) = list else { return XCTFail("\(list)") }
        let billing = try XCTUnwrap(rows.array?.first { $0["title"]?.string == "Billing" })
        XCTAssertEqual(billing["progress"]?.string, "0 of 2 done")
        let missing = await rig.d.actions.run("epic.addItems", args(["project": .string("FAKE"), "epic": .string(id), "keys": .array([.string("FAKE-99")])]))
        XCTAssertEqual(missing, .notAllowed("FAKE has no loaded item FAKE-99."))
    }

    func testPostEpicUpdateMarksAndRefreshes() async throws {
        let rig = try await EpicRig()
        let epic: Epic = rig.epic
        _ = await rig.rows(count: 1)
        let ok: Bool = await withCheckedContinuation { c in
            DispatchQueue.main.async {
                rig.d.projectStore.postEpicUpdate(epic, health: .offTrack, note: "Two items slip.", by: EventActor(type: .agent, name: "codex")) { c.resume(returning: $0) }
            }
        }
        XCTAssertTrue(ok)
        let kept = rig.fake.postedUpdates
        XCTAssertEqual(kept.map(\.markdown), ["Two items slip."])
        await until("the view shows the health") { await rig.snapshot()?.epic(epic.id)?.health == .offTrack }
        await until("the mark ends") { await MainActor.run { rig.d.projectStore.writeActors.isEmpty } }
        let missing: Bool = await withCheckedContinuation { c in
            DispatchQueue.main.async {
                var gone = epic
                gone = Epic(id: "nope", title: gone.title, state: .active, url: "", project: gone.project)
                rig.d.projectStore.postEpicUpdate(gone, health: .onTrack, note: "x") { c.resume(returning: $0) }
            }
        }
        XCTAssertFalse(missing)
        await until("the mark ends after a failure") { await MainActor.run { rig.d.projectStore.writeActors.isEmpty } }
    }

    func testUpdateHealthWritesOneRow() async throws {
        let rig = try await EpicRig()
        _ = await rig.rows(count: 1)
        let secret = "Private plan text for the board."
        let r = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Review desk"), "state": .string("active"),
                                                              "health": .string("at_risk"), "note": .string(secret)]))
        XCTAssertEqual(r, .ok(summary: "Epic Review desk is updated."))
        let found = await rig.row(.epicUpdated)
        let row = try XCTUnwrap(found)
        let all = await rig.rows(count: 2)
        XCTAssertEqual(all.filter { $0.kind == .epicUpdated }.count, 1)
        XCTAssertEqual(row.payload?["fields"], .array([.string("state"), .string("health"), .string("note")]))
        XCTAssertEqual(row.payload?["health"], .string("at_risk"))
        XCTAssertEqual(row.payload?["state"], .string("active"))
        XCTAssertFalse(row.summary.contains(secret))
        XCTAssertFalse(String(describing: row.payload).contains(secret))
        let posted = rig.fake.postedUpdates
        XCTAssertEqual(posted.map(\.markdown), [secret])
        XCTAssertEqual(posted.map(\.health), [.atRisk])
        await until("the view shows the state") { await rig.snapshot()?.epic(rig.epic.id)?.state == .active }
        // A health with no note gives a body.
        let bare = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Review desk"), "health": .string("on_track")]))
        XCTAssertEqual(bare, .ok(summary: "Epic Review desk is updated."))
        let after = rig.fake.postedUpdates
        XCTAssertEqual(after.last?.markdown, "Health: On track")
        XCTAssertEqual(after.count, 2)
        let list = await rig.d.actions.run("epic.list", args(["project": .string("FAKE")]))
        guard case .ok(_, let rows?) = list else { return XCTFail("\(list)") }
        XCTAssertEqual(rows.array?.first?["health"]?.string, "on_track")
        let show = await rig.d.actions.run("epic.show", args(["project": .string("FAKE"), "epic": .string("Review desk")]))
        guard case .ok(_, let data?) = show else { return XCTFail("\(show)") }
        XCTAssertEqual(data["health"]?.string, "on_track")
    }

    func testUpdateHealthOnPlaneRefused() async throws {
        let rig = try await EpicRig(capabilities: [.epics])
        let health = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Review desk"), "health": .string("at_risk")]))
        XCTAssertEqual(health, .notAllowed("\(ENV.trackerName(rig.fake.account)) has no epic health."))
        let note = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Review desk"), "note": .string("x")]))
        XCTAssertEqual(note, health)
        let posted = rig.fake.postedUpdates
        XCTAssertTrue(posted.isEmpty)
    }

    func testUpdateBadHealth() async throws {
        let rig = try await EpicRig()
        let bad = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Review desk"), "health": .string("fine"),
                                                                "state": .string("active")]))
        XCTAssertEqual(bad, .notAllowed("No health fine. Use: on_track, at_risk, off_track."))
        let snap = await rig.snapshot()
        XCTAssertEqual(snap?.epic(rig.epic.id)?.state, .planned, "a bad health writes nothing")
        let none = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Review desk")]))
        XCTAssertEqual(none, .notAllowed("Give a field to change."))
    }

    /// An epic made by `epic.create` is usable at once, while the refresh hangs (OVERSIRE-565).
    func testEpicCreateThenAddItemsWhileTheRefreshHangs() async throws {
        let rig = try await EpicRig()
        await MainActor.run { rig.d.projectStore.daemonRead = nil }
        let make = await rig.d.actions.run("epic.create", args(["project": .string("FAKE"), "title": .string("Billing")]))
        guard case .ok(_, let data) = make, let id = data?["id"]?.string else { return XCTFail("\(make)") }
        let keys = rig.items.prefix(2).map { JSONValue.string($0.key) }
        let add = await rig.d.actions.run("epic.addItems", args(["project": .string("FAKE"), "epic": .string(id), "keys": .array(keys)]))
        XCTAssertEqual(add, .ok(summary: "2 items are in Billing."))
        let list = await rig.d.actions.run("epic.list", args(["project": .string("FAKE")]))
        guard case .ok(_, let rows?) = list else { return XCTFail("\(list)") }
        let billing = try XCTUnwrap(rows.array?.first { $0["title"]?.string == "Billing" })
        XCTAssertEqual(billing["progress"]?.string, "0 of 2 done")
        let upd = await rig.d.actions.run("epic.update", args(["project": .string("FAKE"), "epic": .string("Billing"), "state": .string("active")]))
        XCTAssertEqual(upd, .ok(summary: "Epic Billing is updated."))
        _ = await rig.d.actions.run("epic.create", args(["project": .string("FAKE"), "title": .string("Spare")]))
        let close = await rig.d.actions.run("epic.close", args(["project": .string("FAKE"), "epic": .string("Spare")]))
        guard case .ok = close else { return XCTFail("\(close)") }
    }

    private func inEpic(_ rig: EpicRig, _ n: Int) async throws {
        for i in rig.items.prefix(n) { try await rig.fake.setEpic(rig.epic.id, for: i) }
        await rig.reload()
    }

    func testShowGivesSteps() async throws {
        let rig = try await EpicRig()
        try await inEpic(rig, 2)
        let r = await rig.d.actions.run("epic.show", args(["project": .string("FAKE"), "epic": .string("Review desk")]))
        guard case .ok(let summary, let data?) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(summary.hasPrefix("Review desk: 0 of 2 done."), summary)
        let steps = try XCTUnwrap(data["steps"]?.array)
        XCTAssertEqual(steps.compactMap { $0["key"]?.string }.sorted(), rig.items.prefix(2).map(\.key).sorted())
        XCTAssertEqual(steps.first?["number"], .int(1))
        XCTAssertNotNil(steps.first?["start"]?.string)
        XCTAssertEqual(data["members"]?.array?.count, 2)
        XCTAssertEqual(data["progress"]?["total"], .int(2))
        XCTAssertNotNil(data["next"]?.string)
        XCTAssertNotNil(data["forecast"]?["end"]?.string)
        let bad = await rig.d.actions.run("epic.show", args(["project": .string("FAKE"), "epic": .string("Nope")]))
        XCTAssertEqual(bad, .notAllowed("FAKE has no epic Nope. It has: e1 Review desk."))
    }

    func testPlanReportsPartialRelations() async throws {
        let rig = try await EpicRig(items: 5)
        try await inEpic(rig, 5)
        await MainActor.run { for i in rig.items.prefix(2) { rig.d.projectStore.relations.prime(i.key, [], at: Date()) } }
        let r = await rig.d.actions.run("epic.plan", args(["project": .string("FAKE")]))
        guard case .ok(let summary, let data?) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data["relations"]?["loaded"], .int(2))
        XCTAssertEqual(data["relations"]?["total"], .int(5))
        XCTAssertTrue(summary.contains("Relations 2 of 5 loaded"), summary)
        let epics = try XCTUnwrap(data["epics"]?.array)
        XCTAssertEqual(epics.count, 1)
        XCTAssertEqual(epics.first?["steps"]?.array?.count, 5)
        XCTAssertFalse(data["critical"]?.array?.isEmpty ?? true)
        let unknown = await rig.d.actions.run("epic.plan", args(["project": .string("NOPE")]))
        XCTAssertEqual(unknown, .notAllowed("OverSire has no loaded project NOPE."))
    }

    func testRemoveItemsSetsNoEpic() async throws {
        let rig = try await EpicRig()
        try await inEpic(rig, 2)
        let keys = rig.items.prefix(2).map { JSONValue.string($0.key) }
        let cli = ActionArgs(.object(["project": .string("FAKE"), "keys": .array(keys)]), caller: .cli(agent: "codex"))
        let r = await rig.d.actions.run("epic.removeItems", cli)
        XCTAssertEqual(r, .ok(summary: "2 items are in no epic."))
        let snap = await rig.snapshot()
        for i in rig.items.prefix(2) { XCTAssertNil(snap?.epicId(of: i.id)) }
        for i in rig.items.prefix(2) {
            let mark = await rig.mark(i.id)
            XCTAssertEqual(mark?.actorType, .agent)
            XCTAssertEqual(mark?.actor, "codex")
        }
        let missing = await rig.d.actions.run("epic.removeItems", args(["project": .string("FAKE"), "keys": .array([.string("FAKE-99")])]))
        XCTAssertEqual(missing, .notAllowed("FAKE has no loaded item FAKE-99."))
    }

    func testUpdateEpicWritesTheAgent() async throws {
        let rig = try await EpicRig()
        let cli = ActionArgs(.object(["project": .string("FAKE"), "epic": .string("Review desk"), "state": .string("active")]), caller: .cli(agent: "codex"))
        let r = await rig.d.actions.run("epic.update", cli)
        XCTAssertEqual(r, .ok(summary: "Epic Review desk is updated."))
        let rows = await rig.rows(count: 2).filter { $0.kind == .epicUpdated }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.actorType, .agent)
        XCTAssertEqual(rows.first?.actor, "codex")
        XCTAssertEqual(rows.first?.payload?["fields"], .array([.string("state")]))
        XCTAssertEqual(rows.first?.item, rig.epic.eventKey)
    }

    /// The run.* writes go through CIOps, so the agent rights and the de-dup hold for them.
    @MainActor
    func testRunActionsUseCIOps() async {
        let rig = CIOpsTests.Rig()
        rig.rights.set(AgentCIRights(cancel: false, approve: false))
        rig.fake.put(FakeCI.run(id: "1", status: "in_progress", conclusion: nil, attempt: 1))
        let catalog = AppActionCatalog(data: TestAppData(), ci: rig.ops)
        let args = ActionArgs(.object(["repo": .string("fake/app"), "runId": .string("1")]), caller: .cli(agent: "codex"))
        let r = await catalog.run("run.cancel", args)
        guard case .notAllowed = r else { return XCTFail("\(r)") }
        XCTAssertEqual(rig.fake.vendorCalls, 0)
        rig.rights.set(AgentCIRights(cancel: true, approve: false))
        let ok = await catalog.run("run.cancel", args)
        guard case .ok = ok else { return XCTFail("\(ok)") }
        XCTAssertEqual(rig.fake.vendorCalls, 1)
        let rows = await rig.rows(count: 1)
        XCTAssertEqual(rows.first?.kind, .ciCancelled)
        XCTAssertEqual(rows.first?.actor, "codex")
    }

    /// All alerts go through AlertConfirm.
    func testNoAlertOutsideTheHelper() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OverSireApp").standardized
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".swift") && $0 != "alert_confirm.swift" }
        XCTAssertFalse(files.isEmpty)
        let hits = try files.filter { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8).contains("NSAlert(") }
        XCTAssertEqual(hits, [])
    }

    /// Pages run domain changes through the catalog. A UI-only button (copy, open, a form field) keeps its closure.
    func testPagesDoNotCallDomainMutators() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OverSireApp").standardized
        let pages = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter {
            ["_page.swift", "_window.swift", "_tab.swift"].contains(where: $0.hasSuffix) || ["needs_you.swift", "glance.swift", "review_desk.swift"].contains($0)
        }
        XCTAssertGreaterThan(pages.count, 10)
        let mutator = try NSRegularExpression(pattern: #"""
            (projectStore|store)\.(setStatus|assignMe|comment|start|reopen|closeSubItems|triage|relate|setEpic|createEpic|updateEpic|edit|create)\(|tracker\??\.(move|post)\(|\
            (projectStore|store)\.update\(itemId|queue\.(add|remove|move|start)\(|agentIndex\.(send|reveal|start)\(|\
            statusJob\.(approve|hold|markBlocked|snooze)\(|job\.(approve|hold|markBlocked|snooze)\(|questions\.(answer|dismiss)\(|\
            cleaner\.run\(|REPO_CLIENT\.(perform|rerunJob)\(|ciOps\.(rerun|rerunJob|cancel|dispatch|approve)\(|suggestions\.(accept|dismiss)\(
            """#)
        var hits: [String] = []
        for f in pages {
            let lines = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8).components(separatedBy: "\n")
            for (i, l) in lines.enumerated() {
                if mutator.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil { hits.append("\(f):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))") }
            }
        }
        XCTAssertEqual(hits, [], hits.joined(separator: "\n"))
    }

    // OVERSIRE-528
    func testClientForwardsChange() async {
        final class Seen: @unchecked Sendable { var calls: [MemberCallRequest] = [] }
        let d = seeded()
        let seen = Seen()
        d.actions.forward = { r in
            seen.calls.append(r)
            return AppCallResult(id: "m-1", status: .ok, summary: "SLING-1 is Done.")
        }
        d.actions.sourceName = { "mbp" }
        let r = await d.actions.run("item.setStatus", ActionArgs(.object(["key": .string("SLING-1"), "status": .string("Done")])))
        XCTAssertEqual(r, .ok(summary: "SLING-1 is Done."))
        XCTAssertEqual(seen.calls.map(\.action), ["item.setStatus"])
        XCTAssertEqual(seen.calls.first?.args["key"], .string("SLING-1"))
        XCTAssertEqual(d.projectStore.snapshots.values.first?.items.first?.statusOptionId, "s1", "the client changes nothing")
        XCTAssertEqual(d.actions.sentText("item.setStatus"), "Sent to mbp…")
    }

    func testClientKeepsLocalAction() async {
        final class Seen: @unchecked Sendable { var n = 0 }
        let d = seeded()
        let seen = Seen()
        d.actions.forward = { _ in seen.n += 1; return AppCallResult(id: "m", status: .ok, summary: "") }
        for id in ["page.current", "machine.list", "item.get"] {
            _ = await d.actions.run(id, ActionArgs(.object(["key": .string("SLING-1")])))
            XCTAssertNil(d.actions.sentText(id), id)
        }
        XCTAssertEqual(seen.n, 0)
    }

    // OVERSIRE-617
    func testOpenPRForwardedOnClient() async {
        final class Seen: @unchecked Sendable { var ids: [String] = [] }
        let d = seeded()
        let seen = Seen()
        d.actions.forward = { r in seen.ids.append(r.action); return AppCallResult(id: "m", status: .ok, summary: "Done.") }
        d.actions.sourceName = { "mbp" }
        for id in ["review.openPR", "review.mergePR"] {
            XCTAssertTrue(d.actions.forwards(id), id)
            _ = await d.actions.run(id, ActionArgs(.object(["key": .string("SLING-1")])))
        }
        XCTAssertEqual(seen.ids, ["review.openPR", "review.mergePR"])
        XCTAssertTrue(d.actions.forwards("project.review"), "a client reads the review setting of the home")
        XCTAssertFalse(MemberCalls.local.contains("project.review"))
    }

    // OVERSIRE-826
    func testClientForwardsProjectReview() async {
        final class Seen: @unchecked Sendable { var calls: [MemberCallRequest] = [] }
        let d = seeded()
        let seen = Seen()
        let data = JSONValue.object(["project": .string("SLING")])
        d.actions.forward = { r in seen.calls.append(r); return AppCallResult(id: "m", status: .ok, summary: "line", data: data) }
        let r = await d.actions.run("project.review", ActionArgs(.object(["project": .string("SLING")])))
        XCTAssertEqual(r, .ok(summary: "line", data: data))
        XCTAssertEqual(seen.calls.map(\.action), ["project.review"])
        XCTAssertEqual(seen.calls.first?.args["project"], .string("SLING"))
    }

    func testClientMapsErrors() async {
        let d = seeded()
        d.actions.sourceName = { "mbp" }
        let args = ActionArgs(.object(["key": .string("SLING-1"), "body": .string("x")]))
        d.actions.forward = { _ in throw ProviderError.vendor(code: "503", message: "The OverSire app on mbp is not open.") }
        let a = await d.actions.run("item.comment", args)
        XCTAssertEqual(a, .failed("The OverSire app on mbp is not open."))
        d.actions.forward = { _ in throw ProviderError.transport("The Internet connection appears to be offline.") }
        let b = await d.actions.run("item.comment", args)
        XCTAssertEqual(b, .failed("mbp is offline. Try again when it is back."))
        d.actions.forward = { _ in AppCallResult(id: "m", status: .notAllowed, summary: "No.") }
        let c = await d.actions.run("item.comment", args)
        XCTAssertEqual(c, .notAllowed("No."))
    }

    // OVERSIRE-534
    func testClientMapsAnOldHomeRefusal() async throws {
        let d = seeded()
        d.actions.sourceName = { "mbp" }
        let update = "Update OverSire on mbp to use this."
        d.actions.forward = { _ in AppCallResult(id: "m", status: .notAllowed, summary: "No action intake.create.") }
        let a = await d.actions.run("item.comment", ActionArgs(.object([:])))
        XCTAssertEqual(a, .notAllowed(update))
        d.actions.forward = { _ in AppCallResult(id: "m", status: .notAllowed, summary: "mirror.read has no read projectSettings.") }
        let b = await d.actions.run("mirror.read", ActionArgs(.object(["what": .string("projectSettings")])))
        XCTAssertEqual(b, .notAllowed(update))
        do {
            _ = try await d.actions.read(["what": .string("projectSettings")])
            XCTFail("a read of an old home must fail")
        } catch let e as ProviderError {
            XCTAssertEqual(e.message, update)
        }
        d.actions.forward = { _ in AppCallResult(id: "m", status: .notAllowed, summary: "The project is not loaded.") }
        let c = await d.actions.run("item.comment", ActionArgs(.object([:])))
        XCTAssertEqual(c, .notAllowed("The project is not loaded."))
        // OVERSIRE-826: an older home runs project.review as a local action.
        d.actions.forward = { _ in AppCallResult(id: "m", status: .notAllowed, summary: MemberCalls.localRefusal("project.review")) }
        let e = await d.actions.run("project.review", ActionArgs(.object([:])))
        XCTAssertEqual(e, .notAllowed(update))
        d.actions.forward = { _ in AppCallResult(id: "m", status: .notAllowed, summary: MemberCalls.localRefusal("machine.mode")) }
        let f = await d.actions.run("project.review", ActionArgs(.object([:])))
        XCTAssertEqual(f, .notAllowed("machine.mode runs only on the Mac where you click it."))
    }

    // OVERSIRE-536
    func testItemCreateGivesIdAndURL() async throws {
        let rig = try await EpicRig(items: 0, epics: [])
        let r = await rig.d.actions.run("item.create", ActionArgs(.object(["project": .string("FAKE"), "title": .string("Made")])))
        guard case .ok(_, let data?) = r else { return XCTFail("\(r)") }
        let items = try await rig.fake.items(rig.fake.project, since: nil, limit: 10)
        XCTAssertEqual(data["key"]?.string, items.first?.key)
        XCTAssertEqual(data["id"]?.string, items.first?.id)
        XCTAssertEqual(data["url"]?.string, items.first?.url)
    }

    /// The new item sheet makes items through the catalog. A direct `store.create(` fails on a client.
    func testSheetsDoNotCreateItemsDirectly() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OverSireApp").standardized
        let sheets = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix("_sheet.swift") }
        XCTAssertFalse(sheets.isEmpty)
        // A sheet reads people through people.list, so a client gets the people of the home.
        let hits = try sheets.filter {
            let text = try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8)
            return text.contains("tore.create(") || text.contains(".people.details(for:")
        }
        XCTAssertEqual(hits, [])
    }

    /// A client path reads a tracker through the home.
    func testClientPathsDoNotReadTheTrackerDirectly() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OverSireApp").standardized
        // The home runs these, or they hold the home branch. uishots.swift reads for the shots only.
        let home: Set<String> = ["project_store.swift", "project_catalog.swift", "mirror_docs.swift", "main.swift", "AppEnvironment.swift", "plane_writeback.swift", "uishots.swift"]
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter {
            $0.hasSuffix(".swift") && !$0.hasPrefix("actions_") && !home.contains($0)
        }
        XCTAssertGreaterThan(files.count, 50)
        let direct = try NSRegularExpression(pattern: #"(ENV|trackers)\.tracker\(|[sS]tore\??\.tracker\(of:"#)
        var hits: [String] = []
        for f in files {
            let lines = try String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8).components(separatedBy: "\n")
            for (i, l) in lines.enumerated() where direct.firstMatch(in: l, range: NSRange(l.startIndex..., in: l)) != nil {
                hits.append("\(f):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))")
            }
        }
        XCTAssertEqual(hits, [], hits.joined(separator: "\n"))
    }

    // OVERSIRE-530
    func testOfflineRefusesChange() async {
        final class Seen: @unchecked Sendable { var n = 0 }
        let d = seeded()
        let seen = Seen()
        d.actions.forward = { _ in seen.n += 1; return AppCallResult(id: "m", status: .ok, summary: "") }
        d.actions.sourceName = { "mbp" }
        let offline = ClientLink.homeOffline(home: "mbp", since: Date(), data: Date())
        d.actions.linkState = { offline }
        let args = ActionArgs(.object(["key": .string("SLING-1"), "status": .string("Done")]))
        let r = await d.actions.run("item.setStatus", args)
        XCTAssertEqual(r, .notAllowed("mbp is offline. Try again when it is back."))
        XCTAssertEqual(seen.n, 0, "an offline client sends nothing")
        XCTAssertFalse(d.actions.available("item.setStatus"))
        for spec in d.actions.all where d.actions.forwards(spec.id) {
            XCTAssertEqual(d.actions.available(spec.id), spec.kind == .read, spec.id)
        }
        d.actions.linkState = { .appClosed(home: "mbp", data: nil) }
        XCTAssertEqual(d.actions.refusal("item.setStatus"), "The OverSire app on mbp is not open.")
        d.actions.linkState = { .live(updated: Date(), items: 1, repos: 1) }
        XCTAssertTrue(d.actions.available("item.setStatus"))
    }

    func testOfflineAllowsLocal() async {
        let d = seeded()
        d.actions.forward = { _ in AppCallResult(id: "m", status: .ok, summary: "") }
        d.actions.linkState = { .homeOffline(home: "mbp", since: Date(), data: nil) }
        for id in MemberCalls.local where d.actions.spec(id) != nil {
            XCTAssertTrue(d.actions.available(id), id)
        }
        XCTAssertTrue(d.actions.available("item.get"), "a read stays on")
        XCTAssertTrue(d.actions.available("machine.mode"), "a client can switch back to Full")
    }

    func testFullModeRunsHere() async {
        let d = seeded()
        XCTAssertNil(d.actions.sentText("item.setStatus"))
        XCTAssertFalse(d.actions.forwards("item.setStatus"))
    }

    // OVERSIRE-1252: an action with no body goes to the daemon in both modes.
    func testNoBodyGoesToTheDaemon() async {
        let d = seeded()
        let catalog = AppActionCatalog(data: d, extra: [ActionSpec(id: "test.daemon", title: "T", help: "", kind: .change)])
        let alone = await catalog.run("test.daemon", ActionArgs())
        XCTAssertEqual(alone, .notAllowed("The OverSire daemon does not answer. Open Settings › Machines."))
        catalog.forward = { _ in AppCallResult(id: "m", status: .ok, summary: "Done.") }
        for full in [true, false] {
            catalog.full = full
            let r = await catalog.run("test.daemon", ActionArgs())
            XCTAssertEqual(r, .ok(summary: "Done."), "full \(full)")
            XCTAssertEqual(catalog.forwards("item.setStatus"), !full, "full \(full)")
        }
    }

    // OVERSIRE-1023: the home Mac cannot be a client, so the command refuses it with the reason of the Mode row.
    func testMachineModeRefusesTheHome() async {
        var sw = ModeSwitch()
        sw.write = { _ in XCTFail("the home does not change its mode") }
        sw.relaunch = { XCTFail("the home does not restart") }
        sw.state = { MachinesModel.Mode(mode: .full, home: "mbp", enabled: false, reason: MachinesModel.homeReason, holder: nil, keptAccounts: 0) }
        let r = await sw.run(ActionArgs(.object(["mode": .string("client")])))
        XCTAssertEqual(r, .notAllowed("This Mac is the home. The home runs in Full mode."))
    }

    // OVERSIRE-1023: each row of machine.list names the role of its machine.
    @MainActor
    func testMachineListGivesTheRole() async throws {
        let c = MachinesController.shared
        let saved = c.snapshot
        defer { c.use(saved) }
        var s = MachinesSnapshot()
        s.group = Group(id: "g", name: "My machines", home: "mbp", version: 1,
                        members: [GroupMember(machine: "mbp", host: "mbp", addrs: [], port: 7690, roles: ["serve"], joinedAt: Date()),
                                  GroupMember(machine: "mini", host: "mini", addrs: [], port: 7690, roles: ["serve", "runner"], joinedAt: Date())],
                        devices: [])
        c.use(s)
        let r = await TestAppData().actions.run("machine.list", ActionArgs(.object([:])))
        guard case .ok(_, let data?) = r else { return XCTFail("\(r)") }
        let rows = data.array ?? []
        XCTAssertEqual(rows.compactMap { $0.object?["machine"]?.string }, ["mbp", "mini"])
        XCTAssertEqual(rows.compactMap { $0.object?["role"]?.string }, ["home", "worker"])
        XCTAssertEqual(rows.compactMap { $0.object?["home"]?.bool }, [true, false], "the old field stays")
    }

    // OVERSIRE-524
    func testMachineModeIsASettingsAction() {
        let spec = TestAppData().actions.all.first { $0.id == "machine.mode" }
        XCTAssertEqual(spec?.kind, .settings)
    }

    func testMachineModeWritesEvent() async {
        actor Outlet: EventOutlet {
            var rows: [EventDraft] = []
            func append(_ drafts: [EventDraft]) async { rows += drafts }
            func link(_ l: [ItemLink]) async {}
        }
        final class Calls: @unchecked Sendable {
            var written: [AppMode] = []
            var relaunches = 0
        }
        let outlet = Outlet(), calls = Calls()
        let desk = EventDesk(outlet: outlet)
        desk.machine = { "mba" }
        let mode = MachinesModel.Mode(mode: .full, home: "mbp", enabled: true, reason: nil, holder: "mbp", keptAccounts: 2)
        var sw = ModeSwitch(state: { mode }, write: { calls.written.append($0) }, desk: { desk }, relaunch: { calls.relaunches += 1 }, settle: {})
        let client = ActionArgs(.object(["mode": .string("client")]))

        let agent = await sw.run(ActionArgs(.object(["mode": .string("client")]), caller: .cli(agent: "claude s1")))
        guard case .notAllowed = agent else { return XCTFail("\(agent)") }
        let same = await sw.run(ActionArgs(.object(["mode": .string("full")])))
        XCTAssertEqual(same.summary, "This Mac is in full mode already.")
        XCTAssertTrue(calls.written.isEmpty)

        let done = await sw.run(client)
        guard case .ok = done else { return XCTFail("\(done)") }
        XCTAssertEqual(calls.written, [.client])
        XCTAssertEqual(calls.relaunches, 1)
        for _ in 0..<200 where await outlet.rows.isEmpty { try? await Task.sleep(nanoseconds: 5_000_000) }
        let rows = await outlet.rows
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .appModeChanged)
        XCTAssertEqual(rows.first?.payload?["mode"], .string("client"))
        XCTAssertEqual(rows.first?.payload?["home"], .string("mbp"))

        let off = MachinesModel.Mode(mode: .full, home: nil, enabled: false, reason: "Join a group to use client mode.", holder: nil, keptAccounts: 0)
        sw.state = { off }
        let blocked = await sw.run(client)
        XCTAssertEqual(blocked, .notAllowed("Join a group to use client mode."))
        XCTAssertEqual(calls.written, [.client], "a disabled switch writes nothing")

        let back = MachinesModel.Mode(mode: .client, home: "mbp", enabled: false, reason: "x", holder: nil, keptAccounts: 2)
        sw.state = { back }
        let full = await sw.run(ActionArgs(.object(["mode": .string("full")])))
        guard case .ok = full else { return XCTFail("\(full)") }
        XCTAssertEqual(calls.written, [.client, .full], "a client can always go back to Full")
    }
}
