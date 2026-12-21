import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

/// The agent kinds of Orca in the app: the names, the list and the warning (OVERSIRE-1077).
@MainActor
final class OrcaAgentBookTests: XCTestCase {
    private let kinds = [RuntimeAgent(id: "claude", name: "Claude Code"), RuntimeAgent(id: "opencode", name: "OpenCode"),
                         RuntimeAgent(id: "omp", name: "Oh My Pi", isDefault: true)]

    func testNameAndLabel() {
        XCTAssertEqual(OrcaAgentName.name("opencode"), "orca:opencode")
        XCTAssertEqual(OrcaAgentName.id("orca:opencode"), "opencode")
        XCTAssertEqual(OrcaAgentName.id(OrcaAgentName.name("omp")), "omp")
        XCTAssertNil(OrcaAgentName.id("opencode"), "an OverSire agent is not an Orca agent")
        XCTAssertNil(OrcaAgentName.id("claude"), "an OverSire agent is not an Orca agent")
        XCTAssertNil(OrcaAgentName.id("orca:"), "a name with no id")
        XCTAssertEqual(OrcaAgentName.label("opencode"), "opencode (Orca)")
        XCTAssertEqual(OrcaAgentName.label("omp"), "omp (Orca)")
    }

    func testMissingBaseCLI() {
        let book = OrcaAgentBook(runtime: { nil })
        book.seed(kinds)
        XCTAssertEqual(book.agents(), kinds)
        XCTAssertEqual(book.agents(machine: "")?.count, 3, "a book with no runtime keeps the list under the empty machine name")
        XCTAssertTrue(book.missing("codex"), "Orca does not list codex")
        XCTAssertFalse(book.missing("opencode"))
        XCTAssertFalse(book.missing("claude"))
        // Under "From Orca" come the kinds that no agent of OverSire starts with a model: claude has a model flag in OverSire and goes,
        // opencode has no model flag and stays, omp is not an OverSire CLI.
        XCTAssertEqual(book.pickable(config: RuntimeConfig()).map(\.id), ["opencode", "omp"])
        var added = RuntimeConfig()
        added.add("omp", cli: "claude")
        XCTAssertEqual(book.pickable(config: added).map(\.id), ["opencode"], "an agent that the user added with the name of a kind wins")
        XCTAssertTrue(RuntimeConfig.startsWithModel("claude", added: []))
        XCTAssertTrue(RuntimeConfig.startsWithModel("codex", added: []))
        XCTAssertFalse(RuntimeConfig.startsWithModel("opencode", added: []), "opencode has no model flag in OverSire")
        XCTAssertFalse(RuntimeConfig.startsWithModel("omp", added: []))
        XCTAssertTrue(RuntimeConfig.startsWithModel("omp", added: added.addedAgents))
    }

    func testNoListGivesNoWarning() {
        let book = OrcaAgentBook(runtime: { nil })
        XCTAssertNil(book.agents(), "no list was read")
        XCTAssertFalse(book.missing("codex"))
        XCTAssertEqual(book.pickable(config: RuntimeConfig()), [], "no section without a list")
        // An empty list (Orca is off) tells nothing.
        book.seed([], reason: "Orca is not running.")
        XCTAssertEqual(book.agents()?.count, 0)
        XCTAssertFalse(book.missing("codex"), "an empty list is not a list without codex")
        book.seed(kinds, machine: "mini")
        XCTAssertEqual(book.agents()?.count, 0, "the list of another machine is not the list of the sessions machine")
        XCTAssertEqual(book.agents(machine: "mini"), kinds)
        XCTAssertFalse(book.missing("codex"))
        book.seed(nil)
        XCTAssertNil(book.agents(), "no list again")
    }

    func testRefreshReadsOnceInTenMinutes() async {
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        let rt = Kinds()
        rt.agents = kinds
        let book = OrcaAgentBook(runtime: { rt }, now: { now })
        var changes = 0
        book.onChange = { changes += 1 }
        XCTAssertEqual(book.machine, rt.account.id)
        book.refresh()
        let read = await Wait.until { book.agents() != nil }
        XCTAssertTrue(read, "the list comes from the daemon")
        XCTAssertEqual(rt.reads, 1)
        XCTAssertEqual(changes, 1)
        XCTAssertTrue(book.missing("codex"))
        // A list younger than ten minutes needs no new read.
        book.refresh()
        await Task.yield()
        XCTAssertEqual(rt.reads, 1)
        now = now.addingTimeInterval(OrcaAgentBook.maxAge + 1)
        rt.agents = kinds + [RuntimeAgent(id: "codex", name: "Codex")]
        book.refresh()
        let again = await Wait.until { rt.reads == 2 && book.missing("codex") == false }
        XCTAssertTrue(again, "an old list reads again")
        // Orca is off: the read fails, the list stays, and the next try waits for ten minutes.
        rt.offline = true
        now = now.addingTimeInterval(OrcaAgentBook.maxAge + 1)
        book.refresh()
        let failed = await Wait.until { rt.reads == 3 }
        XCTAssertTrue(failed)
        await Task.yield()
        XCTAssertEqual(book.agents()?.count, 4, "a failed read keeps the last list")
        book.refresh()
        await Task.yield()
        XCTAssertEqual(rt.reads, 3, "a fresh failure tries again after ten minutes")
        now = now.addingTimeInterval(OrcaAgentBook.maxAge + 1)
        book.refresh()
        let retry = await Wait.until { rt.reads == 4 }
        XCTAssertTrue(retry)
    }

    /// A runtime that lists agent kinds, over a FakeRuntime.
    private final class Kinds: RuntimeAgentListing, @unchecked Sendable {
        let base = FakeRuntime()
        var agents: [RuntimeAgent] = []
        var reads = 0
        var offline = false
        var id: ProviderID { base.id }
        var account: AccountID { base.account }
        var capabilities: Set<Capability> { base.capabilities.union([.agentKinds]) }
        var pollPolicy: PollPolicy { base.pollPolicy }
        func probe() async throws -> Identity { try await base.probe() }
        func poll(since cursor: Cursor?) async throws -> EventPage { try await base.poll(since: cursor) }
        func environments() async throws -> [RuntimeEnvironment] { try await base.environments() }
        func repos(in env: RuntimeEnvironment?) async throws -> [RuntimeRepo] { try await base.repos(in: env) }
        func workspaces() async throws -> [Workspace] { try await base.workspaces() }
        func sessions(_ w: WorkspaceRef) async throws -> [RuntimeSession] { try await base.sessions(w) }
        func launch(_ r: LaunchRequest) async throws -> Launch { try await base.launch(r) }
        func runtimeAgents() async throws -> [RuntimeAgent] {
            reads += 1
            if offline { throw ProviderError.transport("Orca is not running.") }
            return agents
        }
        func models(agent: String, runtime id: String, repo: String?) async throws -> AgentModels { AgentModels(agent: agent, models: [], source: "orca") }
    }
}
