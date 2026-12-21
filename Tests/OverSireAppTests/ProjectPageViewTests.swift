import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

final class ProjectPageViewTests: XCTestCase {
    func testDefaultIsPlan() {
        let suite = "project-view-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertEqual(ProjectTab.stored(defaults), .plan)
        defaults.set("board", forKey: "projectLayout")
        XCTAssertEqual(ProjectTab.stored(defaults), .plan, "the old key does not count")
        defaults.set("list", forKey: ProjectTab.key)
        XCTAssertEqual(ProjectTab.stored(defaults), .list)

        let old = UserDefaults.standard.object(forKey: ProjectTab.key)
        defer { UserDefaults.standard.set(old, forKey: ProjectTab.key) }
        UserDefaults.standard.removeObject(forKey: ProjectTab.key)
        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let page = ProjectPage(.project("ENG"), data: d, router: Router())
        XCTAssertEqual(page.tab, .plan)
        let ids = page.sections()?.flatMap { s in s.rows.map { "\(s.id)/\($0.id)" } } ?? []
        XCTAssertEqual(ids, ["top/header", "plan/plan"])
        XCTAssertFalse(page.fillsHeight, "the Summary scrolls with the page")
    }

    @MainActor
    private func header(_ page: ProjectPage) throws -> NSView {
        try XCTUnwrap(page.sections()?.first?.rows.first { $0.id == "header" }).make()
    }

    @MainActor
    private func autopilotSwitch(_ v: NSView) -> NSSwitch? {
        v.descendant { ($0 as? NSSwitch)?.accessibilityLabel() == "Autopilot for Board" } as? NSSwitch
    }

    /// OVERSIRE-1101: the Autopilot switch is in the header, so each tab and each Plan segment shows it.
    @MainActor
    func testHeaderShowsTheAutopilotSwitchOnEachTab() throws {
        let r = AutopilotTestRig()
        defer { r.end() }
        let d = r.d
        d.projectStore.seed(EpicFixture.snap())
        let old = UserDefaults.standard.object(forKey: ProjectTab.key)
        defer { UserDefaults.standard.set(old, forKey: ProjectTab.key) }
        for tab in ProjectTab.allCases {
            UserDefaults.standard.set(tab.rawValue, forKey: ProjectTab.key)
            let page = ProjectPage(.project("ENG"), data: d, router: Router())
            XCTAssertEqual(page.tab, tab)
            let sw = try XCTUnwrap(autopilotSwitch(try header(page)), "\(tab): the switch is in the header")
            XCTAssertEqual(sw.state, .off, "the project has autopilot off")
        }
        let page = ProjectPage(.project("ENG"), data: d, router: Router())
        _ = page.view
        for segment in PlanView.Segment.allCases {
            page.show(plan: segment, focus: nil, epic: nil)
            XCTAssertNotNil(autopilotSwitch(try header(page)), "\(segment): the switch is in the header")
        }

        // As in the app: the notification of the pilot becomes a change of the queue domain, and the window gives it to the page.
        let builds = page.buildCount
        let p = d.projectStore.snapshot("ENG")!.summary
        let note = NotificationCenter.default.addObserver(forName: QueuePilot.changed, object: d.pilot, queue: .main) { _ in
            d.bus.post(DataChange(.queue, origin: .event))
        }
        let seen = d.bus.observe { [weak page] c in page?.receive(c) }
        defer {
            NotificationCenter.default.removeObserver(note)
            seen.cancel()
        }
        d.pilot.seed(records: [r.record(p, at: Date())])
        NotificationCenter.default.post(name: QueuePilot.changed, object: d.pilot)
        d.clock.advance(1)
        XCTAssertGreaterThan(page.buildCount, builds, "a QueuePilot.changed post builds the page again")
        XCTAssertEqual(autopilotSwitch(try header(page))?.state, .on, "the switch shows the new state")
        XCTAssertEqual(ProjectPage.pilotKey(d.pilot, p, slots: 3), "on|3")
        d.pilot.seed(records: [QueueAutopilot(project: p.ref.storeKey, identifier: "ENG", mode: .on, pausedUntil: Date().addingTimeInterval(7200), since: Date(), by: "human", updatedAt: Date())])
        XCTAssertTrue(ProjectPage.pilotKey(d.pilot, p, slots: 3).hasPrefix("paused|false|"), "the key has the phase and the minute of the end")
    }
}
