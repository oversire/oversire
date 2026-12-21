import AppKit
import OverSireAssistant
import OverSireCore
import OverSireSync
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class ProjectSettingsPageTests: XCTestCase {
    private let ref = ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: "SLING")

    private func item(_ key: String, url: String? = nil) -> Item {
        Item(id: "i1", key: key, title: "Fix the sync", url: url ?? "https://plane/\(key)", statusOptionId: nil, fields: [:],
             assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(),
             commentCount: 0, lastComment: nil, mentionsMe: false)
    }

    func testRouteRoundTrip() {
        let r = Route.projectSettings("SLING", .workflow)
        XCTAssertEqual(Route(path: r.path), r)
        XCTAssertEqual(r.sidebarKey, Route.project("SLING").sidebarKey)
        // OVERSIRE-1082: the section "Work" keeps its old slug, so the links stay.
        XCTAssertEqual(Route(path: "project/OVERSIRE/settings/sessions"), .projectSettings("OVERSIRE", .sessions))
    }

    func testEmptySettingsShowOnlyGeneral() {
        let v = TrackerSettingsView(settings: ProjectSettings(name: "Sling"), editable: [])
        XCTAssertEqual(v.sections, [.general])
        XCTAssertEqual(v.generalFields, [.name])
    }

    func testEditableFieldsShowWhenEmpty() {
        let v = TrackerSettingsView(settings: ProjectSettings(name: "Sling"), editable: [.description, .lead, .labels])
        XCTAssertEqual(v.sections, [.general, .labels])
        XCTAssertEqual(v.generalFields, [.name, .description, .lead])
    }

    func testReadOnlyFeatureCannotToggle() {
        let s = ProjectSettings(name: "Sling", features: [.iterations: true, .intake: false], readOnlyFeatures: [.intake])
        let v = TrackerSettingsView(settings: s, editable: [.features])
        XCTAssertTrue(v.canToggle(.iterations))
        XCTAssertFalse(v.canToggle(.intake))
        XCTAssertFalse(TrackerSettingsView(settings: s, editable: []).canToggle(.iterations))
    }

    func testFakeTrackerFeedsTheView() async throws {
        let t = FakeTracker()
        t.editableSettings = [.name]
        let v = TrackerSettingsView(settings: try await t.settings(t.project), editable: t.editableSettings)
        XCTAssertTrue(v.sections.contains(.workflow))
        XCTAssertFalse(v.canEdit(.features))
    }

    func testLocalCategoryWins() {
        var cfg = ProjectsConfig()
        let todo = StatusOption(id: "s1", name: "Todo", color: "#000", group: "unstarted")
        var l = ProjectLocalSettings()
        l.categories["s1"] = .blocked
        cfg.setLocal("SLING", l)
        let snap = ProjectSnapshot(summary: ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false),
                                   statusOptions: [todo], items: [], fetchedAt: Date())
        let out = ProjectStore.localized(snap, cfg: cfg).statusOptions[0]
        XCTAssertEqual(out.category, .blocked)
        XCTAssertEqual(out.autoCategory, todo.category)
        let data = try! JSONEncoder().encode(out)
        XCTAssertNil(try! JSONDecoder().decode(StatusOption.self, from: data).localCategory)
    }

    func testMutedProjectHasNoNotifications() {
        var cfg = ProjectsConfig()
        var l = ProjectLocalSettings()
        XCTAssertEqual(cfg.notifications(for: "SLING"), cfg.notifications)
        l.notifications = ProjectNotificationSettings()
        l.notifications?.mention = false
        cfg.setLocal("SLING", l)
        XCTAssertEqual(cfg.notifications(for: "sling")?.mention, false)
        l.muted = true
        cfg.setLocal("SLING", l)
        XCTAssertNil(cfg.notifications(for: "SLING"))
    }

    func testProjectAgentAndPrompt() {
        var cfg = ProjectsConfig()
        XCTAssertEqual(cfg.launch(for: item("SLING-7")).agent.profile, cfg.runtime.agent)
        var l = ProjectLocalSettings()
        l.agent = "codex"
        l.prompt = "fix {KEY}"
        cfg.setLocal("SLING", l)
        let r = cfg.launch(for: item("SLING-7"))
        XCTAssertEqual(r.agent.profile, "codex")
        XCTAssertEqual(r.prompt, "fix SLING-7\n\n" + SessionPrompt.subItemsRule)
        XCTAssertEqual(cfg.launch(for: item("OTHER-1")).prompt, SessionPrompt.withSubItemsRule(cfg.runtime.prompt(for: item("OTHER-1"))))
    }

    func testStartPromptSnapshot() {
        XCTAssertEqual(ProjectsConfig().launch(for: item("OTHER-1")).prompt, """
            work on https://plane/OTHER-1 in worktree group .wt/other-1

            When you set the parent to Done, set each finished sub-item to Done too. \
            Leave a sub-item open only when it is not done, and say why in a comment.
            """)
        var cfg = ProjectsConfig()
        cfg.runtime.prompt = "{KEY}\n\n" + SessionPrompt.subItemsRule
        XCTAssertEqual(cfg.launch(for: item("OTHER-1")).prompt, "OTHER-1\n\n" + SessionPrompt.subItemsRule, "no second copy")
    }

    func testPromptForBigTimerItem() {
        let it = item("ACME-12", url: "bigtimer://issue/ACME-12")
        XCTAssertEqual(ProjectsConfig().launch(for: it).prompt, """
            work on ACME-12 in worktree group .wt/acme-12

            Read the item with `oversire item show ACME-12`. \
            `big-timer-cli issue get ACME-12` and `big-timer-cli comment list ACME-12` work too.

            When you set the parent to Done, set each finished sub-item to Done too. \
            Leave a sub-item open only when it is not done, and say why in a comment.
            """)
    }

    func testPromptForOtherScheme() {
        let it = item("ABC-1", url: "linear://x/ABC-1")
        XCTAssertEqual(RuntimeConfig().prompt(for: it), "work on ABC-1 in worktree group .wt/abc-1\n\nRead the item with `oversire item show ABC-1`.")
        XCTAssertNil(RuntimeConfig.readHint(for: item("ABC-1")))
    }

    func testPromptHintNotTwice() {
        let it = item("ACME-12", url: "bigtimer://issue/ACME-12")
        var rc = RuntimeConfig()
        rc.prompt = "Run `oversire item show {KEY}` and fix it"
        XCTAssertEqual(rc.prompt(for: it), "Run `oversire item show ACME-12` and fix it")
    }

    // OVERSIRE-535
    private final class NoTrackers: TrackerDirectory {
        var trackerIds: [String] { [] }
        func tracker(_ id: String) -> (any Tracker)? { nil }
    }

    private func texts(_ v: NSView) -> [String] {
        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts)
    }

    @MainActor
    private func clientData() -> TestAppData {
        let data = TestAppData()
        let store = ProjectStore(trackers: NoTrackers(), notifier: ProjectNotifier(),
                                 statePath: data.tmp + "/s.json", activityPath: data.tmp + "/a.jsonl")
        store.client = true
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        var delta = MirrorDelta()
        delta.projects[ref.storeKey] = ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date())
        store.mirrored(delta)
        store.track([summary], live: [])
        data.projectStore = store
        return data
    }

    @MainActor
    func testClientLoadReadsRemote() async throws {
        let data = clientData()
        let body = try MirrorCodec.body(MirrorRows(rows: ProjectSettingsRead(settings: ProjectSettings(name: "From mbp"), editable: [.name])))
        var asked: [String] = []
        data.projectStore.remote = { what, _ in asked.append(what); return body }
        let page = ProjectSettingsPage(.projectSettings("SLING", .general), data: data, router: Router())
        _ = page.view
        let shown = await Wait.until(timeout: .seconds(3)) { await MainActor.run { self.texts(page.view).contains("From mbp") } }
        XCTAssertTrue(shown, "the page shows the name that the home gave")
        XCTAssertEqual(asked, ["projectSettings"])
    }

    @MainActor
    func testClientSaveForwardsTheAction() async throws {
        let data = clientData()
        var calls: [MemberCallRequest] = []
        data.actions.forward = { calls.append($0); return AppCallResult(id: "m-1", status: .ok, summary: "Changed.") }
        data.actions.sourceName = { "mbp" }
        let patch = try MirrorCodec.body(ProjectSettingsPatch(features: [.intake: true]))
        let r = await data.actions.run("project.updateSettings", ActionArgs(.object(["project": .string("SLING"), "patch": patch])))
        XCTAssertEqual(r, .ok(summary: "Changed."))
        XCTAssertEqual(calls.map(\.action), ["project.updateSettings"])
        let sent = try MirrorCodec.value(ProjectSettingsPatch.self, from: try XCTUnwrap(calls.first?.args["patch"]))
        XCTAssertEqual(sent.features, [.intake: true])
    }

    // OVERSIRE-617
    private func switches(_ v: NSView) -> [NSSwitch] {
        ((v as? NSSwitch).map { [$0] } ?? []) + v.subviews.flatMap(switches)
    }

    @MainActor
    private func reviewPage(_ mode: ReviewModeChoice, root: String? = "/nowhere/w") -> ProjectSettingsPage {
        var l = ProjectLocalSettings()
        l.orcaRoot = root
        l.review.mode = mode
        l.review.bases = ["w": "dev"]
        PROJECTS_CFG.setLocal("SLING", l)
        let data = TestAppData(trackers: NoTrackers())
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        data.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date()))
        data.projectStore.track([summary], live: [])
        let page = ProjectSettingsPage(.projectSettings("SLING", .review), data: data, router: Router())
        _ = page.view
        return page
    }

    @MainActor
    func testPRBlockIsHiddenInLocalMode() {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let page = reviewPage(.local)
        let t = texts(page.view)
        XCTAssertTrue(t.contains("Code review"))
        XCTAssertFalse(t.contains("Merge method"))
        XCTAssertNil(switches(page.view).first { $0.accessibilityLabel() == "Ship merges the PR when CI passes" })
        let fold = switches(page.view).first { $0.accessibilityLabel() == "Review sub-items in the parent" }
        XCTAssertEqual(fold?.isEnabled, true)
    }

    @MainActor
    func testPRBlockShowsInPRModeAndTheFoldIsOff() {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let page = reviewPage(.pr)
        let t = texts(page.view)
        XCTAssertTrue(t.contains("Merge method"))
        let labels = switches(page.view).compactMap { $0.accessibilityLabel() }
        XCTAssertTrue(labels.contains("Ship merges the PR when CI passes"))
        XCTAssertTrue(labels.contains("Remove the worktree after the merge"))
        let fold = switches(page.view).first { $0.accessibilityLabel() == "Review sub-items in the parent" }
        XCTAssertEqual(fold?.isEnabled, false, "the fold has no use in pull request mode")
    }

    @MainActor
    func testAgentsCardShowsTheLine() {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let pr = texts(reviewPage(.pr).view)
        XCTAssertTrue(pr.contains("What agents get"))
        XCTAssertTrue(pr.contains { $0.contains("- Review: pull request. Base: ") && $0.contains("Merge: squash. Ship merges: yes.") }, "\(pr)")
        let local = texts(reviewPage(.local).view)
        XCTAssertTrue(local.contains { $0.contains("- Review: in OverSire. Ship merges locally. No push.") })
        let none = texts(reviewPage(.auto, root: nil).view)
        XCTAssertTrue(none.contains { $0.contains("- Review: unknown. Set the workspace folder in Project settings › Links, or run: oversire project links --root DIR.") })
    }

    // MARK: Review on a client (OVERSIRE-826)

    private func buttons(_ v: NSView) -> [ActionButton] {
        ((v as? ActionButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons)
    }

    private final class Calls: @unchecked Sendable { var sent: [MemberCallRequest] = [] }

    private let homeReview = ProjectReview(project: "SLING", mode: .pr, effective: .pr, detected: "The workspace folder is one git repo.",
                                           root: "/Users/mbp/w", repos: [.init(folder: "w", repo: "o/w", base: "dev", githubDefault: "main")],
                                           line: "- Review: pull request. Base: dev. Merge: squash. Ship merges: yes.")

    /// A page in client mode. `forward` is the home. The local config has no folder: the disk of this Mac must not show.
    @MainActor
    private func clientReviewPage(_ forward: @escaping @Sendable (MemberCallRequest) async throws -> AppCallResult) -> (ProjectSettingsPage, TestAppData) {
        PROJECTS_CFG.setLocal("SLING", ProjectLocalSettings())
        let data = TestAppData(trackers: NoTrackers())
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        data.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date()))
        data.projectStore.track([summary], live: [])
        data.actions.sourceName = { "mbp" }
        data.actions.forward = forward
        let page = ProjectSettingsPage(.projectSettings("SLING", .review), data: data, router: Router())
        _ = page.view
        return (page, data)
    }

    private func answer(_ r: ProjectReview) -> AppCallResult {
        AppCallResult(id: "m", status: .ok, summary: r.line, data: ProjectActions.reviewData(r))
    }

    @MainActor
    private func shows(_ page: ProjectSettingsPage, _ text: String) async -> Bool {
        await Wait.until(timeout: .seconds(3)) { await MainActor.run { self.texts(page.view).contains { $0.contains(text) } } }
    }

    @MainActor
    func testClientReviewShowsTheHomeSetting() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let r = homeReview
        let (page, _) = clientReviewPage { [self] _ in answer(r) }
        let shown = await shows(page, "Merge method")
        XCTAssertTrue(shown)
        let t = texts(page.view)
        XCTAssertTrue(t.contains("On mbp"), "\(t)")
        XCTAssertTrue(t.contains("1 git repo"))
        XCTAssertTrue(t.contains("/Users/mbp/w"))
        XCTAssertTrue(t.contains { $0.contains("- Machine: mbp.") })
        XCTAssertFalse(t.contains { $0.contains("not on this Mac") })
    }

    @MainActor
    func testClientReviewOfflineShowsANote() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let calls = Calls()
        let (page, _) = clientReviewPage { calls.sent.append($0); throw ProviderError.transport("down") }
        let shown = await shows(page, "mbp is offline. Try again when it is back.")
        XCTAssertTrue(shown)
        XCTAssertFalse(texts(page.view).contains { $0.contains("0 repos") })
        XCTAssertEqual(calls.sent.map(\.action), ["project.review"])
        let retry = try XCTUnwrap(buttons(page.view).first { $0.title == "Retry" })
        retry.onClick?()
        let again = await Wait.until(timeout: .seconds(3)) { calls.sent.count == 2 }
        XCTAssertTrue(again, "Retry asks the home again")
    }

    @MainActor
    func testClientReviewOldHomeAsksForAnUpdate() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let (page, _) = clientReviewPage { _ in AppCallResult(id: "m", status: .notAllowed, summary: MemberCalls.localRefusal("project.review")) }
        let shown = await shows(page, "Update OverSire on mbp to use this.")
        XCTAssertTrue(shown)
        XCTAssertNotNil(buttons(page.view).first { $0.title == "Retry" })
        XCTAssertFalse(texts(page.view).contains("Merge method"))
    }

    @MainActor
    func testClientReviewChangeGoesToTheHome() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let calls = Calls()
        var next = homeReview
        next.mode = .local
        next.effective = .local
        let before = homeReview, after = next
        let (page, _) = clientReviewPage { [self] r in
            calls.sent.append(r)
            return answer(r.action == "project.setReview" ? after : before)
        }
        let shown = await shows(page, "Merge method")
        XCTAssertTrue(shown)
        let seg = try XCTUnwrap(segmented(page.view).first { $0.accessibilityLabel() == "Review in" })
        seg.selectedSegment = 1
        seg.sendAction(seg.action, to: seg.target)
        let sent = await Wait.until(timeout: .seconds(3)) { calls.sent.contains { $0.action == "project.setReview" } }
        XCTAssertTrue(sent)
        let set = try XCTUnwrap(calls.sent.first { $0.action == "project.setReview" })
        XCTAssertEqual(set.args["project"], .string("SLING"))
        XCTAssertEqual(set.args["mode"], .string("local"))
        let changed = await Wait.until(timeout: .seconds(3)) { await MainActor.run { !self.texts(page.view).contains("Merge method") } }
        XCTAssertTrue(changed, "the page shows the answer of the home")
        XCTAssertEqual(PROJECTS_CFG.local("SLING").review.mode, .auto, "the client config does not change")
    }

    @MainActor
    func testClientReviewReadsAgainOnOpen() async {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let calls = Calls()
        let r = homeReview
        let (page, _) = clientReviewPage { [self] in calls.sent.append($0); return answer(r) }
        let first = await Wait.until(timeout: .seconds(3)) { calls.sent.count == 1 }
        XCTAssertTrue(first)
        page.show(.projectSettings("SLING", .links))
        page.show(.projectSettings("SLING", .review))
        let second = await Wait.until(timeout: .seconds(3)) { calls.sent.count == 2 }
        XCTAssertTrue(second, "opening the Review section asks the home again")
    }

    @MainActor
    func testReviewChangeInFullModeSavesHere() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        let page = reviewPage(.local)
        let seg = try XCTUnwrap(segmented(page.view).first { $0.accessibilityLabel() == "Review in" })
        seg.selectedSegment = 2
        seg.sendAction(seg.action, to: seg.target)
        let saved2 = await Wait.until(timeout: .seconds(3)) { await MainActor.run { PROJECTS_CFG.local("SLING").review.mode == .pr } }
        XCTAssertTrue(saved2, "Full mode saves on this Mac")
    }

    func testAgentRulesStateReadsBothFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func write(_ name: String, _ text: String) throws {
            try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        func state() -> String? { ProjectSettingsPage.agentRulesState(root.path, remote: false) }

        XCTAssertEqual(state(), "missing")
        try write("CLAUDE.md", "## Worktree groups\n")
        XCTAssertEqual(state(), "worktree groups")
        try write("CLAUDE.md", "@AGENTS.md\n")
        XCTAssertEqual(state(), "no worktree groups")
        try write("AGENTS.md", "## Worktree groups\n")
        XCTAssertEqual(state(), "worktree groups")
    }

    private func segmented(_ v: NSView) -> [NSSegmentedControl] {
        ((v as? NSSegmentedControl).map { [$0] } ?? []) + v.subviews.flatMap(segmented)
    }

    // OVERSIRE-1077
    private func sessionsPage() -> ProjectSettingsPage {
        let data = TestAppData(trackers: NoTrackers())
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        data.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date()))
        data.projectStore.track([summary], live: [])
        return ProjectSettingsPage(.projectSettings("SLING", .sessions), data: data, router: Router())
    }

    @MainActor
    func testModelPopupFollowsTheAgent() async throws {
        let saved = PROJECTS_CFG, savedOrca = OrcaAgentBook.shared.agents()
        defer {
            PROJECTS_CFG = saved
            OrcaAgentBook.shared.seed(savedOrca)
            AgentModelBook.shared.seed([:])
        }
        var l = ProjectLocalSettings()
        l.agent = "orca:opencode"
        PROJECTS_CFG.setLocal("SLING", ProjectLocalSettings())
        OrcaAgentBook.shared.seed([RuntimeAgent(id: "claude", name: "Claude Code"), RuntimeAgent(id: "opencode", name: "OpenCode"), RuntimeAgent(id: "omp", name: "Oh My Pi")])
        AgentModelBook.shared.seed([
            "orca:opencode": .init(models: [AgentModel(id: "opencode-go/deepseek-v4.1-flash", name: "DeepSeek V4.1 Flash", efforts: ["low", "high", "max", "default"]),
                                            AgentModel(id: "opencode-go/claude-sonnet-5-5", name: "Claude Sonnet 5.5")], warning: nil),
            "claude": .init(models: [AgentModel(id: "claude-opus-5-5", name: "Opus 5.5")], warning: nil),
        ])
        let page = sessionsPage()
        // The page builds on the first read of its view: the setting of the project comes first.
        PROJECTS_CFG.setLocal("SLING", l)
        _ = page.view
        func popup(_ label: String) throws -> PopUp { try XCTUnwrap(popups(page.view).first { $0.accessibilityLabel() == label }) }
        let agent = try popup("One session agent")
        XCTAssertEqual(agent.titleOfSelectedItem, "opencode (Orca)")
        XCTAssertTrue(agent.itemTitles.contains("omp (Orca)"), "\(agent.itemTitles)")
        XCTAssertFalse(agent.itemTitles.contains("claude (Orca)"), "claude is an agent of OverSire that takes a model: the kind stays out")
        XCTAssertTrue(agent.itemTitles.contains("claude") && agent.itemTitles.contains("App default (claude)"), "the agents of OverSire stay")
        let model = try popup("Model")
        XCTAssertEqual(model.itemTitles, ["Orca default", "DeepSeek V4.1 Flash (low, high, max, default)", "Claude Sonnet 5.5"], "the default is first, then the models of the agent with their efforts")
        XCTAssertEqual(model.indexOfSelectedItem, 0)
        XCTAssertTrue(model.isEnabled, "a pop-up button takes the keyboard")
        XCTAssertTrue(texts(page.view).contains { $0.hasPrefix("The model that Orca gives the agent.") }, "the help names Orca")

        // A pick keeps the model of the project.
        model.selectItem(at: 1)
        model.sendAction(model.action, to: model.target)
        let stored = await Wait.until(timeout: .seconds(3)) { await MainActor.run { PROJECTS_CFG.local("SLING").agentModel == "opencode-go/deepseek-v4.1-flash" } }
        XCTAssertTrue(stored, "the popup saves the model")
        XCTAssertEqual(try popup("Model").indexOfSelectedItem, 1)

        // Another agent: the popup follows it, and the model goes back to the default.
        let claude = try XCTUnwrap(agent.itemTitles.firstIndex(of: "claude"))
        agent.selectItem(at: claude)
        agent.sendAction(agent.action, to: agent.target)
        let followed = await Wait.until(timeout: .seconds(3)) { await MainActor.run { PROJECTS_CFG.local("SLING").agent == "claude" && PROJECTS_CFG.local("SLING").agentModel == nil } }
        XCTAssertTrue(followed, "the agent popup saves the agent and clears the model")
        XCTAssertEqual(try popup("One session agent").titleOfSelectedItem, "claude")
        let after = try popup("Model")
        XCTAssertEqual(after.itemTitles, ["Agent default", "Opus 5.5"], "the models of the new agent, with the default of the agent first")
        XCTAssertEqual(after.indexOfSelectedItem, 0)
        XCTAssertTrue(texts(page.view).contains { $0.hasPrefix("The model of the agent for this project.") }, "the help follows the agent")
    }

    // OVERSIRE-1073
    private func popups(_ v: NSView) -> [PopUp] { ((v as? PopUp).map { [$0] } ?? []) + v.subviews.flatMap(popups) }

    @MainActor
    func testSessionsOpenInPopupSaves() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG.setLocal("SLING", ProjectLocalSettings())
        let data = TestAppData(trackers: NoTrackers())
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        data.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date()))
        data.projectStore.track([summary], live: [])
        let page = ProjectSettingsPage(.projectSettings("SLING", .links), data: data, router: Router())
        _ = page.view
        let t = texts(page.view)
        XCTAssertTrue(t.contains("Sessions open in"), "\(t)")
        XCTAssertTrue(t.contains { $0.contains("orca repo set --external-worktree-visibility hide") }, "the help names the command for the nested .wt cards")
        XCTAssertTrue(t.contains { $0.contains("Sessions open as tabs here") }, "the workspace field says where the tabs open")
        let pop = try XCTUnwrap(popups(page.view).first { $0.accessibilityLabel() == "Sessions open in" })
        XCTAssertEqual(pop.itemTitles, ["Tab in the main workspace", "Own Orca workspace"])
        XCTAssertEqual(pop.indexOfSelectedItem, 0, "tab is the default")
        XCTAssertTrue(pop.isEnabled, "a pop-up button takes the keyboard")
        pop.selectItem(at: 1)
        pop.sendAction(pop.action, to: pop.target)
        let stored = await Wait.until(timeout: .seconds(3)) { await MainActor.run { PROJECTS_CFG.local("SLING").sessionsIn == .workspace } }
        XCTAssertTrue(stored, "the popup saves the setting")
        let own = await Wait.until(timeout: .seconds(3)) {
            await MainActor.run { self.texts(page.view).contains { $0.hasPrefix("Own Orca workspace: each session") } }
        }
        XCTAssertTrue(own, "the help follows the choice: \(texts(page.view))")
        XCTAssertEqual(popups(page.view).first { $0.accessibilityLabel() == "Sessions open in" }?.indexOfSelectedItem, 1)
    }

    // OVERSIRE-1082: the card "Work".

    private func popup(_ page: ProjectSettingsPage, _ label: String) throws -> PopUp {
        try XCTUnwrap(popups(page.view).first { $0.accessibilityLabel() == label }, "no popup \(label)")
    }

    @MainActor
    func testTheWorkCardShowsFourRows() throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        let two = Array(repeating: RunbookStep(id: "s", name: "Step", agent: "claude", prompt: "Work on {key}. Then run {done}."), count: 2)
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "ship-fast", name: "Ship fast", steps: two))
        var l = ProjectLocalSettings()
        l.runbook = "ship-fast"
        l.noSpec = .hold
        l.prompt = "fix {KEY}"
        PROJECTS_CFG.setLocal("SLING", l)
        let page = sessionsPage()
        _ = page.view
        let t = texts(page.view)
        XCTAssertEqual(ProjectSettingsSection.sessions.rawValue, "sessions", "the slug stays, so the links stay")
        XCTAssertEqual(ProjectSettingsSection.sessions.title, "Work")
        XCTAssertTrue(t.contains("Work"), "\(t)")
        for label in ["Plan with", "Ship with", "One session agent", "An item with no spec"] { XCTAssertTrue(t.contains(label), "\(label): \(t)") }
        XCTAssertTrue(t.contains("A new project starts with Plan and Ship."), "\(t)")
        XCTAssertTrue(t.contains("Map › Plan, and items with no spec.") && t.contains("Map › Ship, Start, and the queue."), "\(t)")
        XCTAssertTrue(t.contains("Agent sessions") && t.contains("Use the app default prompt") && t.contains("Prompt") && t.contains("fix {KEY}"),
                      "the prompt rows stay on the card \"Agent sessions\": \(t)")
        XCTAssertNil(popups(page.view).first { $0.accessibilityLabel() == "Sessions open in" }, "the row of OVERSIRE-1073 stays on the Links page")

        XCTAssertEqual(ProjectSettingsPage.runbookTitle(Runbook(id: "x", name: "X", steps: [])), "X · 0 steps")
        XCTAssertEqual(try popup(page, "Plan with").itemTitles, ["Plan · 3 steps", "Ship · 3 steps", "Fix · 4 steps", "Ship fast · 2 steps"])
        XCTAssertEqual(try popup(page, "Plan with").titleOfSelectedItem, "Plan · 3 steps")
        XCTAssertEqual(try popup(page, "Ship with").titleOfSelectedItem, "Ship fast · 2 steps", "the Ship runbook of the project is selected")
        XCTAssertEqual(try popup(page, "An item with no spec").itemTitles, ["Plan it first, then ship it", "Hold it until I plan it"])
        XCTAssertEqual(try popup(page, "An item with no spec").indexOfSelectedItem, 1)
        XCTAssertEqual(try popup(page, "One session agent").indexOfSelectedItem, 0, "the app default is the agent")
        XCTAssertTrue(try popup(page, "An item with no spec").isEnabled, "a pop-up button takes the keyboard")
    }

    @MainActor
    func testAPickRunsSetRunbooks() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        PROJECTS_CFG.setLocal("SLING", ProjectLocalSettings())
        let calls = Calls()
        let data = TestAppData(trackers: NoTrackers())
        data.actions.forward = { calls.sent.append($0); return AppCallResult(id: "m-1", status: .ok, summary: "Changed.") }
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        data.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date()))
        data.projectStore.track([summary], live: [])
        let page = ProjectSettingsPage(.projectSettings("SLING", .sessions), data: data, router: Router())
        _ = page.view

        // The home answers: the pick runs project.setRunbooks with the rule alone.
        let rule = try popup(page, "An item with no spec")
        rule.selectItem(at: 1)
        rule.sendAction(rule.action, to: rule.target)
        let sent = await Wait.until(timeout: .seconds(3)) { calls.sent.count == 1 }
        XCTAssertTrue(sent, "the pick runs project.setRunbooks")
        XCTAssertEqual(calls.sent.map(\.action), ["project.setRunbooks"])
        XCTAssertEqual(calls.sent.first?.args, .object(["project": .string("SLING"), "noSpec": .string("hold")]))
        let back = await Wait.until(timeout: .seconds(3)) {
            await MainActor.run { (self.popups(page.view).first { $0.accessibilityLabel() == "An item with no spec" })?.indexOfSelectedItem == 0 }
        }
        XCTAssertTrue(back, "the page builds again after the pick; the home has not changed this Mac")

        // The catalog of the app saves the runbook and writes the event row.
        data.actions.forward = nil
        let outlet = EpicRig.Outlet()
        data.projectStore.events = EventDesk(outlet: outlet)
        let ship = try popup(page, "Ship with")
        XCTAssertEqual(ship.titleOfSelectedItem, "Ship · 3 steps")
        ship.selectItem(at: 2)
        ship.sendAction(ship.action, to: ship.target)
        let stored = await Wait.until(timeout: .seconds(3)) { await MainActor.run { PROJECTS_CFG.local("SLING").runbook == "fix" } }
        XCTAssertTrue(stored, "the pick saves the runbook")
        let row = await Wait.until(timeout: .seconds(3)) {
            await outlet.rows.contains { $0.kind == .projectSettingsChanged && $0.payload?["fields"] == .array([.string("shipRunbook")]) }
        }
        XCTAssertTrue(row, "the pick writes the event row")
        let shown = await Wait.until(timeout: .seconds(3)) {
            await MainActor.run { (self.popups(page.view).last { $0.accessibilityLabel() == "Ship with" })?.titleOfSelectedItem == "Fix · 4 steps" }
        }
        XCTAssertTrue(shown, "the page shows the saved runbook")
    }

    @MainActor
    func testARefusedPickShowsTheNote() async throws {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        PROJECTS_CFG.setLocal("SLING", ProjectLocalSettings())
        let data = TestAppData(trackers: NoTrackers())
        data.actions.forward = { _ in AppCallResult(id: "m-2", status: .notAllowed, summary: "There is no agent clause.") }
        let summary = ProjectSummary(ref: ref, identifier: "SLING", title: "Sling", url: "", closed: false)
        data.projectStore.seed(ProjectSnapshot(summary: summary, statusOptions: [], items: [], fetchedAt: Date()))
        data.projectStore.track([summary], live: [])
        let page = ProjectSettingsPage(.projectSettings("SLING", .sessions), data: data, router: Router())
        _ = page.view
        let agent = try popup(page, "One session agent")
        agent.selectItem(at: 1)
        agent.sendAction(agent.action, to: agent.target)
        let shown = await Wait.until(timeout: .seconds(3)) { await MainActor.run { self.texts(page.view).contains { $0.contains("There is no agent clause.") } } }
        XCTAssertTrue(shown, "the refusal shows in the note banner: \(texts(page.view))")
        XCTAssertNil(PROJECTS_CFG.local("SLING").agent, "nothing changes")
    }
}
