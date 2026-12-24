import OverSireAI
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// A click of a client runs on the source app as a member (OVERSIRE-528).
final class MemberCallsTests: XCTestCase {
    actor Log {
        var lines: [String] = []
        var callers: [ActionCaller] = []
        func add(_ s: String) { lines.append(s) }
        func saw(_ c: ActionCaller) { callers.append(c) }
    }

    private func call(_ action: String) -> MemberCall {
        MemberCall(id: "m-1", action: action, args: .object(["key": .string("OVERSIRE-12")]), from: MemberCaller(machine: "mba", name: "Fritz"))
    }

    func testRunsAsMember() async {
        let log = Log()
        let spec = ActionSpec(id: "item.setStatus", title: "Set status", help: "", kind: .change) { a in
            await log.saw(a.caller)
            return .ok(summary: "OVERSIRE-12 is Done.", data: .object(["x": .int(1)]))
        }
        let r = await MemberCalls().handle(call("item.setStatus"), actions: ActionList([spec])) {}
        let seen = await log.callers
        XCTAssertEqual(seen, [.member(machine: "mba", name: "Fritz")])
        XCTAssertEqual(r, AppCallResult(id: "m-1", status: .ok, summary: "OVERSIRE-12 is Done.", data: .object(["x": .int(1)])))
    }

    func testCIExplainRunsAsMemberCall() async {
        let log = Log()
        let spec = ActionSpec(id: "ci.explain", title: "Explain", help: "", kind: .read) { a in
            await log.saw(a.caller)
            return .ok(summary: "Cause: x")
        }
        let c = MemberCall(id: "m-2", action: "ci.explain", args: .object(["repo": .string("o/r"), "runId": .string("9")]),
                           from: MemberCaller(machine: "mba", name: "Fritz"), cli: MemberCLI(agent: "claude s1"))
        let r = await MemberCalls().handle(c, actions: ActionList([spec])) {}
        XCTAssertEqual(r.status, .ok)
        let seen = await log.callers
        XCTAssertEqual(seen.count, 1)
    }

    private func cliCall(from machine: String) -> MemberCall {
        MemberCall(id: "m-2", action: "ci.cancel", args: .object([:]), from: MemberCaller(machine: machine, name: "Fritz"), cli: MemberCLI(agent: "codex"))
    }

    private func caller(of call: MemberCall, here: String) async -> [ActionCaller] {
        let log = Log()
        let spec = ActionSpec(id: "ci.cancel", title: "Cancel", help: "", kind: .change) { a in
            await log.saw(a.caller)
            return .ok(summary: "ok")
        }
        var calls = MemberCalls()
        calls.machine = { here }
        _ = await calls.handle(call, actions: ActionList([spec])) {}
        return await log.callers
    }

    func testCliFieldFromOtherMachineIsRemoteCLI() async {
        let seen = await caller(of: cliCall(from: "mba"), here: "mbp")
        XCTAssertEqual(seen, [.remoteCLI(machine: "mba", agent: "codex")])
    }

    func testCliFieldFromThisMacIsCli() async {
        let seen = await caller(of: cliCall(from: "mbp"), here: "mbp")
        XCTAssertEqual(seen, [.cli(agent: "codex")])
    }

    func testRefusesLocalAction() async {
        let log = Log()
        let spec = ActionSpec(id: "machine.mode", title: "Mode", help: "", kind: .settings) { _ in
            await log.add("ran")
            return .ok(summary: "x")
        }
        let r = await MemberCalls().handle(call("machine.mode"), actions: ActionList([spec])) { await log.add("flush") }
        XCTAssertEqual(r.status, .notAllowed)
        XCTAssertEqual(r.summary, "machine.mode runs only on the Mac where you click it.")
        XCTAssertEqual(r.summary, MemberCalls.localRefusal("machine.mode"))
        let lines = await log.lines
        XCTAssertEqual(lines, [])
    }

