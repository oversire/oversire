import XCTest
import OverSireCore
@testable import OverSireApp

/// The artifact target of a project in the local settings (OVERSIRE-700).
final class ProjectLocalSettingsArtifactsTests: XCTestCase {
    func testAnOldConfigDecodesToNil() throws {
        let s = try JSONDecoder().decode(ProjectLocalSettings.self, from: Data(#"{"icon":"auto","github":["a/b"]}"#.utf8))
        XCTAssertNil(s.artifacts)
        let e = try JSONEncoder().encode(s)
        XCTAssertFalse(String(decoding: e, as: UTF8.self).contains("artifacts"), "a project with no target writes no key")
    }

    func testAClaudeTargetRoundTripsAndIsShared() throws {
        var cfg = ProjectsConfig()
        var l = cfg.local("ACME")
        l.artifacts = "claude:btd"
        cfg.setLocal("ACME", l)
        let back = try JSONDecoder().decode(ProjectsConfig.self, from: JSONEncoder().encode(cfg))
        XCTAssertEqual(back.local("ACME").artifacts, "claude:btd")
        let shared = back.shared
        XCTAssertEqual(shared.settings["ACME"]?.artifacts, "claude:btd")
        var client = ProjectsConfig()
        client.shared = shared
        XCTAssertEqual(client.local("ACME").artifacts, "claude:btd", "ProjectsShared carries the target to the clients")
    }

    func testClaudeAccountOfAKey() {
        var cfg = ProjectsConfig()
        cfg.setLocal("ACME", { var l = cfg.local("ACME"); l.artifacts = "claude:btd"; return l }())
        XCTAssertEqual(cfg.artifactTarget("ACME")?.raw, "claude:btd")
        XCTAssertEqual(cfg.claudeAccount(of: "ACME-142"), "btd")
        XCTAssertEqual(cfg.claudeAccount(of: "ACME"), "btd")
        XCTAssertNil(cfg.claudeAccount(of: "OTHER-1"))
        XCTAssertEqual(cfg.claudeAccount(of: "acme-142"), "btd", "the settings key is case-insensitive, as local()")
    }

    func testArtifactTargetsMapsEachProjectWithATarget() {
        var cfg = ProjectsConfig()
        cfg.setLocal("ACME", { var l = cfg.local("ACME"); l.artifacts = "claude:btd"; return l }())
        cfg.setLocal("WEB", { var l = cfg.local("WEB"); l.artifacts = "mac"; return l }())
        cfg.setLocal("OLD", { var l = cfg.local("OLD"); l.artifacts = ""; return l }())
        cfg.setLocal("BAD", { var l = cfg.local("BAD"); l.artifacts = "cloud"; return l }())
        cfg.setLocal("NONE", cfg.local("NONE"))
        let t = cfg.artifactTargets
        XCTAssertEqual(t.projects, ["ACME": "claude:btd", "WEB": "mac"])
    }

    func testStoredTrebiReadsAsThisMac() {
        var cfg = ProjectsConfig()
        cfg.setLocal("WEB", { var l = cfg.local("WEB"); l.artifacts = "trebi"; return l }())
        XCTAssertNil(cfg.artifactTarget("WEB"))
        XCTAssertNil(cfg.artifactTargets.projects["WEB"])
    }
}
