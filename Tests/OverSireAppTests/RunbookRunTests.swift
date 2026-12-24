import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

final class RunbookRunTests: XCTestCase {
    private let summary = ProjectSummary(ref: ProjectRef(account: AccountID(provider: "plane", id: "ocral"), id: "p1", key: "OVERSIRE"),
                                         identifier: "OVERSIRE", title: "OverSire", url: "https://app.plane.so/ocral/projects/p1", closed: false)
    private let item = Item(id: "i341", key: "OVERSIRE-341", title: "Retry a failed sync", url: "https://app.plane.so/ocral/browse/OVERSIRE-341/",
                            statusOptionId: nil, fields: [:], assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(),
                            activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)

    private func config() -> ProjectsConfig {
        var cfg = ProjectsConfig()
        cfg.runtime.add("claude-max", cli: "claude")
        cfg.runtime.profiles["claude-max"]?.model = "claude-opus-5-5"
        cfg.runtime.runbooks = cfg.runtime.defaultRunbooks
        return cfg
    }

    private func start(_ book: Runbook) -> RunbookStart {
        RunbookStart(item: ItemRef(project: summary.ref, id: item.id, key: item.key, url: URL(string: item.url)!), title: item.title,
                     repo: "/src/oversire-workspace", runbook: book, agents: [:])
    }

    // MARK: Book

    func testTheBookKeepsTheNewestRunOfEachItem() async throws {
        let rt = FakeRuntime()
        let clock = Ticks()
        rt.runbooks.now = { clock.next() }
        let cfg = config()
        let book = RunbookBook(runtime: { rt })
        let s = start(cfg.runtime.runbooks[1])
        let first = try rt.runbooks.start(s)
        await book.refresh()
        XCTAssertEqual(book.run(for: "OVERSIRE-341"), first)
        XCTAssertEqual(book.open.map(\.id), [first.id])
        XCTAssertTrue(book.waiting.isEmpty)

        let paused = try rt.runbooks.act(.pause, on: first.id)
        let changed = expectation(forNotification: RunbookBook.changed, object: book)
        book.apply(paused)
        await fulfillment(of: [changed], timeout: 1)
        XCTAssertEqual(book.waiting.map(\.id), [first.id])
        book.apply(first)
        XCTAssertEqual(book.run(for: "OVERSIRE-341")?.state, .paused, "an older copy of the run does not win")

        let stopped = try rt.runbooks.act(.stop, on: first.id)
        book.apply(stopped)
        var later = try rt.runbooks.start(s)
        later.started = stopped.started.addingTimeInterval(60)
        book.apply(later)
        book.apply(stopped)
        XCTAssertEqual(book.run(for: "OVERSIRE-341")?.id, later.id, "a newer run of the item wins")
    }

    func testTheBookReadsNothingWithoutRunbooks() async throws {
        let rt = FakeRuntime(capabilities: [.sessionInput])
        let book = RunbookBook(runtime: { rt })
        let cfg = config()
        _ = try rt.runbooks.start(start(cfg.runtime.runbooks[1]))
        await book.refresh()
        XCTAssertTrue(book.open.isEmpty)
    }

    // MARK: Orca agents (OVERSIRE-1077)

    func testOrcaAgentStepIsValid() throws {
        let savedOrca = OrcaAgentBook.shared.agents()
        defer { OrcaAgentBook.shared.seed(savedOrca) }
        OrcaAgentBook.shared.seed([RuntimeAgent(id: "opencode", name: "OpenCode"), RuntimeAgent(id: "omp", name: "Oh My Pi")])
        let cfg = config()
        let names = cfg.runtime.runbookAgents
        XCTAssertTrue(names.contains("orca:opencode") && names.contains("orca:omp") && names.contains("claude-max"), "the Orca agents are names that a step can take")
        var book = try XCTUnwrap(cfg.runtime.runbook("ship"))
        book.steps[0].agent = "orca:opencode"
        XCTAssertEqual(book.validate(agents: names), [], "a step with an Orca agent is valid")
        let spec = try cfg.stepLaunch("orca:opencode", key: item.key, title: item.title)
        XCTAssertEqual([spec.cli, spec.profile, spec.runtimeAgent].map { "\($0 ?? "nil")" }, ["opencode", "orca:opencode", "opencode"])
        XCTAssertNil(spec.command, "the kind starts itself, so the spec has no command")
        XCTAssertNil(spec.env)
        XCTAssertNil(spec.model, "no model of the project")
        // With no list from Orca, the step names an agent that is not there.
        OrcaAgentBook.shared.seed(nil)
        XCTAssertEqual(book.validate(agents: cfg.runtime.runbookAgents).map(\.text), ["Implement: there is no agent orca:opencode."])
    }

    /// A time that moves 1 s on each read.
    private final class Ticks: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_792_400_000)
        func next() -> Date { lock.withLock { t += 1; return t } }
    }
}