    /// The answer to the client comes after the daemon took the read of the click, else after 15 s.
    @MainActor func testTheAnswerWaitsForTheOpenReadOfTheDaemon() async {
        for releases in [true, false] {
            let rig = VendorReaderTests.Rig()
            rig.daemon.hold = true
            let reader = rig.reader()
            let spec = ActionSpec(id: "item.setStatus", title: "Set", help: "", kind: .change) { _ in
                await MainActor.run { _ = Task { _ = await reader.read(VendorRefresh(repos: ["o/r"])) } }
                return .ok(summary: "Done.")
            }
            var answered = false
            let call = call("item.setStatus")
            Task {
                _ = await MemberCalls().handle(call, actions: ActionList([spec])) { await reader.settle(limit: .seconds(15)) }
                answered = true
            }
            await until { rig.daemon.sent.count == 1 && rig.timers.pending == 1 }
            XCTAssertFalse(answered)
            if releases { rig.daemon.release() } else { rig.timers.fire(through: 15) }
            await until { answered }
            rig.daemon.release()
        }
    }

    // OVERSIRE-826
    func testProjectReviewRunsOnTheHome() async throws {
        let review = ProjectReview(project: "SLING", mode: .pr, effective: .pr, detected: "d", root: "/w",
                                   repos: [.init(folder: "w", repo: "o/w", base: "dev", githubDefault: "main")], line: "- Review: pull request.")
        let spec = ActionSpec(id: "project.review", title: "Review setting", help: "", kind: .read) { _ in
            .ok(summary: review.line, data: try? JSONValue.encoded(review))
        }
        let r = await MemberCalls().handle(call("project.review"), actions: ActionList([spec])) {}
        XCTAssertEqual(r.status, .ok)
        XCTAssertEqual(ProjectActions.review(from: try XCTUnwrap(r.data)), review)
    }

    // OVERSIRE-536
    func testIntakeCreateGivesTheIntakeItem() async throws {
        let rig = try await EpicRig(items: 0, epics: [])
        let r = await rig.d.actions.run("intake.create", ActionArgs(.object(["project": .string("FAKE"), "title": .string("Ask"), "body": .string("Why?")])))
        guard case .ok(_, let data?) = r else { return XCTFail("\(r)") }
        XCTAssertNotNil(data["key"]?.string)
        XCTAssertNotNil(data["id"]?.string)
        XCTAssertNotNil(data["url"]?.string)
        let intake = try MirrorCodec.value(IntakeItem.self, from: try XCTUnwrap(data["intake"]))
        XCTAssertEqual(intake.name, "Ask")
        let pending = try await rig.fake.intake(rig.fake.project)
        XCTAssertEqual(pending.map(\.id), [intake.id])
        let none = await rig.d.actions.run("intake.create", ActionArgs(.object(["project": .string("NOPE"), "title": .string("x")])))
        XCTAssertEqual(none, .notAllowed("OverSire has no loaded project NOPE."))
    }

    // OVERSIRE-536
    func testAttachToAnItemThatIsNotLoaded() async throws {
        let rig = try await EpicRig(items: 0, epics: [])
        let made = try await rig.fake.createIntake(ItemDraft(title: "New"), in: rig.fake.project)
        XCTAssertNil(rig.d.projectStore.item(key: made.item.key), "the poll has not loaded it")
        let args: [String: JSONValue] = ["key": .string(made.item.key), "project": .string("FAKE"), "id": .string(made.item.id), "url": .string(made.item.url.absoluteString),
                                         "name": .string("a.png"), "mimeType": .string("image/png"), "data": .string(Data("png".utf8).base64EncodedString())]
        let caller = ActionCaller.member(machine: "mba", name: "Fritz")
        let r = await rig.d.actions.run("item.attach", ActionArgs(.object(args), caller: caller))
        guard case .ok = r else { return XCTFail("\(r)") }
        XCTAssertEqual(rig.fake.uploads.map(\.file.name), ["a.png"])
        XCTAssertEqual(rig.fake.uploads.first?.item.id, made.item.id)
        let row = await rig.row(.itemAttachmentAdded)
        XCTAssertEqual(row?.item, made.item.key)
        XCTAssertEqual(row?.via, "app@mba")
        var bare = args
        bare["project"] = nil
        bare["id"] = nil
        let none = await rig.d.actions.run("item.attach", ActionArgs(.object(bare)))
        XCTAssertEqual(none, .notAllowed("OverSire has no loaded item \(made.item.key.uppercased())."))
    }

