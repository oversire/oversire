import OverSireCore
import OverSireSync
import XCTest
@testable import OverSireApp

private final class ArtifactKeys: CredentialKeeping, @unchecked Sendable {
    func get(_ key: String) -> String? { "t" }
    func set(_ key: String, _ value: String) {}
}

/// The question of a change of the "Artifacts go to" popup (OVERSIRE-700).
@MainActor
final class ArtifactMoveConfirmTests: XCTestCase {
    private actor Outlet: EventOutlet {
        var rows: [EventDraft] = []
        func append(_ drafts: [EventDraft]) async { rows += drafts }
        func link(_ links: [ItemLink]) async {}
    }

    private var saved: ProjectsConfig!
    private typealias Question = (_ title: String, _ info: String, _ button: String, NSWindow?, _ yes: @escaping () -> Void) -> Void
    private var question: Question!
    private var tell: ((String, String, NSWindow?) -> Void)!
    private var desk: (() -> EventDesk)!
    private var asked: [(String, String)] = []
    private var told: [String] = []
    private var outlet = Outlet()
    private var http: ArtifactFakeHTTP!
    private var hub: MachineHub!
    /// The host of the daemon of this Mac in the fake.
    private let local = "127.0.0.1"

    override func setUp() async throws {
        saved = PROJECTS_CFG
        var cfg = ProjectsConfig()
        cfg.setLocal("ACME", cfg.local("ACME"))
        PROJECTS_CFG = cfg
        asked = []
        told = []
        outlet = Outlet()
        question = ArtifactMoveConfirm.question
        tell = ArtifactMoveConfirm.tell
        desk = ArtifactMoveConfirm.desk
        ArtifactMoveConfirm.question = { [self] title, info, _, _, yes in asked.append((title, info)) }
        ArtifactMoveConfirm.tell = { [self] title, info, _ in told.append(title + (info.isEmpty ? "" : " " + info)) }
        let d = EventDesk(outlet: outlet)
        d.machine = { "mba" }
        ArtifactMoveConfirm.desk = { d }
        http = ArtifactFakeHTTP()
        hub = MachineHub(local: DaemonClient(base: DaemonClient.loopback, token: nil, http: http), keychain: ArtifactKeys(), http: http, cache: nil)
        hub.config = { MachinesConfig() }
        hub.use([MachineLink(machine: "mba", base: DaemonClient.loopback, token: nil, local: true),
                 MachineLink(machine: "mbp", base: URL(string: "http://mbp:7690")!, token: "t", local: false)])
    }

    override func tearDown() async throws {
        ArtifactMoveConfirm.question = question
        ArtifactMoveConfirm.tell = tell
        ArtifactMoveConfirm.desk = desk
        PROJECTS_CFG = saved
    }

    private func until(_ cond: @autoclosure () -> Bool) async {
        for _ in 0..<200 {
            if cond() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testNoArtifactAsksNothing() async {
        ArtifactMoveConfirm.ask(project: "ACME", title: "Acme", to: nil, in: nil, hub: hub, accounts: [])
        XCTAssertEqual(PROJECTS_CFG.local("ACME").artifacts, nil)
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(asked.isEmpty)
        XCTAssertTrue(http.moves().isEmpty)
        XCTAssertEqual(http.reads().count, 2, "each machine is asked for the rows of the project")
    }

    func testYesMovesOnEachMachineWithRows() async {
        http.rows[local] = [artifactRow("ACME-1-ui", machine: "mba", target: "claude:btd")]
        http.rows["mbp"] = [artifactRow("ACME-2-doc", machine: "mbp", target: "claude:btd"), artifactRow("ACME-3-ui", machine: "mbp", target: "mac")]
        http.moveResult[local] = ArtifactMoveResult(moved: [], kept: [])
        ArtifactMoveConfirm.question = { [self] title, _, _, _, yes in asked.append((title, "")); yes() }
        let accounts = [AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)]
        ArtifactMoveConfirm.ask(project: "ACME", title: "Acme", to: "mac", in: nil, hub: hub, accounts: accounts)
        XCTAssertEqual(PROJECTS_CFG.local("ACME").artifacts, "mac")
        await until(asked.count == 1)
        XCTAssertEqual(asked.map(\.0), ["Move 2 artifacts of acme to This Mac now?"], "the row on mac is not to move")
        await until(told.count == 1)
        let moves = http.moves()
        XCTAssertEqual(moves.count, 2, "the machine with a row to move gets one call")
        for m in moves { XCTAssertEqual(m, ArtifactMove(to: "mac", project: "ACME")) }
        let hosts = http.calls.filter { $0.url.contains("/v1/artifacts/move") }.map { URL(string: $0.url)!.host! }
        XCTAssertEqual(Set(hosts), [local, "mbp"])
        XCTAssertEqual(told, ["Moved 0 artifacts of acme to This Mac."])

        // The event row names the project and the field.
        var row: EventDraft?
        for _ in 0..<200 {
            let rows = await outlet.rows
            row = rows.first { $0.kind == .projectSettingsChanged }
            if row != nil { break }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertEqual(row?.project, "acme")
        XCTAssertEqual(row?.payload?["project"], .string("ACME"))
        XCTAssertEqual(row?.payload?["fields"], .array([.string("artifacts")]))
    }

    func testNoKeepsTheOldCopies() async {
        http.rows[local] = [artifactRow("ACME-1-ui", machine: "mba", target: "mac")]
        let accounts = [AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)]
        ArtifactMoveConfirm.question = { [self] title, _, _, _, _ in asked.append((title, "")) }
        ArtifactMoveConfirm.ask(project: "ACME", title: "Acme", to: "claude:btd", in: nil, hub: hub, accounts: accounts)
        await until(!asked.isEmpty)
        XCTAssertEqual(asked.first?.0, "Move 1 artifact of acme to Claude · BTD now?")
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(http.moves().isEmpty, "No keeps the old copies")
        XCTAssertTrue(told.isEmpty)
        XCTAssertEqual(PROJECTS_CFG.local("ACME").artifacts, "claude:btd", "the setting changed anyway")
    }

    func testKeptCountsAreTold() async {
        http.rows[local] = [artifactRow("ACME-1-ui", machine: "mba", target: "mac"), artifactRow("ACME-2-doc", machine: "mba", target: "mac")]
        let row = artifactRow("ACME-1-ui", machine: "mba", target: "claude:btd")
        let answer = ArtifactAnswer(artifact: row, version: 1, next: ArtifactNext(next: "done"))
        http.moveResult[local] = ArtifactMoveResult(moved: [answer], kept: [answer])
        ArtifactMoveConfirm.question = { [self] title, _, _, _, yes in asked.append((title, "")); yes() }
        let accounts = [AgentAccountDef(id: "claude:btd", label: "BTD", harness: "claude", provider: .anthropic, login: .oauth)]
        ArtifactMoveConfirm.ask(project: "ACME", title: "Acme", to: "claude:btd", in: nil, hub: hub, accounts: accounts)
        await until(told.count == 1)
        XCTAssertEqual(told, ["Moved 1 artifact of acme to Claude · BTD. 1 artifact stays where it is."])
    }
}
