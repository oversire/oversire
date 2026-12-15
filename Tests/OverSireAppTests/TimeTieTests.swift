import OverSireCore
import OverSireTestKit
import XCTest
@testable import OverSireApp

@MainActor
final class TimeTieTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000.123)

    private func page() -> AgentTimePage {
        let small = AgentTimeSplit(model: 1000), big = AgentTimeSplit(model: 9000, machine: 1000)
        return AgentTimePage(key: "EPIC-1", total: AgentTimeSplit(), activeMs: 0, idleMs: 0, openMs: 0, agents: [
            .init(session: "s1", item: "K-1", phase: .work, time: big, first: t0, last: t0.addingTimeInterval(60), spans: 3),
            .init(session: "s2", phase: .plan, time: small, first: t0, last: t0.addingTimeInterval(30), spans: 2),
            .init(session: "s2", subagent: "a1", item: "", phase: .plan, time: big, first: t0.addingTimeInterval(5), last: t0.addingTimeInterval(20), spans: 4),
            .init(session: "s3", phase: .plan, time: AgentTimeSplit(), first: t0, last: t0, spans: 1),
        ])
    }

    func testAgentsAreTheNotTiedAgents() {
        let a = TimeTie.agents(page())
        XCTAssertEqual(a.map(\.session), ["s2", "s2"], "a tied agent and an agent with no time are out")
        XCTAssertEqual(a.map(\.agent), ["a1", "main"], "the largest time first")
        XCTAssertEqual(a.map(\.activeMs), [10000, 1000])
        XCTAssertEqual(a.last?.title, "Main session 2", "the title of the lane in the view")
    }

    func testRequestsUseTheAgentWindow() {
        let r = TimeTie.requests(TimeTie.agents(page()), item: "eng-7")
        XCTAssertEqual(r, [
            AgentSpanTieRequest(item: "ENG-7", session: "s2", agent: "a1", since: t0.addingTimeInterval(5), until: t0.addingTimeInterval(20)),
            AgentSpanTieRequest(item: "ENG-7", session: "s2", agent: "main", since: t0, until: t0.addingTimeInterval(30)),
        ])
    }

    func testChoicesStartWithTheEpic() {
        let c = TimeTie.choices(epicKey: "EPIC-1", members: [("ENG-7", "Seven"), ("eng-7", "Again"), ("ENG-8", "Eight")])
        XCTAssertEqual(c.map(\.key), ["EPIC-1", "ENG-7", "ENG-8"])
        XCTAssertEqual(c.first?.title, EpicTime.epicTitle)
        XCTAssertEqual(TimeTie.choices(epicKey: nil, members: [("ENG-7", "Seven")]).map(\.key), ["ENG-7"])
        XCTAssertEqual(TimeTie.key("  eng-8  Eight"), "ENG-8")
    }

    func testSheetTiesTheCheckedAgents() async {
        var sent: [AgentSpanTieRequest] = []
        var done = false
        let sheet = TimeTieSheet(agents: TimeTie.agents(page()), choices: TimeTie.choices(epicKey: "EPIC-1", members: []), tie: { r in
            sent = r
            return r.map { AgentSpanTieResult(item: $0.item, session: $0.session, spans: 1, usage: 0) }
        }, done: { _ in done = true })
        _ = sheet.view
        XCTAssertEqual(sheet.key, "EPIC-1", "the epic itself is the first choice")
        XCTAssertTrue(sheet.tieButton.isEnabled)
        sheet.boxes[1].state = .off
        sheet.confirm()
        let tied = await Wait.until { done }
        XCTAssertTrue(tied)
        XCTAssertEqual(sent.map(\.agent), ["a1"])
        XCTAssertEqual(sent.first?.item, "EPIC-1")
    }

    func testSheetShowsTheDaemonText() async {
        let sheet = TimeTieSheet(agents: TimeTie.agents(page()), choices: [], tie: { _ in
            throw ProviderError.vendor(code: "400", message: "bad tie: since is not before until")
        }, done: { _ in XCTFail("no done after an error") })
        _ = sheet.view
        XCTAssertFalse(sheet.tieButton.isEnabled, "no item key")
        sheet.item.stringValue = "ENG-7"
        sheet.confirm()
        let back = await Wait.until { sheet.tieButton.isEnabled }
        XCTAssertTrue(back)
        XCTAssertEqual(TimeTie.why(ProviderError.notFound), "The home daemon does not tie agent time yet. Update oversire on home.")
    }
}
