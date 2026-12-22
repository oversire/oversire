import AppKit
import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The run page on the held run of the board, with a home daemon in memory that pauses and stops the run.
@MainActor
final class ConductRunPageTests: XCTestCase {
    private let home = FakeDaemon(machine: "mini")
    private lazy var client = DaemonClient(base: URL(string: "http://mini:7690")!, token: nil, http: home)
    private let id = ConductRunID(rawValue: "r-4a44bd")

    /// The dates of the copies in the book of the tests: each is newer than the one before, and than the answer of the daemon.
    private static var clock = Date().addingTimeInterval(-600)
    private static func stamp(_ r: inout ConductRun) -> ConductRun {
        Self.clock = max(Self.clock, Date()).addingTimeInterval(1)
        r.updated = Self.clock
        return r
    }

    private var held: ConductRun!

    override func setUp() async throws {
        Page.deferBuilds = false
        held = try verifyFixture(ConductRun.self, "conduct-run", "held")
        home.conductRuns = [held]
        CONDUCT.apply(Self.stamp(&held))
        CONDUCT.home = { [unowned self] in self.client }
    }

    override func tearDown() {
        CONDUCT.home = { nil }
        // The book of the app keeps the run: a closed copy, newer than each answer of the daemon.
        var done: ConductRun = CONDUCT.run(id) ?? held
        done.state = .stopped
        CONDUCT.apply(Self.stamp(&done))
        home.conductRuns = nil
        Page.deferBuilds = true
    }

    private func page(_ run: ConductRunID = ConductRunID(rawValue: "r-4a44bd")) -> ConductRunPage {
        let p = ConductRunPage(.conductRun(run.rawValue), data: TestAppData(), router: Router())
        p.view.layoutSubtreeIfNeeded()
        return p
    }

    private func all<V: NSView>(_ type: V.Type, _ v: NSView) -> [V] { ((v as? V).map { [$0] } ?? []) + v.subviews.flatMap { all(type, $0) } }

    private func texts(_ v: NSView) -> [String] { all(NSTextField.self, v).map(\.stringValue) }

    private func posts(_ action: ConductAction) -> Int { home.calls.filter { $0 == "POST /v1/runs/\(id.rawValue)/\(action.rawValue)" }.count }

    /// The head has one Pause run button and no menu. A click runs `conduct.pause` on home.
    func testPauseIsOneButton() async throws {
        let p = page()
        let pause = all(ActionButton.self, p.view).filter { $0.title == "Pause run" }
        XCTAssertEqual(pause.count, 1)
        XCTAssertNil(pause.first?.menu, "Pause run is one button, with no menu")
        XCTAssertTrue(all(NSPopUpButton.self, p.view).isEmpty)
        XCTAssertTrue(all(ActionButton.self, p.view).filter { $0.title == "Resume run" }.isEmpty)
        XCTAssertEqual(all(ActionButton.self, p.view).map(\.title), ["Epic 4a44bd", "Open conductor", "Pause run", "Stop run"])
        XCTAssertEqual(posts(.pause), 0, "a build runs no action")
        pause.first?.onClick?()
        let sent = await Wait.until { [home] in home.calls.contains("POST /v1/runs/r-4a44bd/pause") }
        XCTAssertTrue(sent)
    }

    /// Stop run asks first. Only a yes runs `conduct.stop`.
    func testStopAsksFirst() async throws {
        let p = page()
        var asked: [AlertConfirm.Spec] = []
        var yes: (() -> Void)?
        p.ask = { spec, go in asked.append(spec); yes = go }
        let stop = try XCTUnwrap(all(ActionButton.self, p.view).first { $0.title == "Stop run" })
        stop.onClick?()
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].title, "Stop run r-4a44bd?")
        XCTAssertEqual(asked[0].info, "Workers stop at their next safe point. The run branch and the groups stay.")
        XCTAssertEqual(asked[0].buttons, ["Stop run", "Cancel"])
        XCTAssertTrue(asked[0].destructive)
        XCTAssertEqual(posts(.stop), 0, "the stop waits for the yes")
        // A second click asks again. It does not stop either.
        stop.onClick?()
        XCTAssertEqual(asked.count, 2)
        XCTAssertEqual(posts(.stop), 0)
        yes?()
        let sent = await Wait.until { [home] in home.calls.contains("POST /v1/runs/r-4a44bd/stop") }
        XCTAssertTrue(sent)
        XCTAssertEqual(posts(.stop), 1)
    }

    /// The page shows the parts of the view, and a key opens its item.
    func testPageShowsTheRun() throws {
        let p = page()
        let shown = texts(p.view)
        for text in ["SCOPE", "WORKERS · SUBAGENTS OF THE CONDUCTOR", "UP NEXT · WHEN A SLOT AND THE PACE ALLOW", "TOKENS OF THIS RUN", "GATES", "NEEDS YOU", "Nothing now.", "LOG",
                     "1 of 7 merged", "slot 4 · free · next is 1082", "1068", "Map canvas", "Autopilot contract and events", "2.2M in + out, no cache reads"] {
            XCTAssertTrue(shown.contains { $0.contains(text) }, text)
        }
        XCTAssertEqual(p.titleBar?.title, "Epic 4a44bd")
        XCTAssertEqual(p.titleBar?.subtitle, "Critical path, agent tabs and autopilot")
        let row = try XCTUnwrap(all(Row.self, p.view).first { $0.accessibilityLabel()?.hasPrefix("1069 Tip strip") == true })
        row.onClick?()
        XCTAssertEqual(p.router.current, .item("OVERSIRE-1069", .overview))
    }

    /// A run that the home does not have: the note, and the title of the route.
    func testNoRunNote() {
        let p = page(ConductRunID(rawValue: "r-x"))
        XCTAssertTrue(texts(p.view).contains("The home daemon has no run r-x."))
        XCTAssertNil(p.titleBar)
        XCTAssertTrue(all(ActionButton.self, p.view).isEmpty)
    }
}
