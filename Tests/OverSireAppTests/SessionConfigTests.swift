import OverSireCore
import XCTest
@testable import OverSireApp

final class SessionConfigTests: XCTestCase {
    func testEmptyJSONGivesTheDefaults() throws {
        let c = try JSONDecoder().decode(SessionConfig.self, from: Data("{}".utf8))
        XCTAssertEqual(c, SessionConfig())
        XCTAssertTrue(c.enabled)
        XCTAssertTrue(c.intake)
        XCTAssertNil(c.lastProject)
        XCTAssertEqual(c.maxBytes, 10 * 1024 * 1024)
        XCTAssertEqual(c.shortcutLabel, "⌃⌥⌘N")
    }

    func testOldConfigWithNoSessionKeyDecodes() throws {
        let cap = try JSONDecoder().decode(CaptureConfig.self, from: Data(#"{"enabled":true,"keyCode":45,"modifiers":6144,"snap":{}}"#.utf8))
        XCTAssertEqual(cap.session, SessionConfig())
        XCTAssertEqual(cap.shortcutLabel, "⌃⌥N", "the New item sheet keeps its own shortcut")
        let rt = try JSONDecoder().decode(RuntimeConfig.self, from: Data(#"{"agent":"codex"}"#.utf8))
        XCTAssertEqual(rt.sessionIntakePrompt, SessionPrompt.intakeDefault)
        XCTAssertEqual(rt.sessionFilesPrompt, SessionPrompt.filesDefault)
    }

    func testRoundTripKeepsEachField() throws {
        var c = SessionConfig()
        c.enabled = false
        c.keyCode = 1
        c.modifiers = 0x0900
        c.intake = false
        c.lastProject = "ocral/p1"
        c.maxBytes = 5 * 1024 * 1024
        let back = try JSONDecoder().decode(SessionConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back, c)
        var r = RuntimeConfig()
        r.sessionIntakePrompt = "a {key}"
        r.sessionFilesPrompt = "b {paths}"
        XCTAssertEqual(try JSONDecoder().decode(RuntimeConfig.self, from: JSONEncoder().encode(r)), r)
    }

    private func item(_ key: String) -> Item {
        Item(id: "i1", key: key, title: "Show the Orca agents", url: "https://plane/\(key)", statusOptionId: nil, fields: [:],
             assignees: [], labels: [], author: nil, updatedBy: nil, updatedAt: Date(), activityAt: Date(), commentCount: 0, lastComment: nil, mentionsMe: false)
    }

    // OVERSIRE-1077
    func testAgentModelDecodes() throws {
        func decode(_ json: String) throws -> ProjectLocalSettings { try JSONDecoder().decode(ProjectLocalSettings.self, from: Data(json.utf8)) }
        XCTAssertNil(try decode(#"{"agent":"claude"}"#).agentModel, "a config with no key has no model")
        let l = try decode(#"{"agent":"orca:opencode","agentModel":"opencode-go/deepseek-v4.1-flash"}"#)
        XCTAssertEqual(l.agent, "orca:opencode")
        XCTAssertEqual(l.agentModel, "opencode-go/deepseek-v4.1-flash")
        var c = ProjectsConfig()
        var own = ProjectLocalSettings()
        own.agentModel = "m"
        c.setLocal("SLING", own)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.local("sling").agentModel, "m")
    }

    func testProjectModelGoesIntoTheLaunch() {
        var cfg = ProjectsConfig()
        var l = ProjectLocalSettings()
        l.agent = "orca:opencode"
        l.agentModel = "opencode-go/deepseek-v4.1-flash"
        cfg.setLocal("CAR", l)
        let (a, _) = cfg.launch(for: item("CAR-153"))
        XCTAssertEqual(a, AgentLaunch(profile: "orca:opencode", cli: "opencode", model: "opencode-go/deepseek-v4.1-flash", runtimeAgent: "opencode"))
        // Another agent for one start: the model of the project stays out.
        let other = cfg.launch(for: item("CAR-153"), agent: "claude").agent
        XCTAssertEqual(other.profile, "claude")
        XCTAssertNil(other.model)
        XCTAssertNil(other.runtimeAgent)
        // A model with no agent is the model of the default agent of the app.
        var m = ProjectLocalSettings()
        m.agentModel = "claude-opus-5-5"
        cfg.setLocal("OTHER", m)
        let plain = cfg.launch(for: item("OTHER-1")).agent
        XCTAssertEqual([plain.profile, plain.model, plain.runtimeAgent].map { "\($0 ?? "nil")" }, ["claude", "claude-opus-5-5", "nil"])
        XCTAssertEqual(cfg.sessions(of: summary("OTHER")).line,
                       "OTHER sessions open as tabs: one tab for each epic. Code goes to .wt/{key}. Sessions use the default agent with model claude-opus-5-5.")
    }

    private func summary(_ id: String) -> ProjectSummary {
        ProjectSummary(ref: ProjectRef(account: AccountID(provider: ProviderID(rawValue: "plane"), id: "ocral"), id: "p1", key: id), identifier: id, title: id, url: "", closed: false)
    }

    // OVERSIRE-1073
    func testSessionsInDefaultsToTab() throws {
        func decode(_ json: String) throws -> ProjectLocalSettings { try JSONDecoder().decode(ProjectLocalSettings.self, from: Data(json.utf8)) }
        XCTAssertEqual(try decode(#"{"muted":true}"#).sessionsIn, .tab, "a config with no key opens the sessions in tabs")
        XCTAssertEqual(try decode(#"{"sessionsIn":"workspace"}"#).sessionsIn, .workspace)
        XCTAssertEqual(try decode(#"{"sessionsIn":"card"}"#).sessionsIn, .tab, "a value that is not known gives the default")
        var c = ProjectsConfig()
        var own = ProjectLocalSettings()
        own.sessionsIn = .workspace
        c.setLocal("SLING", own)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(back.local("sling").sessionsIn, .workspace)
        XCTAssertEqual(back.sessionPlace("SLING"), .workspace)
        XCTAssertEqual(back.sessionPlace("OTHER"), .tab)
    }
}
