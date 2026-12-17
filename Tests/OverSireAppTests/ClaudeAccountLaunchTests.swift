import OverSireCore
import XCTest
@testable import OverSireApp

/// The Claude account of the artifact target of a project rides along with each Claude start (OVERSIRE-701).
final class ClaudeAccountLaunchTests: XCTestCase {
    private let item = Item(id: "i1", key: "ACME-142", title: "Fix the sync", url: "https://plane/ACME-142", statusOptionId: nil, fields: [:],
                            assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(),
                            commentCount: 0, lastComment: nil, mentionsMe: false)

    /// A config with the artifact target of the project ACME set to the Claude account `btd`.
    private func config(target: String? = "claude:btd") -> ProjectsConfig {
        var cfg = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.artifacts = target
        cfg.setLocal("ACME", l)
        return cfg
    }

    private func starter(_ cfg: ProjectsConfig) -> RunbookStarter {
        var s = RunbookStarter()
        s.cfg = { cfg }
        return s
    }

    // MARK: AgentLaunch.withArtifactAccount

    func testAClaudeAgentWithNoAccountTakesTheTargetAccount() {
        let secret = AgentSecretRef(agent: "claude", scope: "mac")
        let l = AgentLaunch(profile: "claude", cli: "claude", env: ["A": "1"], envSecrets: ["B": secret])
        let out = l.withArtifactAccount("claude:btd")
        XCTAssertEqual(out.definedAccount, "claude:btd")
        XCTAssertEqual(out.env, ["A": "1"])
        XCTAssertEqual(out.envSecrets, ["B": secret])
        XCTAssertNil(l.definedAccount, "the start is a value")
    }

    func testAnExplicitAccountStays() {
        let l = AgentLaunch(profile: "claude", cli: "claude", definedAccount: "claude:other")
        XCTAssertEqual(l.withArtifactAccount("claude:btd").definedAccount, "claude:other")
        XCTAssertEqual(l.withArtifactAccount("claude:other"), l)
    }

    func testAnotherCLITakesNoAccount() {
        let l = AgentLaunch(profile: "codex", cli: "codex")
        XCTAssertEqual(l.withArtifactAccount("claude:btd"), l)
        XCTAssertNil(l.withArtifactAccount("claude:btd").definedAccount)
    }

    func testOtherTargetsChangeNothing() {
        let l = AgentLaunch(profile: "claude", cli: "claude")
        for t in ["mac", "trebi", "claude:", "claude:Bad", nil] as [String?] {
            XCTAssertEqual(l.withArtifactAccount(t), l, "\(String(describing: t)) is no Claude account")
        }
    }

    func testATokenInTheEnvStays() {
        let l = AgentLaunch(profile: "claude", cli: "claude", env: ["CLAUDE_CODE_OAUTH_TOKEN": "tok"])
        let out = l.withArtifactAccount("claude:btd")
        XCTAssertEqual(out.env, ["CLAUDE_CODE_OAUTH_TOKEN": "tok"])
        XCTAssertEqual(out.definedAccount, "claude:btd")
    }

    // MARK: ProjectsConfig.launch

    func testTheLaunchOfAnItemCarriesTheAccount() {
        let out = config().launch(for: item).agent
        XCTAssertEqual(out.definedAccount, "claude:btd")
        let plain = ProjectsConfig().launch(for: item).agent
        XCTAssertEqual(out.env, plain.env, "the env does not change")
        XCTAssertEqual(out.envSecrets, plain.envSecrets, "the secrets do not change")
        XCTAssertNil(plain.definedAccount)
    }

    func testTheLaunchOfAnItemWithAnotherTargetOrAgent() {
        XCTAssertNil(config(target: "mac").launch(for: item).agent.definedAccount)
        XCTAssertNil(config(target: nil).launch(for: item).agent.definedAccount)
        XCTAssertNil(config().launch(for: item, agent: "codex").agent.definedAccount, "the project target is for claude only")
    }

    func testTheLaunchOfAnItemOfAnotherProject() {
        let other = Item(id: "i2", key: "OTHER-1", title: "Fix", url: "https://plane/OTHER-1", statusOptionId: nil, fields: [:],
                         assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(),
                         commentCount: 0, lastComment: nil, mentionsMe: false)
        XCTAssertNil(config().launch(for: other).agent.definedAccount)
    }

    // MARK: RunbookStarter.spec

    func testTheRunbookSpecCarriesTheAccount() throws {
        let s = try starter(config()).spec("claude", key: item.key, title: item.title)
        XCTAssertEqual(s.definedAccount, "claude:btd")
        let plain = try starter(ProjectsConfig()).spec("claude", key: item.key, title: item.title)
        XCTAssertNil(plain.definedAccount)
        XCTAssertEqual(s.env, plain.env, "the env does not change")
        XCTAssertEqual(s.envSecrets, plain.envSecrets, "the secrets do not change")
    }

    func testTheRunbookSpecOfAnotherCLI() throws {
        let s = try starter(config()).spec("codex", key: item.key, title: item.title)
        XCTAssertNil(s.definedAccount, "the account is for the claude CLI")
    }
}
