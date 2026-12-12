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
}
