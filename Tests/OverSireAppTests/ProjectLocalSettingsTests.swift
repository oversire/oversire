import OverSireCore
import XCTest
@testable import OverSireApp

final class ProjectLocalSettingsTests: XCTestCase {
    private let project = ProjectSummary(ref: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "OVERSIRE"),
                                         identifier: "OVERSIRE", title: "OverSire", url: "https://plane/OVERSIRE", closed: false)

    private func decode(_ json: String) throws -> ProjectsConfig {
        try JSONDecoder().decode(ProjectsConfig.self, from: Data(json.utf8))
    }

    func testDecodeWithoutSettings() throws {
        let c = try decode("{}")
        XCTAssertTrue(c.settings.isEmpty)
        XCTAssertEqual(c.local("oversire"), ProjectLocalSettings())
    }

    func testDecodeWithSettings() throws {
        let c = try decode(#"{"settings":{"OVERSIRE":{"icon":"repo:oversire/oversire","github":["oversire"],"muted":true}}}"#)
        let l = c.local("oversire")
        XCTAssertEqual(l.icon, .repo("oversire/oversire"))
        XCTAssertEqual(l.github, ["oversire"])
        XCTAssertTrue(l.muted)
        XCTAssertFalse(l.hidden)
    }

    func testTheFoldIsOnByDefaultAndTheBookSkipsTheProjectsThatTurnItOff() throws {
        XCTAssertTrue(try decode("{}").local("oversire").foldSubitems)
        let c = try decode(#"{"settings":{"SLING":{"foldSubitems":false},"OVERSIRE":{"muted":true}}}"#)
        XCTAssertFalse(c.local("sling").foldSubitems)
        XCTAssertTrue(c.local("oversire").foldSubitems)
        XCTAssertEqual(ReviewBook.settingsFold(c), ReviewFold(on: true, except: ["SLING"]))
    }

    func testCloseDoneEpicsDefaultsOn() throws {
        XCTAssertTrue(try decode("{}").local("oversire").closeDoneEpics)
        XCTAssertTrue(try decode(#"{"settings":{"OVERSIRE":{"muted":true}}}"#).local("oversire").closeDoneEpics)
        var c = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.closeDoneEpics = false
        c.setLocal("OVERSIRE", l)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: JSONEncoder().encode(c))
        XCTAssertFalse(back.local("oversire").closeDoneEpics)
    }

    // OVERSIRE-617
    func testReviewDefaultsWhenMissing() throws {
        let l = try decode(#"{"settings":{"OVERSIRE":{"muted":true}}}"#).local("oversire")
        XCTAssertEqual(l.review, ProjectReviewSettings())
        XCTAssertEqual(l.review.mode, .auto)
        XCTAssertEqual(l.review.merge, .squash)
        XCTAssertTrue(l.review.shipMerges)
        XCTAssertTrue(l.review.cleanup)
        XCTAssertTrue(l.review.bases.isEmpty)
    }

    func testReviewRoundTrip() throws {
        var c = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.review = ProjectReviewSettings()
        l.review.mode = .pr
        l.review.bases = ["oversire": "main", "cli": "dev"]
        l.review.merge = .rebase
        l.review.shipMerges = false
        l.review.cleanup = false
        c.setLocal("OVERSIRE", l)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.local("oversire").review, l.review)
    }

    // OVERSIRE-789: the old key landMerges is read, and only shipMerges is written.
    func testReviewReadsOldLandMergesKey() throws {
        let old = try decode(#"{"settings":{"OVERSIRE":{"review":{"landMerges":false}}}}"#).local("oversire").review
        XCTAssertFalse(old.shipMerges)
        let json = try XCTUnwrap(String(data: JSONEncoder().encode(old), encoding: .utf8))
        XCTAssertTrue(json.contains(#""shipMerges":false"#), json)
        XCTAssertFalse(json.contains("landMerges"), json)
        let both = try decode(#"{"settings":{"OVERSIRE":{"review":{"landMerges":false,"shipMerges":true}}}}"#).local("oversire").review
        XCTAssertTrue(both.shipMerges)
    }

    func testIconChoiceRoundTrip() throws {
        for i in [IconChoice.auto, .upload, .tracker, .repo("a/b"), .org("a"), .letter] {
            XCTAssertEqual(IconChoice(raw: i.raw), i)
        }
        XCTAssertEqual(IconChoice(raw: "unknown"), .auto)
    }

    func testMigrateRootsKeepsTheOldEntry() {
        var c = ProjectsConfig()
        c.orca.roots[project.ref.storeKey] = "/src/oversire"
        c.migrateRoots([project])
        XCTAssertEqual(c.local("OVERSIRE").orcaRoot, "/src/oversire")
        XCTAssertEqual(c.orca.roots[project.ref.storeKey], "/src/oversire")
        XCTAssertEqual(c.orcaRoot(project), "/src/oversire")
    }

    func testSetOrcaRootWritesBothPlaces() {
        var c = ProjectsConfig()
        c.setOrcaRoot(project, "/x")
        XCTAssertEqual(c.local("OVERSIRE").orcaRoot, "/x")
        XCTAssertEqual(c.orca.roots[project.ref.storeKey], "/x")
    }

    func testCategoryOverride() {
        var c = ProjectsConfig()
        let o = StatusOption(id: "s1", name: "QA", color: "#000", group: "started")
        XCTAssertEqual(c.category(o, project: "OVERSIRE"), o.category)
        var l = c.local("OVERSIRE")
        l.categories["s1"] = .review
        c.setLocal("OVERSIRE", l)
        XCTAssertEqual(c.category(o, project: "oversire"), .review)
    }

    func testBranchName() {
        let item = Item(id: "1", key: "OVERSIRE-55", title: "Project settings: page!", url: "", statusOptionId: nil, fields: [:],
                        assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: .now, activityAt: .now,
                        commentCount: 0, lastComment: nil, mentionsMe: false)
        var l = ProjectLocalSettings()
        XCTAssertEqual(l.branch(for: item), "oversire-55/project-settings-page")
        l.branchTemplate = "feat/{KEY}"
        XCTAssertEqual(l.branch(for: item), "feat/OVERSIRE-55")
    }

    func testNotificationOverrides() {
        var c = ProjectsConfig()
        var muted = ProjectLocalSettings()
        muted.muted = true
        muted.notifications = ProjectNotificationSettings()
        var custom = ProjectLocalSettings()
        var n = ProjectNotificationSettings()
        n.comment.any = true
        n.agentDone = false
        custom.notifications = n
        var plain = ProjectLocalSettings()
        plain.github = ["oversire"]
        c.setLocal("trebi", muted)
        c.setLocal("sling", custom)
        c.setLocal("oversire", plain)
        XCTAssertEqual(c.notificationOverrides, [
            NotificationOverride(key: "SLING", kind: .custom(changes: 2)),
            NotificationOverride(key: "TREBI", kind: .muted),
        ])
        c.setLocal("trebi", ProjectLocalSettings())
        c.setLocal("sling", ProjectLocalSettings())
        XCTAssertTrue(c.notificationOverrides.isEmpty)
    }

    // OVERSIRE-1079
    func testPlanRunbookAndNoSpecRoundTrip() throws {
        var c = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.planRunbook = "plan"
        l.noSpec = .hold
        l.runbook = "ship-fast"
        c.setLocal("CAR", l)
        let data = try JSONEncoder().encode(c)
        let json = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(json.contains(#""planRunbook":"plan""#) && json.contains(#""noSpec":"hold""#) && json.contains(#""runbook":"ship-fast""#), json)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: data)
        XCTAssertEqual(back.local("car"), l)
        XCTAssertEqual(back.noSpec(for: "car"), .hold)
        let plain = try decode(#"{"settings":{"CAR":{"muted":true}}}"#)
        XCTAssertNil(plain.local("CAR").planRunbook)
        XCTAssertNil(plain.local("CAR").noSpec)
        XCTAssertNil(plain.local("CAR").runbook)
        XCTAssertEqual(plain.noSpec(for: "CAR"), .planFirst, "a config with no new keys plans an item with no spec first")
        XCTAssertEqual(plain.noSpec(for: "NOWHERE"), .planFirst)
        XCTAssertEqual(NoSpecRule.allCases.map(\.rawValue), ["plan", "hold"])
        XCTAssertEqual(RunbookRole.allCases, [.plan, .ship])
    }

    // OVERSIRE-1079: before, a project had one default runbook. Plan as the one default now means "Plan with".
    func testAnOldPlanDefaultMovesToPlanWith() throws {
        let moved = try decode(#"{"settings":{"CAR":{"runbook":"plan"}}}"#).local("CAR")
        XCTAssertEqual(moved.planRunbook, "plan")
        XCTAssertNil(moved.runbook)
        let only = try decode(#"{"settings":{"CAR":{"runbook":"plan-only"}}}"#).local("CAR")
        XCTAssertEqual(only.planRunbook, "plan-only")
        XCTAssertNil(only.runbook)
        let both = try decode(#"{"settings":{"CAR":{"runbook":"plan","planRunbook":"mine"}}}"#).local("CAR")
        XCTAssertEqual(both.planRunbook, "mine")
        XCTAssertEqual(both.runbook, "plan", "runbook stays when planRunbook has a value")
        let ship = try decode(#"{"settings":{"CAR":{"runbook":"full"}}}"#).local("CAR")
        XCTAssertEqual(ship.runbook, "full", "a Ship default stays")
        XCTAssertNil(ship.planRunbook)
    }

    // OVERSIRE-1092
    func testQueueSettingsDecodeWithDefaults() throws {
        XCTAssertNil(try decode(#"{"settings":{"CAR":{"muted":true}}}"#).local("CAR").queue, "no queue key gives nil")
        XCTAssertNil(try decode(#"{"settings":{"CAR":{"queue":"later"}}}"#).local("CAR").queue, "a value of the wrong type gives nil")
        let empty = try decode(#"{"settings":{"CAR":{"queue":{}}}}"#).local("CAR").queue
        XCTAssertEqual(empty, ProjectQueueSettings())
        XCTAssertEqual(empty?.startWhen, .slot)
        XCTAssertEqual(empty?.afterPlan, .ship)
        let unknown = try decode(#"{"settings":{"CAR":{"queue":{"startWhen":"later","afterPlan":"maybe"}}}}"#).local("CAR").queue
        XCTAssertEqual(unknown, ProjectQueueSettings(), "an unknown value gives the default")
        let set = try decode(#"{"settings":{"CAR":{"queue":{"startWhen":"done","afterPlan":"stop"}}}}"#).local("CAR").queue
        XCTAssertEqual(set, ProjectQueueSettings(startWhen: .done, afterPlan: .stop))
        XCTAssertEqual(ProjectQueueSettings.AfterPlan.allCases.map(\.rawValue), ["ship", "stop"])
        var c = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.queue = ProjectQueueSettings(startWhen: .tonight, afterPlan: .stop)
        c.setLocal("CAR", l)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.local("car").queue, l.queue)
    }
}
