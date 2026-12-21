import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The row of a project in Settings › Projects (OVERSIRE-1082): the two runbooks as text, and the button that opens the Work card.
final class ProjectListViewTests: XCTestCase {
    private final class Dir: TrackerDirectory {
        var trackerIds: [String] { [] }
        func tracker(_ id: String) -> (any Tracker)? { nil }
    }

    private func summary(_ key: String, _ title: String) -> ProjectSummary {
        ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: key), identifier: key,
                       title: title, url: "https://plane.example/\(key)", closed: false)
    }

    private func texts(_ v: NSView) -> [String] {
        ((v as? NSTextField).map { [$0.stringValue] } ?? []) + v.subviews.flatMap(texts)
    }

    private func buttons(_ v: NSView) -> [ActionButton] {
        ((v as? ActionButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons)
    }

    private func popups(_ v: NSView) -> [NSPopUpButton] {
        ((v as? NSPopUpButton).map { [$0] } ?? []) + v.subviews.flatMap(popups)
    }

    /// The Settings › Projects page with the two projects of the home catalog.
    @MainActor
    private func projectsPage() -> (SettingsPage, Router) {
        let data = TestAppData(trackers: Dir())
        _ = data.projectCatalog
        data.projectCatalog.mirrored = ClientCatalog(projects: [summary("CAR", "Carromator"), summary("OTHER", "Other")].map { CatalogProject(summary: $0, capabilities: []) },
                                                     capabilities: [:], trackers: [])
        let router = Router()
        let page = SettingsPage(.settings(.projects, tab: .projects), data: data, router: router)
        _ = page.view
        return (page, router)
    }

    @MainActor
    func testRowShowsTheRunbooksAsText() throws {
        _ = NSApplication.shared
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "ship-fast", name: "Ship fast", steps: []))
        var l = ProjectLocalSettings()
        l.runbook = "ship-fast"
        PROJECTS_CFG.setLocal("CAR", l)
        XCTAssertEqual(ProjectListView.runbookText("CAR"), "Plan · Ship fast")
        XCTAssertEqual(ProjectListView.runbookText("OTHER"), "Plan · Ship", "a project with no setting uses Plan and Ship")
        PROJECTS_CFG.runtime.runbooks.removeAll { $0.id == Runbook.planID }
        XCTAssertEqual(ProjectListView.runbookText("CAR"), "no runbook · Ship fast", "a removed Plan runbook shows as none")

        PROJECTS_CFG = ProjectsConfig()
        PROJECTS_CFG.runtime.runbooks.append(Runbook(id: "ship-fast", name: "Ship fast", steps: []))
        PROJECTS_CFG.setLocal("CAR", l)
        let (page, router) = projectsPage()
        let t = texts(page.view)
        XCTAssertTrue(t.contains("Plan · Ship fast"), "\(t)")
        XCTAssertTrue(t.contains("Plan · Ship"), "\(t)")
        XCTAssertEqual(t.filter { $0.hasPrefix("Plan ·") }, ["Plan · Ship fast", "Plan · Ship"], "\(t)")
        XCTAssertNil(popups(page.view).first { $0.accessibilityLabel()?.hasPrefix("Runbook of") == true }, "the Runbook popup is gone")
        XCTAssertEqual(popups(page.view).count, 2, "each row keeps its Artifacts popup")
        let open = try XCTUnwrap(buttons(page.view).first { $0.accessibilityLabel() == "Settings of Carromator" })
        open.onClick?()
        XCTAssertEqual(router.current, .projectSettings("CAR", .sessions), "the button opens the Work card")
    }

    func testNoRunbookGivesNoText() {
        let saved = PROJECTS_CFG
        defer { PROJECTS_CFG = saved }
        PROJECTS_CFG = ProjectsConfig()
        XCTAssertEqual(ProjectListView.runbookText("CAR"), "Plan · Ship")
        PROJECTS_CFG.runtime.runbooks = []
        XCTAssertEqual(ProjectListView.runbookText("CAR"), "", "no runbook, no text")
    }
}
