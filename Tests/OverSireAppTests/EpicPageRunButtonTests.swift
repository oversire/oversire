import AppKit
import OverSireCore
import XCTest
@testable import OverSireApp

/// The run button of the epic page (OVERSIRE-1160): Start run on an epic with no open run, and the progress of an open run.
@MainActor
final class EpicPageRunButtonTests: XCTestCase {
    private var routes: [Route] = []

    override func tearDown() async throws {
        RunStartDialog.open?.close()
        if var r = CONDUCT.run("r-desk"), r.state.isOpen {
            // The book keeps the run; a newer copy that is not open takes the open one away.
            r.state = .stopped
            r.updated = r.updated.addingTimeInterval(60)
            CONDUCT.apply(r)
        }
    }

    /// The page of the Overview of "Review desk", and the buttons of its head.
    private func head() throws -> (page: EpicPage, buttons: [ActionButton]) {
        let d = TestAppData()
        d.projectStore.seed(EpicFixture.snap())
        let router = Router()
        router.onChange = { [weak self] in self?.routes.append($0) }
        let page = EpicPage(.epic("ENG", EpicFixture.deskId.rawValue, .overview), data: d, router: router)
        let rows = try XCTUnwrap(page.sections()?.first?.rows)
        let view = try XCTUnwrap(rows.first { $0.id == "head" }).make()
        func buttons(_ v: NSView) -> [ActionButton] { ((v as? ActionButton).map { [$0] } ?? []) + v.subviews.flatMap(buttons) }
        return (page, buttons(view))
    }

    /// The held run of the board, for the epic "Review desk": 7 tickets, 1 merged.
    private func openRun() throws -> ConductRun {
        var r = try verifyFixture(ConductRun.self, "conduct-run", "held")
        r.id = "r-desk"
        r.scope.epic = EpicFixture.deskId.rawValue
        r.scope.shortID = "desk"
        return r
    }

    func testStartRunOnOpenEpic() throws {
        let (page, buttons) = try head()
        let titles = buttons.map(\.title)
        let start = try XCTUnwrap(buttons.first { $0.title == "Start run" }, "\(titles)")
        XCTAssertNil(buttons.first { $0.title.hasPrefix("Run · ") }, "no run is open")
        XCTAssertGreaterThan(titles.firstIndex(of: "Start run")!, titles.firstIndex(of: "Start next step")!, "Start run comes after Start next step")
        XCTAssertNotNil(start.image, "the button has a symbol")
        start.onClick?()
        let dialog = try XCTUnwrap(RunStartDialog.open, "the button opens the start dialog")
        XCTAssertEqual(dialog.model.scope, .epic(project: "ENG", id: EpicFixture.deskId, short: "desk", title: "Review desk"))
        XCTAssertEqual(dialog.model.leaves, 8)
        dialog.close()
        XCTAssertNil(RunStartDialog.open)
        XCTAssertTrue(routes.isEmpty, "the dialog opens no page")
        withExtendedLifetime(page) {}
    }

    func testOpenRunShowsProgress() throws {
        CONDUCT.apply(try openRun())
        let (page, buttons) = try head()
        let run = try XCTUnwrap(buttons.first { $0.title.hasPrefix("Run · ") }, "\(buttons.map(\.title))")
        XCTAssertEqual(run.title, "Run · 1 of 7 merged")
        XCTAssertEqual(run.accessibilityLabel(), "Run · 1 of 7 merged, run r-desk")
        XCTAssertNil(buttons.first { $0.title == "Start run" }, "an open run replaces Start run")
        run.onClick?()
        XCTAssertEqual(routes, [.conductRun("r-desk")])
        XCTAssertTrue(page.watches.contains(.conduct), "the page follows the run book")
        withExtendedLifetime(page) {}
    }
}
