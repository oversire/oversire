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
        for id in ["session.start", "session.plan", "session.send", "pr.approve", "pr.merge", "worktree.remove", "intake.delete",
                   "item.closeSubItems", "queue.start"] {
            XCTAssertEqual(kind[id], .outward, id)
        }
        for id in ["queue.setSlots", "machine.installHooks", "machine.remove", "machine.setHome"] { XCTAssertEqual(kind[id], .settings, id) }
        XCTAssertEqual(kind["machine.list"], .read)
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

    // MARK: Epics

    private func args(_ o: [String: JSONValue]) -> ActionArgs { ActionArgs(.object(o)) }

    func testEpicActionsNeedTheCapability() {
        let d = TestAppData()
        let ids = ["item.setEpic", "epic.create", "epic.update", "epic.close", "epic.addItems", "epic.autoClose"]
        XCTAssertEqual(d.actions.all.filter { $0.id.hasPrefix("epic.") || $0.id == "item.setEpic" }.map(\.id).sorted(), ids.sorted())
        XCTAssertTrue(d.actions.supported(d).filter { ids.contains($0.id) }.isEmpty)
        d.caps = [.epics]
        XCTAssertEqual(d.actions.supported(d).filter { ids.contains($0.id) }.count, ids.count)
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
            suggestions\.(accept|dismiss)\(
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
        for id in ["page.current", "machine.list"] {
            _ = await d.actions.run(id, ActionArgs(.object(["key": .string("SLING-1")])))
            XCTAssertNil(d.actions.sentText(id), id)
        }
        XCTAssertEqual(seen.n, 0)
    }

    // OVERSIRE-617
    func testClientReadsTheReviewSettingOfTheHome() async {
        let d = seeded()
        d.actions.forward = { _ in AppCallResult(id: "m", status: .ok, summary: "Done.") }
        XCTAssertTrue(d.actions.forwards("project.review"), "a client reads the review setting of the home")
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
    }

    /// The new item sheet makes items through the catalog. A direct `store.create(` fails on a client.
    func testSheetsDoNotCreateItemsDirectly() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/OverSireApp").standardized
        let sheets = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix("_sheet.swift") }
        XCTAssertFalse(sheets.isEmpty)
        let hits = try sheets.filter { try String(contentsOf: dir.appendingPathComponent($0), encoding: .utf8).contains("tore.create(") }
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
        for id in d.actions.all.filter({ $0.perform != nil }).map(\.id) {
            XCTAssertTrue(d.actions.available(id), id)
        }
        XCTAssertTrue(d.actions.available("machine.list"), "a read stays on")
        XCTAssertTrue(d.actions.available("machine.mode"), "a client can switch back to Full")
    }

    func testFullModeRunsHere() async {
        let d = seeded()
        XCTAssertNil(d.actions.sentText("question.answer"))
        XCTAssertFalse(d.actions.forwards("question.answer"))
    }

    // OVERSIRE-1252: an action with no body goes to the daemon in both modes.
    func testNoBodyGoesToTheDaemon() async {
        let d = seeded()
        let catalog = AppActionCatalog(data: d, extra: [ActionSpec(id: "test.daemon", title: "T", help: "", kind: .change)])
        let alone = await catalog.run("test.daemon", ActionArgs())
        XCTAssertEqual(alone, .notAllowed("The OverSire daemon does not answer. Open Settings › Machines."))
        catalog.forward = { _ in AppCallResult(id: "m", status: .ok, summary: "Done.") }
        let body = catalog.all.first { $0.perform != nil }!.id
        for full in [true, false] {
            catalog.full = full
            let r = await catalog.run("test.daemon", ActionArgs())
            XCTAssertEqual(r, .ok(summary: "Done."), "full \(full)")
            XCTAssertFalse(catalog.forwards(body), "full \(full)")
        }
    }

    // OVERSIRE-1023: the home Mac cannot be a client, so the command refuses it with the reason of the Mode row.
    func testMachineModeRefusesTheHome() async {
        var sw = ModeSwitch()
        sw.write = { _ in XCTFail("the home does not change its mode") }
        sw.relaunch = { XCTFail("the home does not restart") }
        sw.state = { MachinesModel.Mode(mode: .full, home: "mbp", enabled: false, reason: MachinesModel.homeReason, keptAccounts: 0) }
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
        let mode = MachinesModel.Mode(mode: .full, home: "mbp", enabled: true, reason: nil, keptAccounts: 2)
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

        let off = MachinesModel.Mode(mode: .full, home: nil, enabled: false, reason: "Join a group to use client mode.", keptAccounts: 0)
        sw.state = { off }
        let blocked = await sw.run(client)
        XCTAssertEqual(blocked, .notAllowed("Join a group to use client mode."))
        XCTAssertEqual(calls.written, [.client], "a disabled switch writes nothing")

        let back = MachinesModel.Mode(mode: .client, home: "mbp", enabled: false, reason: "x", keptAccounts: 2)
        sw.state = { back }
        let full = await sw.run(ActionArgs(.object(["mode": .string("full")])))
        guard case .ok = full else { return XCTFail("\(full)") }
        XCTAssertEqual(calls.written, [.client, .full], "a client can always go back to Full")
    }

    /// The daemon compares its answers to `mirror.read` with the same files (`TestMirrorRead`).
    func testTheMirrorReadFixturesDecode() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Contract/fixtures/mirror-read").standardized
        var words: Set<String> = []
        func check<T: Codable & Sendable>(_ word: String, _: T.Type) throws {
            let body = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: folder.appendingPathComponent(word + ".json")))
            XCTAssertNoThrow(try MirrorCodec.value(MirrorRows<T>.self, from: body), word)
            words.insert(word + ".json")
        }
        try check("comments", [Comment].self)
        try check("timeline", [ActivityEntry].self)
        try check("options", ItemOptions.self)
        try check("labels", [StatusOption].self)
        try check("links", [URL].self)
        try check("item", Item.self)
        try check("intakeDetail", IntakeDetail.self)
        try check("intakeDetails", [String: IntakeDetail].self)
        try check("intakeKeys", [String: Int].self)
        try check("projectSettings", ProjectSettingsRead.self)
        try check("attachments", [ItemAttachment].self)
        try check("attachmentLink", String.self)
        try check("images", String.self)
        try check("changeFiles", [ChangeFile].self)
        try check("run", Run.self)
        try check("commitMessage", String.self)
        try check("jobs", [Job].self)
        try check("failures", [Failure].self)
        try check("jobLog", String.self)
        try check("groomChanged", [String].self)
        try check("relations", [String: [ItemRelation]].self)
        XCTAssertEqual(words, Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)))
    }
}
