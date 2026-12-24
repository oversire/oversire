import XCTest
import OverSireAI
@testable import OverSireApp

final class AIEngineChoiceTests: XCTestCase {
    func testTheLocalCLIFallsBackToAPassedKey() throws {
        var cfg = AIConfig()
        cfg.baseURL = "https://api.anthropic.com"
        cfg.model = "m"
        cfg.verified = cfg.fingerprint(key: "k")
        XCTAssertEqual(AIClient.engines(cfg, key: "k").map(\.id), [.apiKey])

        cfg.engine = .localCLI
        cfg.cliHarness = "claude"
        XCTAssertEqual(AIClient.engines(cfg, key: "k").map(\.id), [.localCLI, .apiKey])
        XCTAssertEqual(AIClient.engines(cfg, key: "other").map(\.id), [.localCLI], "a key with no passed Test is no fallback")
        cfg.fallback = .skip
        XCTAssertEqual(AIClient.engines(cfg, key: "k").map(\.id), [.localCLI])
    }

    func testTheTestCoversTheEngineAndTheHarness() throws {
        var cfg = AIConfig()
        cfg.enabled = true
        cfg.engine = .localCLI
        cfg.cliHarness = "claude"
        XCTAssertFalse(cfg.isOn(key: nil))
        cfg.cliVerified = cfg.cliFingerprint
        XCTAssertTrue(cfg.isOn(key: nil), "the local CLI needs no key")
        cfg.cliModel = "claude-haiku-5-5"
        XCTAssertTrue(cfg.isOn(key: nil), "a new model keeps the pass")
        cfg.cliHarness = "codex"
        XCTAssertFalse(cfg.isOn(key: nil), "a new harness needs a new Test")
        cfg.engine = .apiKey
        XCTAssertFalse(cfg.isOn(key: "k"))

        let old = try JSONDecoder().decode(AIConfig.self, from: Data(#"{"enabled":true,"model":"m"}"#.utf8))
        XCTAssertEqual(old.engine, .apiKey, "an old config keeps the API key")
        XCTAssertEqual(old.fallback, .apiKey)
        XCTAssertEqual(old.cliLimitPause, 90)
    }

    func testOldItemSummaryKeyIsIgnored() throws {
        let old = try JSONDecoder().decode(AIConfig.self, from: Data(#"{"enabled":true,"model":"m","itemSummary":true}"#.utf8))
        XCTAssertTrue(old.enabled)
        XCTAssertEqual(old.model, "m")
        let encoded = try JSONEncoder().encode(old)
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(obj["itemSummary"])
    }

    /// OVERSIRE-1095: the map gives the order. An old config.json still has the key.
    func testOldQueueOrderKeyIsIgnored() throws {
        let old = try JSONDecoder().decode(AIConfig.self, from: Data(#"{"enabled":true,"queueOrder":false,"agentChecks":false}"#.utf8))
        XCTAssertTrue(old.enabled)
        XCTAssertFalse(old.agentChecks, "the keys around it still decode")
        XCTAssertEqual(old, try JSONDecoder().decode(AIConfig.self, from: Data(#"{"enabled":true,"agentChecks":false}"#.utf8)), "the old key changes nothing")
        let back = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        XCTAssertNil(back["queueOrder"], "the app does not write the old key again")
    }

    func testTheSettingsOfTheRemovedAssistantStayAfterASave() throws {
        let file = #"{"assistant":{"follow":false,"hotkey":{"keyCode":38,"modifiers":2304},"permissions":{"read":"askOnce"},"retention":"always"}}"#
        let saved = try JSONEncoder().encode(JSONDecoder().decode(AIConfig.self, from: Data(file.utf8)))
        func assistant(_ data: Data) throws -> NSDictionary? {
            (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["assistant"] as? NSDictionary
        }
        XCTAssertEqual(try assistant(saved), try XCTUnwrap(assistant(Data(file.utf8))))
    }
}
