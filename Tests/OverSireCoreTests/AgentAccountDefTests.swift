import XCTest
@testable import OverSireCore

/// The defined account (OVERSIRE-882): the id, the env preview and the problems. The fixtures agent-account-env/
/// are shared with the Go tests of cli/wire.
final class AgentAccountDefTests: XCTestCase {
    private func fixtures(_ folder: String, file: String = #filePath) throws -> [(name: String, data: Data)] {
        let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contract/fixtures/\(folder)")
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.hasSuffix(".json") }.sorted()
        return try names.map { ($0, try Data(contentsOf: root.appendingPathComponent($0))) }
    }

    private func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    private func account(_ id: String = "claude:btd", harness: String = "claude", login: AgentAccountLogin = .oauth,
                         secretKey: String? = "CLAUDE_CODE_OAUTH_TOKEN") -> AgentAccountDef {
        AgentAccountDef(id: id, harness: harness, provider: .anthropic, login: login, secretKey: secretKey)
    }

    func testIDForm() {
        for id in ["claude:btd", "claude:zai-2", "codex:main"] { XCTAssertTrue(AgentAccountDef.validID(id), id) }
        for id in ["claude", "Claude:x", "claude:btd:x", "claude:", ":x", "claude:-x", "1claude:x"] { XCTAssertFalse(AgentAccountDef.validID(id), id) }
        XCTAssertEqual(account("codex:main", harness: "claude").problems(), [.harnessMismatch(harness: "codex")])
        XCTAssertEqual(account("claude").problems(), [.badID])
        XCTAssertTrue(account().problems().isEmpty)
    }

    func testLoginNameIsReserved() {
        XCTAssertEqual(account("claude:login").problems(), [.reservedName])
        XCTAssertEqual(AgentAccountDef.loginID(harness: "codex"), "codex:login")
        XCTAssertEqual(AgentAccountDef.loginHarness("codex:login"), "codex")
        XCTAssertNil(AgentAccountDef.loginHarness("claude:login-2"))
        XCTAssertNil(AgentAccountDef.loginHarness("claude:btd"))
    }

    func testDisplayLabel() {
        XCTAssertEqual(account().displayLabel, "Claude · Btd")
        var a = account()
        a.label = "Claude BTD"
        XCTAssertEqual(a.displayLabel, "Claude BTD")
    }

    func testEnvPreviewFixtures() throws {
        struct Case: Decodable { var def: AgentAccountDef; var preview: [AgentEnvPreview] }
        let cases = try fixtures("agent-account-env")
        XCTAssertGreaterThanOrEqual(cases.count, 5)
        for (name, data) in cases {
            let c = try decoder().decode(Case.self, from: data)
            XCTAssertEqual(c.def.envPreview(), c.preview, name)
            XCTAssertTrue(c.preview.filter(\.secret).allSatisfy { $0.value == nil }, name)
            XCTAssertTrue(c.def.problems().isEmpty, name)
        }
    }

    func testEnvPreviewKeepsSecretRowsWithoutValue() {
        var a = account(login: .subscription, secretKey: nil)
        a.env = [EnvVar(key: "TOKEN", secret: true), EnvVar(key: "NAME", value: "x")]
        XCTAssertEqual(a.envPreview(), [AgentEnvPreview(key: "TOKEN", secret: true, from: .account),
                                        AgentEnvPreview(key: "NAME", value: "x", from: .account)])
    }

    func testProblems() {
        XCTAssertEqual(account(secretKey: nil).problems(), [.noSecretKey])
        XCTAssertEqual(account(login: .subscription, secretKey: "X").problems(), [.secretKeyOnSubscription])
        XCTAssertEqual(account(secretKey: "OVERSIRE_X").problems(), [.badSecretKey])
        var a = account()
        a.baseUrl = "http://api.example.com/v1"
        XCTAssertEqual(a.problems(), [.badBaseURL])
        for ok in ["https://api.z.ai/api/anthropic", "http://localhost:4000", "http://gw.lan/v1", "http://127.0.0.1:8080", "http://[::1]:8080"] {
            a.baseUrl = ok
            XCTAssertTrue(a.problems().isEmpty, ok)
        }
        for bad in ["ftp://x.example.com", "https://u:p@x.example.com", "https://x.example.com/?k=v", "https://x.example.com/#f", "https://x.example.com/a b", "https://"] {
            a.baseUrl = bad
            XCTAssertEqual(a.problems(), [.badBaseURL], bad)
        }
        a.baseUrl = "https://x.example.com"
        a.env = [EnvVar(key: "ANTHROPIC_BASE_URL", value: "x")]
        XCTAssertEqual(a.problems(), [.setByAccount("ANTHROPIC_BASE_URL")])
        a.baseUrl = nil
        a.provider = .bedrock
        a.env = [EnvVar(key: "CLAUDE_CODE_USE_BEDROCK", value: "1")]
        XCTAssertEqual(a.problems(), [.setByAccount("CLAUDE_CODE_USE_BEDROCK")])
        a.env = [EnvVar(key: "CLAUDE_CODE_OAUTH_TOKEN", secret: true)]
        XCTAssertEqual(a.problems(), [.setByAccount("CLAUDE_CODE_OAUTH_TOKEN")])
        a.env = []
        a.models = ["opus": "m", "tiny": "m", "haiku": ""]
        XCTAssertEqual(a.problems(), [.emptyModel("haiku"), .badModelAlias("tiny")])
        a.models = nil
        a.env = (0...AgentAccountDef.maxEnv).map { EnvVar(key: "K\($0)", value: "v") }
        XCTAssertEqual(a.problems(), [.tooManyEnv])
        a.env = [EnvVar(key: "OVERSIRE_X", value: "v")]
        XCTAssertEqual(a.problems(), [.env(.reserved("OVERSIRE_X"))])
    }

    func testUsableOn() {
        var a = account()
        XCTAssertTrue(a.usable(on: "mbp"))
        a.machines = ["mini"]
        XCTAssertFalse(a.usable(on: "mbp"))
    }

    func testProviderPresets() {
        XCTAssertEqual(AgentProvider.presets[.zai]?.baseUrl, "https://api.z.ai/api/anthropic")
        XCTAssertEqual(AgentProvider.presets.count, 7)
        let p = try? JSONDecoder().decode(AgentProvider.self, from: Data(#""later""#.utf8))
        XCTAssertEqual(p?.rawValue, "later")
    }
}
