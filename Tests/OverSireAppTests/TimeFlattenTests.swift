import OverSireCore
import XCTest
@testable import OverSireApp

/// The cases of `cli/agenttime/agenttime_test.go`: the app copies the flatten rule.
final class TimeFlattenTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private typealias F = TimeFigures

    private func span(_ id: String, _ kind: AgentSpanKind, _ from: TimeInterval, _ to: TimeInterval, parent: String? = nil) -> AgentSpan {
        AgentSpan(id: id, start: t0.addingTimeInterval(from), end: t0.addingTimeInterval(to), machine: "mini", harness: "claude", session: "s1",
                  kind: kind, source: "transcript", parent: parent)
    }

    func testFlattenChildWins() {
        let bash = span("claude:bash", .machine, 0, 10)
        let ci = span("cmd:ci", .remote, 2, 8, parent: bash.id)
        let segs = F.flatten([ci, bash])
        XCTAssertEqual(F.split(segs), AgentTimeSplit(machine: 4000, remote: 6000))
        XCTAssertEqual(segs.map(\.span), [bash.id, ci.id, bash.id])
        // A child of a lower rank still wins inside its parent.
        let model = span("claude:m", .model, 2, 8, parent: "claude:you")
        let you = span("claude:you", .you, 0, 10)
        XCTAssertEqual(F.split(F.flatten([you, model])), AgentTimeSplit(model: 6000, you: 4000))
    }

    func testFlattenPrecedence() {
        XCTAssertEqual(F.split(F.flatten([span("claude:m", .model, 0, 6), span("claude:r", .tool, 4, 10)])), AgentTimeSplit(model: 4000, tool: 6000))
        XCTAssertEqual(F.split(F.flatten([span("claude:bash", .machine, 0, 10), span("hook:perm", .you, 1, 3)])), AgentTimeSplit(machine: 8000, you: 2000))
        let segs = F.flatten([span("x:a", .machine, 0, 1), span("x:b", .remote, 0, 1)])
        XCTAssertEqual(segs.map(\.kind), [.remote], "the same interval: the rank decides")
    }

    func testFlattenSkipsSubagentWaits() {
        var wait = span("claude:task", .subagent, 0, 60)
        wait.waitsOn = "a1"
        let spans = [wait, span("claude:odd", "nap", 0, 60), span("claude:r", .tool, 10, 11)]
        XCTAssertEqual(F.split(F.flatten(spans)), AgentTimeSplit(tool: 1000))
        XCTAssertTrue(F.flatten([]).isEmpty)
    }

    /// The lanes of the agent-span fixtures give the agents[].time of agent-time-page/item.json.
    func testFlattenGivesTheFixtureLanes() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Contract/fixtures")
        let page: AgentTimePage = try DaemonClient.decode(Data(contentsOf: root.appendingPathComponent("agent-time-page/item.json")))
        let files = try FileManager.default.contentsOfDirectory(at: root.appendingPathComponent("agent-span"), includingPropertiesForKeys: nil)
        let spans: [AgentSpan] = try files.map { try DaemonClient.decode(Data(contentsOf: $0)) }.filter { $0.item == page.key }
        let lanes = F.lanes(page, spans: spans)
        XCTAssertEqual(lanes.count, page.agents.count)
        for (l, a) in zip(lanes, page.agents) { XCTAssertEqual(l.time, a.time, l.title) }
        XCTAssertEqual(lanes.map(\.title), ["Main session", "Work"])
        XCTAssertEqual(lanes[0].waits.first?.text, "waits on Work")
    }
}
