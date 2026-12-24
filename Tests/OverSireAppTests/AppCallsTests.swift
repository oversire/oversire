import OverSireCore
import XCTest
@testable import OverSireApp

final class AppCallsTests: XCTestCase {
    actor Posted {
        var results: [AppCallResult] = []
        var callers: [ActionCaller] = []
        func add(_ r: AppCallResult) { results.append(r) }
        func saw(_ c: ActionCaller) { callers.append(c) }
    }

    func testRunsAllowedAction() async throws {
        let rig = try await EpicRig()
        let posted = Posted()
        let calls = AppCalls(catalog: rig.d.actions) { await posted.add($0) }
        await calls.handle(AppCall(id: "c1", action: "epic.list", args: .object(["project": .string("FAKE")])))
        let r = await posted.results
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r.first?.id, "c1")
        XCTAssertEqual(r.first?.status, .ok)
        XCTAssertEqual(r.first?.data?.array?.first?["title"]?.string, "Review desk")
    }

    // OVERSIRE-1238
    func testAccountChangeFlushesBeforeThePost() async {
        actor Order {
            var steps: [String] = []
            func add(_ s: String) { steps.append(s) }
        }
        let rows: [(action: String, outcome: ActionResult, flushes: Bool)] = [
            ("vendorAccount.add", .ok(summary: "added"), true),
            ("vendorAccount.add", .failed("no"), true),
            ("vendorAccount.remove", .ok(summary: "removed"), true),
            ("vendorAccount.list", .ok(summary: "list"), false),
        ]
        for row in rows {
            let order = Order()
            let outcome = row.outcome
            let spec = ActionSpec(id: row.action, title: "T", help: "", kind: .outward) { _ in outcome }
            let calls = AppCalls(catalog: ActionList([spec]), flush: { await order.add("flush") }) { _ in await order.add("post") }
            await calls.handle(AppCall(id: "c", action: row.action, args: .object([:])))
            let steps = await order.steps
            XCTAssertEqual(steps, row.flushes ? ["flush", "post"] : ["post"], row.action)
        }
    }

    // OVERSIRE-1252: the app never sends on a call that it got.
    func testFrameWithNoBodyIsRefused() async {
        let posted = Posted()
        let catalog = AppActionCatalog(data: TestAppData(), extra: [ActionSpec(id: "test.daemon", title: "T", help: "", kind: .change)])
        catalog.forward = { _ in
            XCTFail("a call of a frame went to the daemon")
            return AppCallResult(id: "m", status: .ok, summary: "")
        }
        let calls = AppCalls(catalog: catalog, humanOnly: ["test.daemon", "test.gone"]) { await posted.add($0) }
        await calls.handle(AppCall(id: "a", action: "test.daemon", args: .object([:])))
        await calls.handle(AppCall(id: "b", action: "test.gone", args: .object([:])))
        let click = await MemberCalls().handle(MemberCall(id: "c", action: "test.daemon", args: .object([:]), from: MemberCaller(machine: "mba", name: "Fritz")),
                                               actions: catalog) {}
        let r = await posted.results + [click]
        XCTAssertEqual(r.map(\.status), [.notAllowed, .notAllowed, .notAllowed])
        XCTAssertEqual(Set(r.map(\.summary)), ["Update the OverSire daemon: run oversire update."])
    }

    // OVERSIRE-617
    func testReviewActionsAllowed() {
        for id in ["project.review", "project.setReview", "review.openPR", "review.mergePR"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
    }

    // OVERSIRE-653
    func testProjectLinksAllowed() {
        for id in ["project.links", "project.setLinks"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
    }

    // OVERSIRE-700
    func testProjectArtifactsAllowed() {
        for id in ["project.artifacts", "project.setArtifacts"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
    }

    // OVERSIRE-1079
    func testProjectRunbooksAllowed() {
        for id in ["project.runbooks", "project.setRunbooks"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.guarded.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
    }

    // OVERSIRE-1073
    func testProjectSessionsAllowed() {
        for id in ["project.sessions", "project.setSessions"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.guarded.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
    }

    // OVERSIRE-667
    func testHumanOnlyRefusesAgent() async {
        let posted = Posted()
        let spec = ActionSpec(id: "queue.start", title: "Start", help: "", kind: .outward) { _ in .ok(summary: "ran") }
        let calls = AppCalls(catalog: ActionList([spec]), humanOnly: ["queue.start"]) { await posted.add($0) }
        await calls.handle(AppCall(id: "h", action: "queue.start", args: .object([:])))
        await calls.handle(AppCall(id: "a", action: "queue.start", args: .object([:]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok, .notAllowed])
        XCTAssertEqual(r.last?.summary, "An agent cannot run queue.start. Ask the user to run it.")
    }

    // OVERSIRE-657
    func testWorktreeRemoveIsHumanOnly() async {
        XCTAssertTrue(AppCalls.humanOnly.contains("worktree.remove"))
        XCTAssertFalse(AppCalls.allowed.contains("worktree.remove"))
        XCTAssertNil(AppCalls.excluded["worktree.remove"])
        let posted = Posted()
        let spec = ActionSpec(id: "worktree.remove", title: "Remove", help: "", kind: .outward) { _ in .ok(summary: "removed") }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "h", action: "worktree.remove", args: .object(["key": .string("OVERSIRE-1")])))
        await calls.handle(AppCall(id: "a", action: "worktree.remove", args: .object(["key": .string("OVERSIRE-1")]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok, .notAllowed])
        XCTAssertEqual(r.last?.summary, "An agent cannot run worktree.remove. Ask the user to run it.")
    }

    // OVERSIRE-654
    func testRunbookActionsDecided() {
        let human = ["runbook.delete", "runbook.start", "runbook.stop"]
        let any = ["runbook.list", "runbook.get", "runbook.validate", "runbook.status", "runbook.create", "runbook.update", "runbook.setDefault",
                   "runbook.undo", "runbook.approve", "runbook.pause", "runbook.resume", "runbook.retry", "runbook.skip"]
        for id in human {
            XCTAssertTrue(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.allowed.contains(id), id)
        }
        for id in any {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.guarded.contains(id), id)
        }
        for id in human + any { XCTAssertNil(AppCalls.excluded[id], id) }
        XCTAssertEqual(AppCalls.excluded["runbook.markDone"], "copy of `step done`")
    }

    // OVERSIRE-662
    func testMachineActionsDecided() {
        for id in ["machine.sessions", "session.read", "order.get", "question.answerRemote"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.guarded.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
        for id in ["session.ask", "order.start"] {
            XCTAssertTrue(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.allowed.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
    }

    // OVERSIRE-668
    func testSessionAndQuestionActions() async {
        for id in ["question.list", "question.answer", "question.dismiss", "session.reveal", "session.history", "session.tail",
                   "status.approve", "status.ask", "status.hold", "status.markBlocked", "status.snooze"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.humanOnly.contains(id), id)
        }
        for id in ["session.start", "session.plan", "session.send"] {
            XCTAssertTrue(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.allowed.contains(id), id)
        }
        XCTAssertNil(AppCalls.excluded["session.start"])
        let posted = Posted()
        let spec = ActionSpec(id: "session.send", title: "Send", help: "", kind: .outward) { _ in .ok(summary: "ran") }
        let calls = AppCalls(catalog: ActionList([spec]), humanOnly: ["session.send"]) { await posted.add($0) }
        await calls.handle(AppCall(id: "a", action: "session.send", args: .object([:]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.first?.status, .notAllowed)
    }

    func testAllowsItemReads() {
        for id in ["item.get", "item.list", "item.history", "item.markdown"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
    }

    func testAllowsItemWrites() {
        let ids = ["item.setStatus", "item.setPriority", "item.update", "item.edit", "item.comment", "item.assignMe", "item.assign", "item.start",
                   "item.reopen", "item.create", "item.bindWorktree", "item.relate", "item.link", "item.attach", "project.statuses", "project.labels", "project.people", "search.all",
                   "item.setLabels", "item.setAreas", "project.addLabel", "project.refresh", "intake.create", "people.list", "activity.list"]
        for id in ids { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
        for id in ["item.closeSubItems", "intake.delete"] { XCTAssertFalse(AppCalls.allowed.contains(id), id) }
    }

    // OVERSIRE-660
    func testPRActionsAreGuarded() {
        for id in ["pr.list", "pr.get"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.guarded.contains(id), id)
        }
        for id in ["pr.approve", "pr.requestChanges", "pr.comment", "pr.merge", "pr.close", "pr.deleteBranch"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertTrue(AppCalls.guarded.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
    }

    func testAllowsIntakeActions() {
        for id in ["intake.list", "intake.accept", "intake.decline", "intake.snooze", "intake.merge", "intake.edit"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
        }
        XCTAssertFalse(AppCalls.allowed.contains("intake.delete"))
    }

    // OVERSIRE-663
    func testMiscActionsAreDecided() {
        for id in ["work.context", "item.favorite", "intake.triageAll", "people.get", "project.updateSettings", "insights.summary", "cloud.status", "groom.undo"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.humanOnly.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
        for id in ["item.markRead", "intake.delete", "item.closeSubItems"] {
            XCTAssertTrue(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.allowed.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
    }

    func testRunsPeopleAndActivityLists() async throws {
        let rig = try await EpicRig()
        let posted = Posted()
        let calls = AppCalls(catalog: rig.d.actions) { await posted.add($0) }
        await calls.handle(AppCall(id: "p", action: "people.list", args: .object(["project": .string("FAKE")])))
        await calls.handle(AppCall(id: "a", action: "activity.list", args: .object(["limit": .int(5)])))
        await calls.handle(AppCall(id: "n", action: "people.list", args: .object(["project": .string("NOPE")])))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok, .ok, .notAllowed])
        XCTAssertNotNil(r[0].data?.array)
        XCTAssertNotNil(r[1].data?["entries"]?.array)
    }

    func testCIReadsAllowed() async {
        for id in ["ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
        XCTAssertFalse(AppCalls.allowed.contains("ci.refreshAll"))
        let posted = Posted()
        let read = ActionSpec(id: "ci.log", title: "Log", help: "", kind: .read) { _ in .ok(summary: "log") }
        let write = ActionSpec(id: "ci.refreshAll", title: "Refresh", help: "", kind: .change) { _ in .ok(summary: "ran") }
        let calls = AppCalls(catalog: ActionList([read, write])) { await posted.add($0) }
        await calls.handle(AppCall(id: "a", action: "ci.log", args: .object([:])))
        await calls.handle(AppCall(id: "b", action: "ci.refreshAll", args: .object([:])))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok, .notAllowed])
    }

    func testAllowsCIActions() {
        for id in ["ci.rerun", "ci.rerunJob", "ci.cancel", "ci.dispatch", "ci.approve"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
    }

    // OVERSIRE-661
    func testRunIgnoreAllowedAndFindingFixHumanOnly() async {
        XCTAssertTrue(AppCalls.allowed.contains("run.ignore"))
        XCTAssertFalse(AppCalls.guarded.contains("run.ignore"))
        XCTAssertTrue(AppCalls.humanOnly.contains("finding.fix"))
        XCTAssertFalse(AppCalls.allowed.contains("finding.fix"))
        for id in ["run.ignore", "finding.fix"] { XCTAssertNil(AppCalls.excluded[id], id) }
        let posted = Posted()
        let spec = ActionSpec(id: "finding.fix", title: "Fix", help: "", kind: .outward) { _ in .ok(summary: "made") }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "h", action: "finding.fix", args: .object(["id": .string("vf_1")])))
        await calls.handle(AppCall(id: "a", action: "finding.fix", args: .object(["id": .string("vf_1")]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok, .notAllowed])
        XCTAssertEqual(r.last?.summary, "An agent cannot run finding.fix. Ask the user to run it.")
    }

    // OVERSIRE-659
    func testQueueAndPlanIds() async {
        for id in ["queue.list", "queue.add", "queue.remove", "queue.move", "queue.pin", "plan.list", "plan.accept", "plan.dismiss"] {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
        for id in ["queue.start", "queue.setSlots", "queue.setRules"] {
            XCTAssertTrue(AppCalls.humanOnly.contains(id), id)
            XCTAssertFalse(AppCalls.allowed.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
        let posted = Posted()
        let spec = ActionSpec(id: "queue.setSlots", title: "Slots", help: "", kind: .settings) { _ in .ok(summary: "ran") }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "a", action: "queue.setSlots", args: .object([:]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.notAllowed])
        XCTAssertEqual(r.last?.summary, "An agent cannot run queue.setSlots. Ask the user to run it.")
    }

    // OVERSIRE-1092
    func testQueueSetRulesIsHumanOnly() async {
        XCTAssertTrue(AppCalls.humanOnly.contains("queue.setRules"))
        XCTAssertFalse(AppCalls.allowed.contains("queue.setRules"))
        XCTAssertNil(AppCalls.excluded["queue.setRules"])
        let posted = Posted()
        let spec = ActionSpec(id: "queue.setRules", title: "Rules", help: "", kind: .settings) { _ in .ok(summary: "ran") }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "h", action: "queue.setRules", args: .object([:])))
        await calls.handle(AppCall(id: "a", action: "queue.setRules", args: .object([:]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok, .notAllowed])
        XCTAssertEqual(r.last?.summary, "An agent cannot run queue.setRules. Ask the user to run it.")
    }

    func testRemoteCLIActor() {
        XCTAssertEqual(ActionCaller.remoteCLI(machine: "mba", agent: nil).actor, EventActor(type: .human, name: nil, via: "cli@mba"))
        XCTAssertEqual(ActionCaller.remoteCLI(machine: "mba", agent: "codex").actor, EventActor(type: .agent, name: "codex", via: "cli@mba"))
    }

    // OVERSIRE-1100: the confirm of autopilot.set guards an agent, not AppCalls.
    func testAgentRunsAutopilotSet() async {
        let ids = ["autopilot.get", "autopilot.preview", "autopilot.set", "autopilot.pause", "autopilot.resume", "autopilot.skip", "autopilot.list", "autopilot.pauseAll", "autopilot.resumeAll"]
        for id in ids {
            XCTAssertTrue(AppCalls.allowed.contains(id), id)
            XCTAssertFalse(AppCalls.humanOnly.contains(id), id)
            XCTAssertNil(AppCalls.excluded[id], id)
        }
        XCTAssertTrue(AppCalls.guarded.contains("autopilot.set"))
        XCTAssertEqual(ids.filter { AppCalls.guarded.contains($0) }, ["autopilot.set"])
        let posted = Posted()
        let spec = ActionSpec(id: "autopilot.set", title: "On", help: "", kind: .outward) { _ in .ok(summary: "ran") }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "a", action: "autopilot.set", args: .object(["on": .bool(true)]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.ok], "the action asks you; AppCalls does not refuse the agent")
    }

    func testCICallerReachesTheAction() async {
        let posted = Posted()
        let spec = ActionSpec(id: "ci.cancel", title: "Cancel", help: "", kind: .change) { a in
            await posted.saw(a.caller)
            return .notAllowed("Agents may not cancel runs.")
        }
        let results = Posted()
        let calls = AppCalls(catalog: ActionList([spec])) { await results.add($0) }
        await calls.handle(AppCall(id: "x", action: "ci.cancel", args: .object([:]), agent: "codex"))
        let r = await results.results
        XCTAssertEqual(r.first?.status, .notAllowed)
        let seen = await posted.callers
        XCTAssertEqual(seen, [.cli(agent: "codex")])
    }

    func testRunsItemCommentForCli() async throws {
        let rig = try await EpicRig()
        let item = rig.items[0]
        let posted = Posted()
        let calls = AppCalls(catalog: rig.d.actions) { await posted.add($0) }
        await calls.handle(AppCall(id: "c5", action: "item.comment", args: .object(["key": .string(item.key), "body": .string("Done in the CLI.")]), agent: "codex"))
        let r = await posted.results
        XCTAssertEqual(r.first?.status, .ok, r.first?.summary ?? "")
        let comments = try await rig.fake.comments(item)
        XCTAssertEqual(comments.map(\.body), ["Done in the CLI."])
    }

    func testRunsItemMarkdown() async throws {
        let rig = try await EpicRig()
        let key = rig.items[0].key
        let posted = Posted()
        let calls = AppCalls(catalog: rig.d.actions) { await posted.add($0) }
        await calls.handle(AppCall(id: "c4", action: "item.markdown", args: .object(["key": .string(key)])))
        let r = await posted.results
        XCTAssertEqual(r.first?.status, .ok, r.first?.summary ?? "")
        XCTAssertEqual(r.first?.data?["key"]?.string, key)
        XCTAssertEqual(r.first?.data?["markdown"]?.string?.hasPrefix("# "), true)
    }

    func testMemberActorVia() {
        let c = ActionCaller.member(machine: "mba", name: "Fritz")
        XCTAssertEqual(c.actor, EventActor(type: .human, name: nil, via: "app@mba"))
        XCTAssertEqual(c.actor.via, "app@mba")
        XCTAssertNil(ActionCaller.user.actor.via)
    }

    func testRefusesOtherAction() async {
        let posted = Posted()
        let spec = ActionSpec(id: "page.navigate", title: "Close", help: "", kind: .change) { a in
            await posted.saw(a.caller)
            return .ok(summary: "closed")
        }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "c2", action: "page.navigate", agent: "codex"))
        let r = await posted.results
        XCTAssertEqual(r, [AppCallResult(id: "c2", status: .notAllowed, summary: "The app does not run page.navigate from the CLI.")])
        let ran = await posted.callers
        XCTAssertEqual(ran, [])
    }

    func testCallerIsCli() async {
        let posted = Posted()
        let spec = ActionSpec(id: "epic.close", title: "Close", help: "", kind: .change) { a in
            await posted.saw(a.caller)
            return .failed("no")
        }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "c3", action: "epic.close", agent: "codex"))
        let seen = await posted.callers
        XCTAssertEqual(seen, [.cli(agent: "codex")])
        XCTAssertEqual(seen.first?.actor, EventActor(type: .agent, name: "codex"))
        XCTAssertEqual(ActionCaller.cli(agent: nil).actor, .user)
        let r = await posted.results
        XCTAssertEqual(r.first?.status, .failed)
    }

    func testAllowsVendorActions() {
        for id in ["vendor.list", "vendor.run", "vendor.skill", "vendor.install", "vendor.remove"] { XCTAssertTrue(AppCalls.allowed.contains(id), id) }
        XCTAssertEqual(VendorCalls.actions, ["vendor.list", "vendor.run", "vendor.skill", "vendor.install", "vendor.remove"])
    }

    func testVendorActionsSkipTheCatalog() async {
        let posted = Posted()
        let spec = ActionSpec(id: "vendor.run", title: "Spec", help: "", kind: .change) { _ in .ok(summary: "from the catalog") }
        let world = VendorCalls.World(isClient: { true }, accounts: { [] }, descriptor: { _ in nil }, token: { _ in nil },
                                      projects: { [] }, find: { _ in nil }, inherited: { [:] })
        let vendor = VendorCalls(world: world, events: EventDesk(outlet: NoOutlet()))
        let calls = AppCalls(catalog: ActionList([spec]), vendor: vendor) { await posted.add($0) }
        await calls.handle(AppCall(id: "v1", action: "vendor.run", args: .object(["project": .string("X"), "args": .array([.string("wi")])])))
        let r = await posted.results
        XCTAssertEqual(r.first?.summary, "This Mac is a client. Run the command on the home Mac.")
    }

    func testNoVendorCallsRefuses() async {
        let posted = Posted()
        let spec = ActionSpec(id: "vendor.run", title: "Spec", help: "", kind: .change) { _ in .ok(summary: "from the catalog") }
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "v1", action: "vendor.run", args: .object([:])))
        await calls.handle(AppCall(id: "v2", action: "vendor.list", args: .object([:])))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.notAllowed, .notAllowed])
        XCTAssertEqual(r.first?.summary, "The app does not run vendor.run from the CLI.")
    }

    struct NoOutlet: EventOutlet {
        func append(_ drafts: [EventDraft]) async {}
        func link(_ links: [ItemLink]) async {}
    }

    func testAppStartupActionsDecided() {
        XCTAssertTrue(AppCalls.allowed.contains("app.loginItem"))
        XCTAssertTrue(AppCalls.humanOnly.contains("app.setLoginItem"))
        XCTAssertFalse(AppCalls.allowed.contains("app.setLoginItem"))
        for id in ["app.loginItem", "app.setLoginItem"] {
            XCTAssertNil(AppCalls.excluded[id], id)
            XCTAssertTrue(MemberCalls.local.contains(id), id)
        }
    }

    func testSetLoginItemRefusesAgent() async {
        let posted = Posted()
        let service = FakeLoginItem(.off)
        let spec = AppStartupActions(link: ActionLink(TestAppData()), service: { service }).specs.first { $0.id == "app.setLoginItem" }!
        let calls = AppCalls(catalog: ActionList([spec])) { await posted.add($0) }
        await calls.handle(AppCall(id: "a", action: "app.setLoginItem", args: .object(["on": .bool(true)]), agent: "claude s1"))
        let r = await posted.results
        XCTAssertEqual(r.map(\.status), [.notAllowed])
        XCTAssertEqual(service.registers, 0)
    }

    // OVERSIRE-889
    @MainActor
    func testAgentCannotAddVendorAccount() async {
        let rig = AccountDeskRig()
        let desk = rig.desk
        let specs = VendorAccountActions(link: ActionLink(TestAppData()), desk: { desk }).specs
        for id in ["vendorAccount.add", "vendorAccount.remove"] {
            let posted = Posted()
            let calls = AppCalls(catalog: ActionList(specs)) { await posted.add($0) }
            await calls.handle(AppCall(id: "a", action: id, args: .object(["provider": .string("plane"), "account": .string("acme"), "token": .string("x")]), agent: "claude s1"))
            let r = await posted.results
            XCTAssertEqual(r.map(\.status), [.notAllowed], id)
            XCTAssertTrue(r.first?.summary.hasPrefix("An agent cannot run \(id)") == true, id)
        }
        XCTAssertEqual([rig.state.saved.count, rig.state.removed.count], [0, 0])
    }

    @MainActor
    func testAgentCannotChangeTheCloud() async {
        let rig = CloudControlRig()
        let control = rig.control
        rig.state.token = true
        rig.state.url = "https://c.example.com"
        let specs = CloudActions(link: ActionLink(TestAppData()), control: { control }).specs
        for (id, args) in [("cloud.login", ["credential": JSONValue.string("x")]), ("cloud.logout", [:]), ("cloud.setEnabled", ["on": JSONValue.bool(false)])] {
            let posted = Posted()
            let calls = AppCalls(catalog: ActionList(specs)) { await posted.add($0) }
            await calls.handle(AppCall(id: "a", action: id, args: .object(args), agent: "claude s1"))
            let r = await posted.results
            XCTAssertEqual(r.map(\.status), [.notAllowed], id)
            XCTAssertTrue(r.first?.summary.hasPrefix("An agent cannot run \(id)") == true, id)
        }
        XCTAssertEqual([rig.state.connects.count, rig.state.disconnects, rig.state.starts], [0, 0, 0])
    }

    @MainActor
    func testAgentCanListAndCheck() async {
        let rig = AccountDeskRig()
        let desk = rig.desk
        rig.state.accounts = [AccountDeskRig.acme]
        let specs = VendorAccountActions(link: ActionLink(TestAppData()), desk: { desk }).specs
        for (id, args) in [("vendorAccount.list", [:]), ("vendorAccount.check", ["account": JSONValue.string("acme")])] {
            let posted = Posted()
            let calls = AppCalls(catalog: ActionList(specs)) { await posted.add($0) }
            await calls.handle(AppCall(id: "a", action: id, args: .object(args), agent: "claude s1"))
            let r = await posted.results
            XCTAssertEqual(r.map(\.status), [.ok], id)
        }
    }

    // OVERSIRE-936
    private func callerRig() -> (AppCalls, Posted, Posted) {
        let seen = Posted(), results = Posted()
        let spec = ActionSpec(id: "item.list", title: "List", help: "", kind: .read) { a in
            await seen.saw(a.caller)
            return .ok(summary: "listed")
        }
        let calls = AppCalls(catalog: ActionList([spec]), machine: { "mbp" }) { await results.add($0) }
        return (calls, seen, results)
    }

    // OVERSIRE-1028: the client of a daemon credential runs as a remote CLI, as a paired CLI does. The app code does not change.
    func testClientCallRunsAsRemoteCLI() async {
        let (calls, seen, results) = callerRig()
        let daemon = MemberCaller(machine: "mini", name: "oversire on mini", device: "d-7")
        await calls.handle(AppCall(id: "r", action: "item.list", agent: "codex", client: MemberCaller(machine: "mba", name: "oversire CLI on mba", device: "d-1")))
        await calls.handle(AppCall(id: "f", action: "item.list", agent: "codex", client: daemon))
        await calls.handle(AppCall(id: "s", action: "session.start", agent: "codex", client: daemon))
        let callers = await seen.callers
        XCTAssertEqual(callers, [.remoteCLI(machine: "mba", agent: "codex"), .remoteCLI(machine: "mini", agent: "codex")])
        XCTAssertEqual(callers.map { $0.actor.via }, ["cli@mba", "cli@mini"])
        let r = await results.results
        XCTAssertEqual(r.map(\.status), [.ok, .ok, .notAllowed])
    }

    func testCallWithoutClientRunsAsCLI() async {
        let (calls, seen, _) = callerRig()
        await calls.handle(AppCall(id: "l", action: "item.list", agent: "codex"))
        await calls.handle(AppCall(id: "h", action: "item.list"))
        let callers = await seen.callers
        XCTAssertEqual(callers, [.cli(agent: "codex"), .cli(agent: nil)])
    }

    func testClientOfThisMacRunsAsCLI() async {
        let (calls, seen, _) = callerRig()
        await calls.handle(AppCall(id: "t", action: "item.list", client: MemberCaller(machine: "mbp", name: "oversire CLI on mbp")))
        let callers = await seen.callers
        XCTAssertEqual(callers, [.cli(agent: nil)])
    }

    func testRemoteClientCannotRunThisMacActions() async {
        XCTAssertTrue(AppCalls.thisMacOnly.isSubset(of: AppCalls.allowed.union(AppCalls.humanOnly)))
        let ran = Posted(), results = Posted()
        let specs = AppCalls.thisMacOnly.filter { !VendorCalls.actions.contains($0) }.map { id in
            ActionSpec(id: id, title: id, help: "", kind: .settings) { a in
                await ran.saw(a.caller)
                return .ok(summary: "ran")
            }
        }
        let calls = AppCalls(catalog: ActionList(specs), machine: { "mbp" }) { await results.add($0) }
        let mba = MemberCaller(machine: "mba", name: "oversire CLI on mba")
        for id in AppCalls.thisMacOnly.sorted() { await calls.handle(AppCall(id: id, action: id, client: mba)) }
        let r = await results.results
        XCTAssertEqual(r.map(\.status), Array(repeating: .notAllowed, count: AppCalls.thisMacOnly.count))
        XCTAssertEqual(r.first { $0.id == "cloud.login" }?.summary, "cloud.login runs only from a CLI on mbp.")
        let none = await ran.callers
        XCTAssertTrue(none.isEmpty)
        await calls.handle(AppCall(id: "here", action: "cloud.login", client: MemberCaller(machine: "mbp", name: "oversire CLI on mbp")))
        await calls.handle(AppCall(id: "plain", action: "cloud.login"))
        let local = await results.results.suffix(2).map(\.status)
        XCTAssertEqual(local, [.ok, .ok])
    }

    // OVERSIRE-1028
    func testStayOnThisMacHoldsThisMacOnly() {
        XCTAssertTrue(AppCalls.thisMacOnly.isSubset(of: AppCalls.stayOnThisMac))
        XCTAssertTrue(AppCalls.stayOnThisMac.contains("app.loginItem"))
        XCTAssertTrue(AppCalls.stayOnThisMac.isSubset(of: AppCalls.allowed.union(AppCalls.humanOnly)))
    }
}
