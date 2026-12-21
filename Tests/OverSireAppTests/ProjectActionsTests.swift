import OverSireAssistant
import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class ProjectActionsTests: XCTestCase {
    private func call(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == id }!
        return await spec.perform(ActionArgs(.object(args)))
    }

    // OVERSIRE-826
    func testReviewDataRoundTrip() throws {
        let r = ProjectReview(project: "SLING", mode: .auto, effective: .pr, detected: "d", root: "/w",
                              repos: [.init(folder: "w", repo: "o/w", base: "dev", githubDefault: "main")],
                              merge: .rebase, shipMerges: false, cleanup: false, line: "- Review: pull request.")
        let data = try XCTUnwrap(ProjectActions.reviewData(r))
        XCTAssertEqual(data.object?["landMerges"], .bool(false))
        XCTAssertEqual(ProjectActions.review(from: data), r)
        XCTAssertNil(ProjectActions.review(from: .object(["x": .int(1)])))
    }

    func testSetNorthStarSavesAndRecords() async throws {
        let rig = try await EpicRig()
        let text = "One quiet place that shows where all my work stands."
        let r = await call(rig, "project.setNorthStar", ["project": .string("FAKE"), "text": .string(text)])
        guard case .ok = r else { return XCTFail("\(r)") }
        let ref = try await rig.summary.ref
        let saved = await MainActor.run { rig.d.memory.vision(of: ref)?.text }
        XCTAssertEqual(saved, text)
        let rows = await rig.rows(count: 1).filter { $0.kind == .projectNorthStarSet }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.actorType, .human)
        XCTAssertEqual(rows.first?.payload?["length"], .int(text.count))
        XCTAssertEqual(rows.first?.project, "fake")

        let read = await call(rig, "project.northStar", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: text, data: .object(["text": .string(text)])))
    }

    func testSetNorthStarTooLong() async throws {
        let rig = try await EpicRig()
        let r = await call(rig, "project.setNorthStar", ["project": .string("FAKE"), "text": .string(String(repeating: "a", count: 501))])
        guard case .failed = r else { return XCTFail("\(r)") }
        let empty = await call(rig, "project.setNorthStar", ["project": .string("FAKE"), "text": .string("  ")])
        guard case .notAllowed = empty else { return XCTFail("\(empty)") }
        let unknown = await call(rig, "project.setNorthStar", ["project": .string("NOPE"), "text": .string("x")])
        guard case .notAllowed = unknown else { return XCTFail("\(unknown)") }
    }

    // OVERSIRE-535
    private func update(_ rig: EpicRig, _ patch: ProjectSettingsPatch) async throws -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == "project.updateSettings" }!
        let args: [String: JSONValue] = ["project": .string("FAKE"), "patch": try MirrorCodec.body(patch)]
        return await spec.perform(ActionArgs(.object(args), caller: .member(machine: "mba", name: "Fritz")))
    }

    func testUpdateSettingsWritesTheEvent() async throws {
        let rig = try await EpicRig()
        let r = try await update(rig, ProjectSettingsPatch(features: [.intake: false]))
        guard case .ok = r else { return XCTFail("\(r)") }
        XCTAssertEqual(rig.fake.patches.count, 1)
        XCTAssertEqual(rig.fake.patches.first?.features, [.intake: false])
        let rows = await rig.rows(count: 1).filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.via, "app@mba")
        XCTAssertEqual(rows.first?.payload?["fields"], .array([.string("features")]))
        XCTAssertEqual(rows.first?.project, "fake")
    }

    func testUpdateSettingsRefusesAFieldThatIsNotEditable() async throws {
        let rig = try await EpicRig()
        rig.fake.editableSettings = [.name]
        let r = try await update(rig, ProjectSettingsPatch(visibility: .public))
        guard case .notAllowed = r else { return XCTFail("\(r)") }
        let empty = try await update(rig, ProjectSettingsPatch())
        XCTAssertEqual(empty, .notAllowed("Give a change."))
        XCTAssertEqual(rig.fake.patches.count, 0, "no tracker call")
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertTrue(rows.isEmpty)
    }

    // OVERSIRE-617
    func testReviewReadReturnsLine() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        var l = ProjectLocalSettings()
        l.orcaRoot = "/nowhere/w"
        l.review.mode = .local
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let r = await call(rig, "project.review", ["project": .string("FAKE")])
        guard case .ok(let summary, let data, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(summary, "- Review: in OverSire. Ship merges locally. No push.")
        XCTAssertEqual(data?["effective"]?.string, "local")
        XCTAssertEqual(data?["project"]?.string, "FAKE")
        XCTAssertEqual(data?["shipMerges"]?.bool, true)
        XCTAssertEqual(data?["landMerges"]?.bool, true, "the old key for an older CLI")

        let miss = await call(rig, "project.review", ["project": .string("NOPE")])
        XCTAssertEqual(miss, .failed("No project matches NOPE. Pass --project."))
    }

    func testSetReviewWritesSettingsChanged() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == "project.setReview" }!
        let args: JSONValue = .object(["project": .string("FAKE"), "mode": .string("pr"), "merge": .string("rebase"), "bases": .object(["app": .string("dev")])])
        let r = await spec.perform(ActionArgs(args, caller: .cli(agent: "codex s1")))
        guard case .ok = r else { return XCTFail("\(r)") }
        let l = PROJECTS_CFG.local("FAKE").review
        XCTAssertEqual(l.mode, .pr)
        XCTAssertEqual(l.merge, .rebase)
        XCTAssertEqual(l.bases, ["app": "dev"])
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row?.project, "fake")
        let fields = row?.payload?["fields"]?.array?.compactMap(\.string).sorted()
        XCTAssertEqual(fields, ["reviewBases", "reviewMerge", "reviewMode"])
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])

        let same = await spec.perform(ActionArgs(.object(["project": .string("FAKE"), "mode": .string("pr")]), caller: .cli(agent: "codex s1")))
        guard case .ok = same else { return XCTFail("\(same)") }
        let n = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }.count
        XCTAssertEqual(n, 1, "no change, no row")
    }

    // OVERSIRE-789: an older CLI sends landMerges. shipMerges wins when the call gives both.
    func testSetReviewTakesOldLandMergesArg() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let r = await call(rig, "project.setReview", ["project": .string("FAKE"), "landMerges": .bool(false)])
        guard case .ok(_, let data, _) = r else { return XCTFail("\(r)") }
        XCTAssertFalse(PROJECTS_CFG.local("FAKE").review.shipMerges)
        XCTAssertEqual(data?["shipMerges"]?.bool, false)
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["fields"]?.array?.compactMap(\.string), ["reviewShipMerges"])

        let both = await call(rig, "project.setReview", ["project": .string("FAKE"), "shipMerges": .bool(true), "landMerges": .bool(false)])
        guard case .ok = both else { return XCTFail("\(both)") }
        XCTAssertTrue(PROJECTS_CFG.local("FAKE").review.shipMerges)
    }

    func testSetReviewBadMode() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let r = await call(rig, "project.setReview", ["project": .string("FAKE"), "mode": .string("both")])
        XCTAssertEqual(r, .failed("mode is auto, local or pr."))
        let m = await call(rig, "project.setReview", ["project": .string("FAKE"), "merge": .string("fast")])
        XCTAssertEqual(m, .failed("merge is squash, merge or rebase."))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").review, ProjectReviewSettings())
    }

    // OVERSIRE-653
    private func setLinks(_ rig: EpicRig, _ args: [String: JSONValue], caller: ActionCaller = .cli(agent: "codex s1")) async -> ActionResult {
        var a = args
        a["project"] = .string("FAKE")
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == "project.setLinks" }!
        return await spec.perform(ActionArgs(.object(a), caller: caller))
    }

    private func strings(_ v: JSONValue?) -> [String]? { v?.array?.compactMap(\.string) }

    func testSetLinksAddsAndWritesEvent() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let r = await setLinks(rig, ["add": .array([.string(" fake/app/ "), .string("Org")])])
        guard case .ok(_, let data, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(strings(data?["github"]), ["fake/app", "Org"])
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").github, ["fake/app", "Org"])
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(strings(row?.payload?["fields"]), ["github"])
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])
    }

    func testSetLinksDuplicateNoRow() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        var l = ProjectLocalSettings()
        l.github = ["Org"]
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let r = await setLinks(rig, ["add": .array([.string("org")])])
        guard case .ok = r else { return XCTFail("\(r)") }
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").github, ["Org"])
        let n = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }.count
        XCTAssertEqual(n, 0)
    }

    func testSetLinksRemoveUnknownRefuses() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        var l = ProjectLocalSettings()
        l.github = ["a", "b/c"]
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let r = await setLinks(rig, ["remove": .array([.string("x/y")])])
        XCTAssertEqual(r, .notAllowed("FAKE has no GitHub link x/y. Links: a, b/c."))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").github, ["a", "b/c"])
        let ok = await setLinks(rig, ["remove": .array([.string("B/C")])])
        guard case .ok = ok else { return XCTFail("\(ok)") }
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").github, ["a"])
        let set = await setLinks(rig, ["set": .array([.string("z")])])
        guard case .ok = set else { return XCTFail("\(set)") }
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").github, ["z"])
        let none = await setLinks(rig, ["set": .array([])])
        guard case .ok = none else { return XCTFail("\(none)") }
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").github, [])
        let both = await setLinks(rig, ["set": .array([.string("z")]), "add": .array([.string("y")])])
        guard case .notAllowed = both else { return XCTFail("\(both)") }
    }

    func testSetLinksBadLinkSavesNothing() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let r = await setLinks(rig, ["add": .array([.string("good/one"), .string("a/b/c")]), "branchTemplate": .string("{key}")])
        XCTAssertEqual(r, .failed("a/b/c is not an org or owner/repo."))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE"), ProjectLocalSettings())
        let empty = await setLinks(rig, [:])
        XCTAssertEqual(empty, .notAllowed("Give a change."))
        let rel = await setLinks(rig, ["root": .string("rel/dir")])
        guard case .failed = rel else { return XCTFail("\(rel)") }
        let n = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }.count
        XCTAssertEqual(n, 0)
    }

    func testSetLinksRootAndBranch() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let r = await setLinks(rig, ["root": .string("/w/fake/"), "branchTemplate": .string("{KEY}-{slug}")])
        guard case .ok(_, let data, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(data?["root"]?.string, "/w/fake")
        XCTAssertEqual(data?["branchTemplate"]?.string, "{KEY}-{slug}")
        let p = try await rig.summary
        XCTAssertEqual(PROJECTS_CFG.orcaRoot(p), "/w/fake")
        XCTAssertEqual(PROJECTS_CFG.orca.roots[p.ref.storeKey], "/w/fake")
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(strings(row?.payload?["fields"])?.sorted(), ["branchTemplate", "orcaRoot"])

        let clear = await setLinks(rig, ["root": .string(""), "branchTemplate": .string("")])
        guard case .ok(_, let cleared, _) = clear else { return XCTFail("\(clear)") }
        XCTAssertNil(cleared?["root"]?.string)
        XCTAssertNil(PROJECTS_CFG.orcaRoot(p))
        XCTAssertNil(PROJECTS_CFG.local("FAKE").branchTemplate)
    }

    func testLinksReadGivesMissing() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        var l = ProjectLocalSettings()
        l.orcaRoot = "/w"
        l.github = ["fake/app"]
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let p = try await rig.summary
        let gits = ["/w/app": "fake/app", "/w/lib": "Fake/lib", "/w/other": "x/other"]
        let files = ReviewFiles(exists: { p in p == "/w" || gits.keys.contains { k in k == p || k + "/.git" == p } },
                                children: { $0 == "/w" ? ["app", "lib", "other"] : [] }, repo: { gits[$0] ?? "" })
        let links = PROJECTS_CFG.links(of: p, files: files)
        XCTAssertEqual(links.missing, ["Fake/lib", "x/other"])
        XCTAssertEqual(links.root, "/w")
        XCTAssertEqual(links.github, ["fake/app"])
        XCTAssertTrue(links.line.hasSuffix("Not linked: Fake/lib, x/other."), links.line)

        _ = await setLinks(rig, ["add": .array([.string("fake")])])
        XCTAssertEqual(PROJECTS_CFG.links(of: p, files: files).missing, ["x/other"])

        let r = await call(rig, "project.links", ["project": .string("FAKE")])
        guard case .ok(let summary, let data, _) = r else { return XCTFail("\(r)") }
        XCTAssertEqual(strings(data?["github"]), ["fake/app", "fake"])
        XCTAssertEqual(summary, "FAKE links: fake/app, fake. Workspace: /w.")
        let miss = await call(rig, "project.links", ["project": .string("NOPE")])
        XCTAssertEqual(miss, .failed("No project matches NOPE. Pass --project."))
    }

    // OVERSIRE-1079
    private func runbooks(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d), undo: RunbookUndo(bus: rig.d.bus)).specs.first { $0.id == id }!
        return await spec.perform(ActionArgs(.object(args), caller: .cli(agent: "codex s1")))
    }

    func testProjectRunbooksReadAndSet() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "mine", name: "Mine", steps: []))
        let rig = try await EpicRig()
        let defaults = JSONValue.object(["project": .string("FAKE"), "plan": .string("plan"), "ship": .string("ship"), "noSpec": .string("plan")])
        let line = "FAKE plans with Plan and ships with Ship. An item with no spec: plan it first."
        let before = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(before, .ok(summary: line, data: defaults))

        let set = await runbooks(rig, "project.setRunbooks", ["project": .string("fake"), "plan": .string("mine"), "noSpec": .string("hold")])
        guard case .ok(let summary, let data, _) = set else { return XCTFail("\(set)") }
        XCTAssertEqual(summary, "FAKE plans with Mine and ships with Ship. An item with no spec: hold it.")
        XCTAssertEqual(data, .object(["project": .string("FAKE"), "plan": .string("mine"), "ship": .string("ship"), "noSpec": .string("hold")]))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").planRunbook, "mine", "only the given values change")
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").noSpec, .hold)
        XCTAssertNil(PROJECTS_CFG.local("FAKE").runbook)
        XCTAssertNil(PROJECTS_CFG.local("FAKE").agent)
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["fields"], .array([.string("planRunbook"), .string("noSpec")]))
        XCTAssertEqual(row?.payload?["project"], .string("FAKE"))
        XCTAssertEqual(row?.project, "fake")
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])

        // The read gives the same values back. With dirs, the folder of the caller picks the project.
        let read = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: summary, data: data))
        let folder = await runbooks(rig, "project.runbooks", ["dirs": .array([.string("/nowhere")])])
        XCTAssertEqual(folder, .failed("No project matches /nowhere. Pass --project."))

        // "" is the default: a value that is the default already makes no field. The agent makes one.
        let cleared = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "ship": .string(""), "agent": .string("codex")])
        guard case .ok(_, let data2, _) = cleared else { return XCTFail("\(cleared)") }
        XCTAssertEqual(data2, .object(["project": .string("FAKE"), "plan": .string("mine"), "ship": .string("ship"), "noSpec": .string("hold"), "agent": .string("codex")]))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").agent, "codex")
        let same = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "agent": .string("codex"), "ship": .string("")])
        XCTAssertEqual(same, .ok(summary: "FAKE plans with Mine and ships with Ship. An item with no spec: hold it.", data: data2))
        await rig.d.projectStore.events.settled()
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(rows.count, 2, "no change, no row")
        XCTAssertEqual(rows.last?.payload?["fields"], .array([.string("agent")]))

        // A removed custom Plan runbook falls back to Plan. With Plan gone too, the line and the data say that there is none.
        PROJECTS_CFG.runtime.runbooks.removeAll { $0.id == "mine" }
        let fallback = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(fallback, .ok(summary: "FAKE plans with Plan and ships with Ship. An item with no spec: hold it.",
                                     data: .object(["project": .string("FAKE"), "plan": .string("plan"), "ship": .string("ship"), "noSpec": .string("hold"), "agent": .string("codex")])))
        PROJECTS_CFG.runtime.runbooks.removeAll { $0.id == "plan" }
        let gone = await runbooks(rig, "project.runbooks", ["project": .string("FAKE")])
        XCTAssertEqual(gone, .ok(summary: "FAKE plans with no runbook and ships with Ship. An item with no spec: hold it.",
                                 data: .object(["project": .string("FAKE"), "ship": .string("ship"), "noSpec": .string("hold"), "agent": .string("codex")])))
    }

    func testSetRunbooksRefusesAnUnknownRunbookAndAgent() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let before = PROJECTS_CFG.local("FAKE")
        let plan = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "plan": .string("nope"), "ship": .string("ship")])
        XCTAssertEqual(plan, RunbookActions.unknown("nope"))
        let ship = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "ship": .string("NOPE")])
        guard case .notAllowed(let m) = ship, m.hasPrefix("There is no runbook NOPE. The runbooks: plan, ship, fix.") else { return XCTFail("\(ship)") }
        let agent = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "agent": .string("clause"), "noSpec": .string("hold")])
        XCTAssertEqual(agent, .notAllowed("There is no agent clause. The agents: \(PROJECTS_CFG.runtime.startAgents.joined(separator: ", "))."))
        let rule = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE"), "noSpec": .string("later")])
        XCTAssertEqual(rule, .failed("noSpec is plan or hold."))
        let none = await runbooks(rig, "project.setRunbooks", ["project": .string("FAKE")])
        XCTAssertEqual(none, .notAllowed("Give a change."))
        let miss = await runbooks(rig, "project.setRunbooks", ["project": .string("NOPE"), "plan": .string("plan")])
        XCTAssertEqual(miss, .notAllowed("OverSire has no loaded project NOPE."))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE"), before, "nothing changes")
        await rig.d.projectStore.events.settled()
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertTrue(rows.isEmpty)
    }

    // OVERSIRE-1073
    private func sessions(_ rig: EpicRig, _ id: String, _ args: [String: JSONValue]) async -> ActionResult {
        let spec = ProjectActions(link: ActionLink(rig.d)).specs.first { $0.id == id }!
        return await spec.perform(ActionArgs(.object(args), caller: .cli(agent: "codex s1")))
    }

    func testSessionsReadsTheSetting() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        var l = ProjectLocalSettings()
        l.orcaRoot = "~/Projects/fake"
        PROJECTS_CFG.setLocal("FAKE", l)
        let rig = try await EpicRig()
        let tab = JSONValue.object(["project": .string("FAKE"), "openIn": .string("tab"), "root": .string("~/Projects/fake"), "group": .string(".wt/{key}")])
        let r = await sessions(rig, "project.sessions", ["project": .string("FAKE")])
        XCTAssertEqual(r, .ok(summary: "FAKE sessions open as tabs in ~/Projects/fake: one tab for each epic. Code goes to .wt/{key}.", data: tab))
        // An item key finds the project. A project with no workspace says so.
        let byKey = await sessions(rig, "project.sessions", ["key": .string("fake-1")])
        guard case .ok(_, let data, _) = byKey else { return XCTFail("\(byKey)") }
        XCTAssertEqual(data?["project"], .string("FAKE"))
        let p = try await rig.summary
        XCTAssertEqual(PROJECTS_CFG.sessions(of: p).line, "FAKE sessions open as tabs in ~/Projects/fake: one tab for each epic. Code goes to .wt/{key}.")
        let miss = await sessions(rig, "project.sessions", ["project": .string("NOPE")])
        XCTAssertEqual(miss, .failed("No project matches NOPE. Pass --project."))
        let folder = await sessions(rig, "project.sessions", ["dirs": .array([.string("/nowhere")])])
        XCTAssertEqual(folder, .failed("No project matches /nowhere. Pass --project."))
    }

    func testSetSessionsWritesTheEvent() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let rig = try await EpicRig()
        let r = await sessions(rig, "project.setSessions", ["project": .string("fake"), "openIn": .string("workspace")])
        XCTAssertEqual(r, .ok(summary: "FAKE sessions open in an own Orca workspace for each item. Code goes to .wt/{key}.",
                              data: .object(["project": .string("FAKE"), "openIn": .string("workspace"), "group": .string(".wt/{key}")])))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").sessionsIn, .workspace)
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").planRunbook, nil, "the other settings stay")
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["fields"], .array([.string("sessionsIn")]))
        XCTAssertEqual(row?.payload?["project"], .string("FAKE"))
        XCTAssertEqual(row?.project, "fake")
        XCTAssertEqual(row?.actorType, .agent)
        XCTAssertEqual(row?.actor, "codex s1")
        XCTAssertEqual(row.map { EventCatalog.repo.problems($0) }, [])

        // The same value makes no row. A bad value changes nothing.
        let same = await sessions(rig, "project.setSessions", ["project": .string("FAKE"), "openIn": .string("workspace")])
        guard case .ok = same else { return XCTFail("\(same)") }
        await rig.d.projectStore.events.settled()
        let rows = await rig.outlet.rows.filter { $0.kind == .projectSettingsChanged }
        XCTAssertEqual(rows.count, 1, "no change, no row")
        let bad = await sessions(rig, "project.setSessions", ["project": .string("FAKE"), "openIn": .string("card")])
        XCTAssertEqual(bad, .failed("openIn is tab or workspace."))
        let none = await sessions(rig, "project.setSessions", ["project": .string("FAKE")])
        XCTAssertEqual(none, .notAllowed("Give a change."))
        let miss = await sessions(rig, "project.setSessions", ["project": .string("NOPE"), "openIn": .string("tab")])
        XCTAssertEqual(miss, .notAllowed("OverSire has no loaded project NOPE."))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").sessionsIn, .workspace)
        let back = await sessions(rig, "project.setSessions", ["project": .string("FAKE"), "openIn": .string("Tab")])
        XCTAssertEqual(back.summary, "FAKE sessions open as tabs: one tab for each epic. Code goes to .wt/{key}.", "the key is not case-sensitive")
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").sessionsIn, .tab)
    }

    // OVERSIRE-1077: the agent of the sessions and its model.
    func testSetSessionsSetsAgentAndModel() async throws {
        let saved = PROJECTS_CFG, savedOrca = OrcaAgentBook.shared.agents()
        defer { PROJECTS_CFG = saved; OrcaAgentBook.shared.seed(savedOrca) }
        OrcaAgentBook.shared.seed([RuntimeAgent(id: "opencode", name: "OpenCode")])
        let rig = try await EpicRig()
        let tab = JSONValue.object(["project": .string("FAKE"), "openIn": .string("tab"), "group": .string(".wt/{key}"),
                                    "agent": .string("orca:opencode"), "model": .string("opencode-go/deepseek-v4.1-flash")])
        let r = await sessions(rig, "project.setSessions", ["project": .string("FAKE"), "agent": .string("orca:opencode"), "model": .string("opencode-go/deepseek-v4.1-flash")])
        XCTAssertEqual(r, .ok(summary: "FAKE sessions open as tabs: one tab for each epic. Code goes to .wt/{key}. Sessions use orca:opencode with model opencode-go/deepseek-v4.1-flash.", data: tab))
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").agent, "orca:opencode")
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").agentModel, "opencode-go/deepseek-v4.1-flash")
        let row = await rig.row(.projectSettingsChanged)
        XCTAssertEqual(row?.payload?["fields"], .array([.string("agent"), .string("agentModel")]))

        // The read gives both. An agent that is not there changes nothing.
        let read = await sessions(rig, "project.sessions", ["project": .string("FAKE")])
        XCTAssertEqual(read, .ok(summary: "FAKE sessions open as tabs: one tab for each epic. Code goes to .wt/{key}. Sessions use orca:opencode with model opencode-go/deepseek-v4.1-flash.", data: tab))
        let bad = await sessions(rig, "project.setSessions", ["project": .string("FAKE"), "agent": .string("orca:nope")])
        XCTAssertEqual(bad, .notAllowed("There is no agent orca:nope. The agents: \(ProjectActions.agentNames().joined(separator: ", "))."))
        XCTAssertTrue(ProjectActions.agentNames().suffix(1) == ["orca:opencode"], "the Orca agents come after the Start menu")

        // An empty value clears a setting. A blank is empty.
        let cleared = await sessions(rig, "project.setSessions", ["project": .string("FAKE"), "agent": .string("  "), "model": .string("")])
        guard case .ok = cleared else { return XCTFail("\(cleared)") }
        XCTAssertNil(PROJECTS_CFG.local("FAKE").agent)
        XCTAssertNil(PROJECTS_CFG.local("FAKE").agentModel)
        XCTAssertEqual(PROJECTS_CFG.local("FAKE").sessionsIn, .tab, "the other settings stay")
    }
}