    func testFlushesBeforeResult() async {
        let log = Log()
        let spec = ActionSpec(id: "item.comment", title: "Comment", help: "", kind: .change) { _ in
            await log.add("run")
            return .ok(summary: "ok")
        }
        let r = await MemberCalls().handle(call("item.comment"), actions: ActionList([spec])) { await log.add("flush") }
        await log.add("post \(r.status.rawValue)")
        let lines = await log.lines
        XCTAssertEqual(lines, ["run", "flush", "post ok"])
    }

    func testMapsFailureAndRefusal() async {
        let failing = ActionSpec(id: "item.edit", title: "Edit", help: "", kind: .change) { _ in .failed("The tracker did not take the change.") }
        let refusing = ActionSpec(id: "pr.merge", title: "Merge", help: "", kind: .outward) { _ in .notAllowed("No PR.") }
        let list = ActionList([failing, refusing])
        let a = await MemberCalls().handle(call("item.edit"), actions: list) {}
        XCTAssertEqual(a.status, .failed)
        XCTAssertNil(a.data)
        let b = await MemberCalls().handle(call("pr.merge"), actions: list) {}
        XCTAssertEqual(b.status, .notAllowed)
        XCTAssertEqual(b.summary, "No PR.")
    }

    func testUnknownActionIsRefused() async {
        let r = await MemberCalls().handle(call("nope.nothing"), actions: ActionList([])) {}
        XCTAssertEqual(r.status, .notAllowed)
    }

