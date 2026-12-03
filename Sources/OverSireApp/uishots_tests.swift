import Foundation
import OverSireCore

// Project settings › Tests for the shots: a SwiftPM map with a pending AI check and unmapped Contract/, and a Go map.
extension UIShots {
    static func testMapBook() -> TestMapBook {
        var l = PROJECTS_CFG.local("OVERSIRE")
        l.github = ["oversire/oversire", "oversire/cli"]
        PROJECTS_CFG.setLocal("OVERSIRE", l)

        let now = Date()
        let ago = { (h: Double) in now.addingTimeInterval(-h * 3600) }
        let targets: [(String, [String], Int)] = [
            ("ContractTests", ["Tests/ContractTests", "Contract/schema", "Contract/fixtures"], 2),
            ("OverSireCoreTests", ["Tests/OverSireCoreTests", "Sources/OverSireCore"], 1),
            ("OverSireSyncTests", ["Tests/OverSireSyncTests", "Sources/OverSireSync", "Sources/OverSireCore"], 2),
            ("OverSireAITests", ["Tests/OverSireAITests", "Sources/OverSireAI", "Sources/OverSireCore", "Contract/prompts"], 2),
            ("OverSireAppTests", ["Tests/OverSireAppTests", "Sources/OverSireApp", "Sources/OverSireSync", "Sources/OverSireAI", "Sources/Providers"], 9),
            ("OverSireAssistantTests", ["Tests/OverSireAssistantTests", "Sources/OverSireAssistant"], 3),
            ("OverSireTestKitTests", ["Tests/OverSireTestKitTests", "Sources/OverSireTestKit"], 2),
            ("GitHubKitTests", ["Tests/GitHubKitTests", "Sources/GitHubKit"], 1),
            ("TrackerPlaneTests", ["Tests/TrackerPlaneTests", "Sources/Providers/TrackerPlane"], 3),
            ("CodeHostGitHubTests", ["Tests/CodeHostGitHubTests", "Sources/Providers/CodeHostGitHub"], 3),
            ("CIGitHubActionsTests", ["Tests/CIGitHubActionsTests", "Sources/Providers/CIGitHubActions"], 3),
            ("RuntimeDaemonTests", ["Tests/RuntimeDaemonTests", "Sources/Providers/RuntimeDaemon"], 2),
            ("AIEngineAgentBinderTests", ["Tests/AIEngineAgentBinderTests", "Sources/AIEngineAgentBinder"], 3),
            ("LiveTests", ["Tests/LiveTests"], 6),
        ]
        let graph = TestGraph(repo: "oversire/oversire", suite: "swiftpm:.", kind: .swiftpm, version: 1, manifest: "9b2f6a0c",
                              units: targets.map { t in
                                  TestGraphUnit(name: t.0, reads: t.1.map { TestRead(path: $0, deep: true) },
                                                deps: (0..<t.2).map { "dep\($0)" }, args: ["--filter", t.0])
                              }, builtAt: ago(2))
        let rules = [TestMapRule(glob: "docs/**", target: .none, source: .default),
                     TestMapRule(glob: "*.md", target: .none, source: .default),
                     TestMapRule(glob: "Package.swift", target: .all, source: .default),
                     TestMapRule(glob: ".github/**", target: .all, source: .user, note: "CI files change the build")]
        let swiftpm = TestMapSuite(id: "swiftpm:.", kind: .swiftpm, root: ".", command: ["swift", "test"], rules: rules)
        var checked = swiftpm
        checked.rules = rules + [TestMapRule(glob: "Contract/fixtures/**", target: .units, units: ["ContractTests"], source: .ai),
                                 TestMapRule(glob: "Contract/prompts/**", target: .units, units: ["OverSireAITests", "ContractTests"], source: .ai),
                                 TestMapRule(glob: "scripts/**", target: .none, source: .ai, note: "No test reads the scripts")]
        let pending = TestMapProposal(mode: .check, base: 7, suites: [checked],
                                      notes: ["ContractTests read the fixtures, so the two suspects came from Contract/ changes."],
                                      engine: "claude/sonnet", at: ago(0.3))
        let map = TestMap(repo: "oversire/oversire", revision: 7, state: .active, suites: [swiftpm], pending: pending, updatedAt: ago(26), updatedBy: "fritz")
        let view = TestMapView(map: map, graphs: [graph],
                               unmapped: TestUnmapped(files: 212, dirs: [TestDirCount(dir: "Contract", files: 180), TestDirCount(dir: "scripts", files: 32)]),
                               suspects: [TestSuspect(suite: "swiftpm:.", unit: "ContractTests", run: "vr_01", at: ago(30)),
                                          TestSuspect(suite: "swiftpm:.", unit: "OverSireAITests", run: "vr_02", at: ago(80))])

        let go = TestMapSuite(id: "go:.", kind: .go, root: ".", command: ["go", "test", "./..."],
                              rules: [TestMapRule(glob: "docs/**", target: .none, source: .default), TestMapRule(glob: "go.mod", target: .all, source: .default)])
        let pkgs = ["wire", "server", "verify", "testmap", "sessions", "runbook", "events", "group", "store"]
        let goGraph = TestGraph(repo: "oversire/cli", suite: "go:.", kind: .go, version: 1, manifest: "1c2d", units: pkgs.map {
            TestGraphUnit(name: "./\($0)", reads: [TestRead(path: $0), TestRead(path: "wire")], deps: ["wire"], args: ["./\($0)"])
        }, builtAt: ago(5))
        let cli = TestMapView(map: TestMap(repo: "oversire/cli", revision: 3, state: .active, suites: [go], updatedAt: ago(5), updatedBy: "mini"),
                              graphs: [goGraph], unmapped: TestUnmapped(files: 0, dirs: []))

        let history = [
            TestMapRevision(repo: "oversire/oversire", revision: 7, at: ago(26), actorType: .human, actor: "fritz", action: .edited, summary: "Added .github/** → All tests", map: map),
            TestMapRevision(repo: "oversire/oversire", revision: 6, at: ago(50), actorType: .system, actor: "mini", action: .refreshed, summary: "The graph has 14 test targets", map: map),
            TestMapRevision(repo: "oversire/oversire", revision: 5, at: ago(120), actorType: .agent, actor: "claude", action: .approved, summary: "Approved the AI draft: +2 rules", map: map),
        ]
        let b = TestMapBook(home: { nil }, local: { nil }, ai: { nil })
        b.seed(home: "mini", views: [view, cli],
               settings: [VerifyRepoSettings(repo: "oversire/oversire", pushCheck: .warn, jobs: [VerifyJobCover(workflow: "CI", job: "*", commands: [])], runOn: "mini"),
                          VerifyRepoSettings(repo: "oversire/cli", pushCheck: .warn, jobs: [], runOn: "mini")],
               workflows: ["oversire/oversire": [CIWorkflow(id: "1", name: "CI"), CIWorkflow(id: "2", name: "Release")],
                           "oversire/cli": [CIWorkflow(id: "3", name: "ci"), CIWorkflow(id: "4", name: "release")]],
               history: ["oversire/oversire": history], features: [TestMapsView.attestFeature])
        return b
    }
}
