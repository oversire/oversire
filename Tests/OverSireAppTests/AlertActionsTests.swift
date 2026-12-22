import OverSireAssistant
import OverSireCore
import XCTest
@testable import OverSireApp

final class AlertActionsTests: XCTestCase {
    private actor Outlet: EventOutlet {
        func append(_ drafts: [EventDraft]) async {}
        func link(_ l: [ItemLink]) async {}
    }

    @MainActor private func actions(_ api: FakeAlertsAPI) -> AlertActions {
        let desk = EventDesk(outlet: Outlet())
        desk.machine = { "mba" }
        let alerts = CloudAlerts(api: { api }, home: { nil }, desk: { desk }, now: { CloudAlertsTests.t0 })
        return AlertActions(link: ActionLink(TestAppData()), alerts: { alerts })
    }

    private func spec(_ a: AlertActions, _ id: String) -> ActionSpec { a.specs.first { $0.id == id }! }

    func testShowGivesTheState() async {
        let a = await actions(FakeAlertsAPI(.success(CloudAlertsTests.state())))
        let r = await spec(a, "alerts.show").perform(ActionArgs())
        guard case .ok(let summary, let data?, _) = r else { return XCTFail("\(r)") }
        XCTAssertTrue(summary.hasPrefix("Cloud alerts on: "), summary)
        XCTAssertEqual(data["access"], .string("ok"))
        XCTAssertEqual(data["settings"]?["delayMin"], .int(10))
        XCTAssertEqual(data["statusLine"]?.string?.hasPrefix("Sends through OverSire cloud · Pro plan"), true)

        let none = await actions(FakeAlertsAPI(.failure(.notConfigured)))
        let r2 = await spec(none, "alerts.show").perform(ActionArgs())
        XCTAssertEqual(r2, .notAllowed(CloudAlerts.noCloudText))
    }

    func testChannelAddTakesTheURLFromTheArgs() async {
        let api = FakeAlertsAPI(.success(CloudAlertsTests.state()))
        let a = await actions(api)
        let url = "https://discord.com/api/webhooks/7/abc"
        let r = await spec(a, "alerts.channelAdd").perform(ActionArgs(.object(["kind": .string("discord"), "name": .string("#ops"), "url": .string(url)]), caller: .cli(agent: nil)))
        XCTAssertEqual(r.summary, "Channel #ops added.")
        XCTAssertEqual(api.adds, [AlertChannelAdd(kind: "discord", name: "#ops", url: url)])
        let missing = await spec(a, "alerts.channelAdd").perform(ActionArgs(.object(["kind": .string("discord"), "name": .string("#ops")])))
        XCTAssertEqual(missing, .notAllowed("Give the webhook URL."))
    }

    func testSetChecksTheArgs() async {
        let api = FakeAlertsAPI(.success(CloudAlertsTests.state()))
        let a = await actions(api)
        let bad = await spec(a, "alerts.set").perform(ActionArgs(.object(["delayMin": .int(0)])))
        XCTAssertEqual(bad, .notAllowed("Give a delay of 1 to 1440 minutes."))
        let unknown = await spec(a, "alerts.set").perform(ActionArgs(.object(["requests": .array([.string("reply")])])))
        XCTAssertEqual(unknown.summary, "Unknown request reply. Use permission, question, plan, turnQuestion or verifyQueue.")
        let ok = await spec(a, "alerts.set").perform(ActionArgs(.object(["delayMin": .int(30), "requests": .array([.string("plan"), .string("verifyQueue")])])))
        XCTAssertEqual(ok.summary, "Cloud alerts saved: on, after 30 min.")
        XCTAssertEqual(api.patches, [AlertSettingsPatch(delayMin: 30, requests: [.plan, .verifyQueue])])
    }

    func testAnAgentCannotAddAChannel() async {
        let api = FakeAlertsAPI(.success(CloudAlertsTests.state()))
        let a = await actions(api)
        let calls = AppCalls(catalog: ActionList(a.specs)) { _ in }
        let args: JSONValue = .object(["kind": .string("discord"), "name": .string("#ops"), "url": .string("https://discord.com/api/webhooks/7/abc")])
        let r = await calls.run(AppCall(id: "c1", action: "alerts.channelAdd", args: args, agent: "claude s1"))
        XCTAssertEqual(r.status, .notAllowed)
        XCTAssertTrue(api.adds.isEmpty)
        let show = await calls.run(AppCall(id: "c2", action: "alerts.show", agent: "claude s1"))
        XCTAssertEqual(show.status, .ok)
    }
}