    func testLocalIdsAreActions() {
        let ids = Set(TestAppData().actions.all.map(\.id))
        for id in MemberCalls.local { XCTAssertTrue(ids.contains(id), "\(id) is not an action") }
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
        try check("commitMessage", String.self)
        try check("jobs", [Job].self)
        try check("failures", [Failure].self)
        try check("jobLog", String.self)
        try check("groomChanged", [String].self)
        try check("relations", [String: [ItemRelation]].self)
        XCTAssertEqual(words, Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)))
    }

    func testSetStatusWithSubItemsWritesTheEventVia() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        let caller = ActionCaller.member(machine: "mba", name: "Fritz")
        let r = await rig.d.actions.run("item.setStatus", ActionArgs(.object(["key": .string(key), "status": .string("done"), "subItems": .bool(true), "force": .bool(true)]), caller: caller))
        guard case .ok = r else { return XCTFail("\(r)") }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let rows = await rig.outlet.rows.filter { $0.kind == .itemStateChanged }
        XCTAssertEqual(rows.first?.via, "app@mba")
    }

    // OVERSIRE-537
    private func apply(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue], as caller: ActionCaller = .member(machine: "mba", name: "Fritz")) async -> ActionResult {
        await rig.d.actions.run(id, ActionArgs(.object(args), caller: caller))
    }

    func testIntakeEditWithPatchAndRelations() async throws {
        let rig = try await EpicRig()
        let made = try await rig.fake.createIntake(ItemDraft(title: "Idea"), in: rig.fake.project)
        await rig.reload()
        let relation = ItemRelation(kind: .blocks, item: rig.items[0])
        let patch = try MirrorCodec.body(ItemPatch(title: "Better", labels: ["l-bug"]))
        let r = await apply(rig, "intake.edit", ["project": .string("FAKE"), "id": .string(made.intake.id), "patch": patch,
                                                 "relations": try JSONValue.encoded([relation])])
        guard case .ok = r else { return XCTFail("\(r)") }
        let edit = try XCTUnwrap(rig.fake.intakeEdits.first)
        XCTAssertEqual(rig.fake.intakeEdits.count, 1)
        XCTAssertEqual(edit.patch.title, "Better")
        XCTAssertEqual(edit.patch.labels, ["l-bug"])
        XCTAssertEqual(edit.relations, [relation])
    }

    func testItemUpdateWithPatch() async throws {
        let rig = try await EpicRig()
        let item = rig.items[0]
        let patch = try MirrorCodec.body(ItemPatch(priority: "high", labels: ["l-bug"]))
        let r = await apply(rig, "item.update", ["key": .string(item.key), "patch": patch])
        guard case .ok = r else { return XCTFail("\(r)") }
        let got = try await rig.fake.detail(item).item
        XCTAssertEqual(got.labels, ["l-bug"])
        let other = rig.items[1]
        let relation = ItemRelation(kind: .blocks, item: other)
        let both = await apply(rig, "item.update", ["key": .string(item.key), "relations": try JSONValue.encoded([relation])])
        guard case .ok = both else { return XCTFail("\(both)") }
        let kinds = try await rig.fake.relations(of: item).map(\.kind)
        XCTAssertEqual(kinds, [.blocks])
        let none = await apply(rig, "item.update", ["key": .string(item.key)])
        XCTAssertEqual(none, .notAllowed("Give a title, a parent, a start, a due day, an estimate, a patch or relations."))
    }

    func testAddLabelWritesTheEvent() async throws {
        let rig = try await EpicRig()
        let r = await apply(rig, "project.addLabel", ["project": .string("FAKE"), "name": .string("groomed"), "color": .string("#3B82F6")])
        guard case .ok(_, let data?) = r else { return XCTFail("\(r)") }
        let id = try XCTUnwrap(data["id"]?.string)
        let labels = try await rig.fake.settings(rig.fake.project).labels
        XCTAssertTrue(labels.contains { $0.id == id && $0.name == "groomed" })
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["label"], .string("groomed"))
        XCTAssertEqual(row?.via, "app@mba")
        let bad = await apply(rig, "project.addLabel", ["project": .string("FAKE"), "name": .string(" "), "color": .string("#fff")])
        XCTAssertEqual(bad, .notAllowed("Give a name."))
    }

    func testGroomApplyWritesGroomAppliedRows() async throws {
        let rig = try await EpicRig()
        let lines = [GroomResult.Proposal(kind: .done, keys: [rig.items[0].key], reason: "Shipped."),
                     GroomResult.Proposal(kind: .done, keys: [rig.items[1].key], reason: "Also shipped.")]
        let r = await apply(rig, "groom.apply", ["project": .string("FAKE"), "lines": try JSONValue.encoded(lines)])
        guard case .ok(_, let data?) = r else { return XCTFail("\(r)") }
        let out = try MirrorCodec.value(GroomOutcome.self, from: try XCTUnwrap(data["outcome"]))
        XCTAssertEqual(out.written, lines.map(\.id))
        XCTAssertEqual(data["undoable"], .bool(true))
        let status = try await rig.fake.detail(rig.items[0]).item.statusOptionId
        XCTAssertEqual(status, "s-done")
        _ = await rig.rows(count: 3)
        let rows = await rig.outlet.rows.filter { $0.kind == .groomApplied }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows.map(\.item), rig.items.prefix(2).map(\.key))
        XCTAssertEqual(Set(rows.map(\.via)), ["app@mba"])
        XCTAssertEqual(Set(rows.map(\.actorType)), [.agent])
        let journal = await rig.d.groomAgent.journal.last(rig.fake.project.storeKey)
        XCTAssertNotNil(journal)
        let none = await apply(rig, "groom.apply", ["project": .string("NOPE"), "lines": .array([])])
        XCTAssertEqual(none, .notAllowed("OverSire has no loaded project NOPE."))
    }

    func testGroomUndoWritesGroomUndone() async throws {
        let rig = try await EpicRig()
        let none = await apply(rig, "groom.undo", ["project": .string("FAKE")])
        XCTAssertEqual(none, .notAllowed("No Groom to undo in FAKE."))
        let line = GroomResult.Proposal(kind: .done, keys: [rig.items[0].key], reason: "Shipped.")
        _ = await apply(rig, "groom.apply", ["project": .string("FAKE"), "lines": try JSONValue.encoded([line])])
        let r = await apply(rig, "groom.undo", ["project": .string("FAKE")])
        guard case .ok(_, let data?) = r else { return XCTFail("\(r)") }
        let out = try MirrorCodec.value(GroomJournal.UndoOutcome.self, from: data)
        XCTAssertEqual(out.undone.count, 1)
        let status = try await rig.fake.detail(rig.items[0]).item.statusOptionId
        XCTAssertNotEqual(status, "s-done")
        let row = await rig.row(.groomUndone)
        XCTAssertEqual(row?.via, "app@mba")
        XCTAssertEqual(row?.payload?["undone"], .int(1))
    }

    // OVERSIRE-889
    func testAccountActionsAreLocal() {
        for id in ["vendorAccount.add", "vendorAccount.remove"] { XCTAssertTrue(MemberCalls.local.contains(id), id) }
        for id in ["vendorAccount.list", "vendorAccount.check"] { XCTAssertFalse(MemberCalls.local.contains(id), id) }
    }
}
