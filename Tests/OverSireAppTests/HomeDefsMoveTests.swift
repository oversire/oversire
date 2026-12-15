import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// The one-time move of the store agents and accounts to home (OVERSIRE-937).
@MainActor
final class HomeDefsMoveTests: XCTestCase {
    private var rig = CatalogRig()
    private let at = CatalogRig.at

    override func setUp() async throws {
        rig = CatalogRig()
        RuntimeConfig.shared = SharedAgents()
    }

    override func tearDown() async throws {
        RuntimeConfig.shared = SharedAgents()
        rig.cleanUp()
    }

    private func agent(_ name: String, account: String? = nil, model: String? = nil, at t: Date) -> AgentDef {
        var d = AgentDef(name: name, cli: "claude", account: account, model: model)
        d.updatedAt = t
        return d
    }

    private func account(_ id: String, at t: Date) -> AgentAccountDef {
        var a = AgentAccountDef(id: id, harness: "claude", provider: .anthropic, login: .oauth, secretKey: "CLAUDE_CODE_OAUTH_TOKEN")
        a.updatedAt = t
        return a
    }

    /// The data of mbp: home has claude-btd newer, the store has intake and claude:personal that home lacks.
    private func seedHome() {
        rig.daemon.accountDefs = [account("claude:btd", at: at)]
        rig.daemon.agentDefs = [agent("claude", at: at), agent("claude-btd", account: "claude:btd", at: at),
                                agent("claude-sonnet", model: "sonnet", at: at)]
    }

    private var store: (agents: [AgentDef], accounts: [AgentAccountDef]) {
        ([agent("claude", at: at),
          agent("claude-btd", at: at.addingTimeInterval(-3600)),
          agent("claude-sonnet", model: "claude-sonnet-4-5", at: at.addingTimeInterval(60)),
          agent("intake", account: "claude:personal", at: at.addingTimeInterval(60))],
         [account("claude:personal", at: at.addingTimeInterval(60))])
    }

    func testMovesWhatHomeLacksAndNewerCopies() async throws {
        seedHome()
        let mbp = try rig.app("mbp")
        await mbp.catalog.load()
        let out = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        XCTAssertEqual(out?.accounts, ["claude:personal"])
        XCTAssertEqual(out?.agents, ["claude-sonnet", "intake"], "a newer store copy wins, an older one stays")
        XCTAssertEqual(out?.open, false)
        XCTAssertEqual(mbp.cfg.homeDefsMoved, ["mbp"])
        let home = Dictionary(uniqueKeysWithValues: (rig.daemon.agentDefs ?? []).map { ($0.name, $0) })
        XCTAssertEqual(home["claude-btd"]?.account, "claude:btd", "home keeps its newer copy")
        XCTAssertEqual(home["claude-sonnet"]?.model, "claude-sonnet-4-5")
        XCTAssertEqual(home["intake"]?.account, "claude:personal")
        XCTAssertEqual(mbp.catalog.sharedDef("intake")?.account, "claude:personal", "the catalog reads home after the move")
        XCTAssertNotNil(mbp.catalog.accounts.account("claude:personal"))
    }

    func testRunsOneTimeForEachIdentity() async throws {
        seedHome()
        let mbp = try rig.app("mbp")
        await mbp.catalog.load()
        _ = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        let puts = rig.daemon.requests.filter { $0.httpMethod == "PUT" }.count
        let again = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        XCTAssertNil(again)
        XCTAssertEqual(rig.daemon.requests.filter { $0.httpMethod == "PUT" }.count, puts)
        let other = await mbp.catalog.moveStore(agents: [], accounts: [], identity: "cloud-2")
        XCTAssertEqual(other, HomeDefsMove.Outcome(), "a new store identity moves one time too")
        XCTAssertEqual(mbp.cfg.homeDefsMoved, ["mbp", "cloud-2"])
    }

    func testNoMoveBeforeAGoodRead() async throws {
        seedHome()
        let mbp = try rig.app("mbp")
        let early = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        XCTAssertNil(early, "no read of home yet")
        await mbp.catalog.load()
        mbp.home = .old("mini")
        let old = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        XCTAssertNil(old, "an old home has no agent routes")
        XCTAssertTrue(mbp.cfg.homeDefsMoved.isEmpty)
    }

    func testOfflineLeavesTheMoveOpen() async throws {
        seedHome()
        let mbp = try rig.app("mbp")
        await mbp.catalog.load()
        rig.daemon.online = false
        let out = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        XCTAssertEqual(out?.open, true)
        XCTAssertTrue(mbp.cfg.homeDefsMoved.isEmpty, "the move runs again later")
        rig.daemon.online = true
        await mbp.catalog.load()
        let next = await mbp.catalog.moveStore(agents: store.agents, accounts: store.accounts, identity: "mbp")
        XCTAssertEqual(next?.agents, ["claude-sonnet", "intake"])
        XCTAssertEqual(mbp.cfg.homeDefsMoved, ["mbp"])
    }

    func testARefusedRecordDoesNotBlock() async throws {
        seedHome()
        let mbp = try rig.app("mbp")
        await mbp.catalog.load()
        let lost = agent("lost", account: "claude:gone", at: at)
        let out = await mbp.catalog.moveStore(agents: store.agents + [lost], accounts: store.accounts, identity: "mbp")
        XCTAssertEqual(out?.refused.keys.sorted(), ["lost"])
        XCTAssertEqual(out?.agents, ["claude-sonnet", "intake"])
        XCTAssertEqual(mbp.cfg.homeDefsMoved, ["mbp"], "a refused record does not keep the move open")
    }

    func testThePlanSendsTheEnvForAllAgentsLast() {
        var all = AgentDef(name: AgentDef.allAgents)
        all.updatedAt = at
        let p = HomeDefsMove.plan(agents: [all, agent("b", at: at), agent("a", at: at)], accounts: [], homeAgents: [], homeAccounts: [])
        XCTAssertEqual(p.agents.map(\.name), ["a", "b", AgentDef.allAgents])
    }
}
