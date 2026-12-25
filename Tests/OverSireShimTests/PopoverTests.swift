import XCTest

@testable import OverSireShim

@MainActor
final class PopoverTests: XCTestCase {
    /// What the model reads and posts.
    private final class Daemon {
        var answer: Result<Popover, Error>
        var reads = 0
        var posted: [(NoticeCall, String?, String?)] = []
        var refuses: Error?
        var onRead: () -> Void = {}

        init(_ popover: Popover) { answer = .success(popover) }
    }

    private let live = HomeState.live(Home(machine: "mbp", api: HomeLink.local, token: nil, pages: HomeLink.local))
    private var clock = Date(timeIntervalSince1970: 1_000_000)

    private func model(_ daemon: Daemon) throws -> PopoverModel {
        let suite = "shim-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { UserDefaults().removePersistentDomain(forName: suite) }
        let model = PopoverModel(fetch: {
            daemon.reads += 1
            daemon.onRead()
            return try daemon.answer.get()
        }, press: { call, field, text in
            if let error = daemon.refuses { throw error }
            daemon.posted.append((call, field, text))
        }, defaults: defaults, now: { [unowned self] in clock }, pause: never)
        model.state = live
        return model
    }

    private func basic() throws -> Popover { try fixture(Popover.self, "popover/basic.json") }

    func testTabsAndRows() async throws {
        let model = try model(Daemon(try basic()))
        await model.read()
        XCTAssertEqual(model.tabs.map(\.id), ["runs", "limits"])
        XCTAssertEqual(model.current?.id, "runs")
        XCTAssertEqual(model.rows.map(\.id), ["stuck:123", "run:124"])
        XCTAssertTrue(model.key(124))
        XCTAssertEqual(model.rows.map(\.id), ["limit:claude:main"])
        XCTAssertEqual(model.updatedText(at: clock.addingTimeInterval(70)), "Updated 1 min ago")
    }

    func testKeys() async throws {
        let model = try model(Daemon(try basic()))
        var opened: [String] = []
        model.open = { opened.append($0) }
        await model.read()
        XCTAssertFalse(model.key(36), "Enter with no row")
        for code: UInt16 in [125, 125, 125, 36] { XCTAssertTrue(model.key(code)) }
        XCTAssertEqual(opened, ["run/oversire/cli/124"])
        XCTAssertFalse(model.key(48))
        XCTAssertNil(model.selected)
    }

    /// No connection and an old daemon show no old row.
    func testNoOldRows() async throws {
        let cases: [(Error?, HomeState?, String)] = [
            (URLError(.cannotConnectToHost), nil, "No connection to mbp"),
            (HomeError(status: 404, text: "not found"), nil, "Update oversire on mbp"),
            (nil, .offline("mbp"), "No connection to mbp"),
            (nil, .unpaired, "Not paired"),
        ]
        for (error, state, note) in cases {
            let daemon = Daemon(try basic())
            let model = try model(daemon)
            await model.read()
            if let error {
                daemon.answer = .failure(error)
                await model.read()
            }
            if let state { model.state = state }
            XCTAssertEqual(model.content, .note(note))
            XCTAssertEqual(model.rows, [], note)
        }
    }

    func testOpenReadsAndClosedDoesNot() async throws {
        let daemon = Daemon(try basic())
        let model = try model(daemon)
        XCTAssertEqual(daemon.reads, 0)
        let read = expectation(description: "read")
        daemon.onRead = { read.fulfill() }
        model.opened()
        XCTAssertEqual(model.content, .loading)
        await fulfillment(of: [read], timeout: 2)
        model.closed()
        daemon.onRead = { XCTFail("a closed popover reads") }
        // A young answer shows at once, an old one does not.
        daemon.onRead = {}
        clock += 59
        model.opened()
        XCTAssertEqual(model.tabs.count, 2)
        model.closed()
        clock += 2
        model.opened()
        XCTAssertEqual(model.content, .loading)
        model.closed()
        XCTAssertEqual(daemon.reads, 1)
    }

    func testButtons() async throws {
        let daemon = Daemon(try basic())
        let model = try model(daemon)
        await model.read()
        let row = try XCTUnwrap(model.rows.first)
        let button = try XCTUnwrap(row.buttons?.first)
        await model.press(button, of: row)
        XCTAssertEqual(daemon.posted.map(\.0), [try XCTUnwrap(button.call)])
        daemon.refuses = HomeError(status: 409, text: "This notice is closed.")
        await model.press(button, of: row)
        XCTAssertEqual(model.problems, [row.id: "This notice is closed."])
    }
}
