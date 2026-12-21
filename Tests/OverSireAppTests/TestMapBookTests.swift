import XCTest
import OverSireCore
import OverSireSync
import OverSireTestKit
@testable import OverSireApp
import OverSireAI

final class TestMapBookTests: XCTestCase {
    private let base = "http://127.0.0.1:7690"
    private let at = Date(timeIntervalSince1970: 1_800_000_000)

    private func info(_ features: [String]) -> String {
        #"{"machine":"mini","version":"0.9.0","contract":2,"roles":["serve"],"runtimes":[],"harnesses":[],"features":"# +
            "[" + features.map { "\"\($0)\"" }.joined(separator: ",") + #"],"listen":{"loopback":"127.0.0.1:7690"}}"#
    }

    private func map(_ repo: String, revision: Int, pending: Bool = false) -> String {
        let m = TestMap(repo: repo, revision: revision, state: .active, suites: [TestMapSuite(id: "go:.", kind: .go, root: ".")],
                        pending: pending ? TestMapProposal(mode: .draft, base: revision, suites: [], at: at) : nil, updatedAt: at)
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        return String(decoding: try! enc.encode(m), as: UTF8.self)
    }

    private func book(_ http: RecordedHTTP) -> TestMapBook {
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        return TestMapBook(home: { c }, local: { c }, ai: { nil }, now: { [at] in at })
    }

    private func load(_ b: TestMapBook, _ repos: [String], force: Bool = false) {
        let e = expectation(description: "load")
        b.load(repos, force: force) { e.fulfill() }
        wait(for: [e], timeout: 2)
    }

    private func call<T>(_ start: (@escaping (Result<T, TestMapBook.Failure>) -> Void) -> Void) -> Result<T, TestMapBook.Failure> {
        let e = expectation(description: "call")
        var out: Result<T, TestMapBook.Failure>?
        start { out = $0; e.fulfill() }
        wait(for: [e], timeout: 2)
        return out!
    }

    private func ready(_ http: RecordedHTTP) {
        http.on("GET", base + "/v1/whoami", 200, info(["verify", "test-maps"]))
        http.on("GET", base + "/v1/test-maps?repo=oversire/cli", 200, #"{"maps":["# + map("oversire/cli", revision: 3, pending: true) + "]}")
        http.on("GET", base + "/v1/verify/settings?repo=oversire/cli", 200, #"{"repo":"oversire/cli","pushCheck":"block","jobs":[]}"#)
        http.on("GET", base + "/v1/ci/workflows?repo=oversire/cli", 404, "")
    }

    func testLoadReadsTheMapAndTheSettings() {
        let http = RecordedHTTP()
        ready(http)
        let b = book(http)
        load(b, ["oversire/cli"])
        XCTAssertEqual(b.state, .ready("mini"))
        XCTAssertEqual(b.view("oversire/cli")?.map.revision, 3)
        XCTAssertEqual(b.settings["oversire/cli"]?.pushCheck, .block)
        XCTAssertTrue(b.homeFeatures.contains(DaemonInfo.verify))
        // A second load of the same repo asks nothing.
        let sent = http.requests.count
        load(b, ["oversire/cli"])
        XCTAssertEqual(http.requests.count, sent)
    }

    func testAnOrgReadsTheMapsWithItsPrefix() {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/whoami", 200, info(["test-maps"]))
        http.on("GET", base + "/v1/test-maps?prefix=oversire/", 200,
                #"{"maps":["# + map("oversire/cli", revision: 1) + "," + map("oversire/oversire", revision: 2) + "]}")
        let b = book(http)
        load(b, ["oversire"])
        XCTAssertEqual(b.known, ["oversire/cli", "oversire/oversire"])
    }

    func testAHomeWithNoFeatureNeedsAnUpdate() {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/whoami", 200, info(["verify"]))
        let b = book(http)
        load(b, ["oversire/cli"])
        XCTAssertEqual(b.state, .old("mini"))
        XCTAssertNil(b.view("oversire/cli"))
        // The page builds again at once: it does not ask the old home again.
        let sent = http.requests.count
        load(b, ["oversire/cli"])
        XCTAssertEqual(http.requests.count, sent)
    }

    func testNoHomeAndAnOfflineHome() {
        let none = TestMapBook(home: { nil }, local: { nil }, ai: { nil })
        load(none, ["a/b"])
        XCTAssertEqual(none.state, .none)
        let http = RecordedHTTP()
        let b = book(http)
        load(b, ["a/b"])
        XCTAssertEqual(b.state, .offline)
    }

    func testAStaleSaveGivesStale() {
        let http = RecordedHTTP()
        ready(http)
        http.on("PUT", base + "/v1/test-maps?repo=oversire/cli", 409, #"{"error":"The map is at revision 4."}"#)
        let b = book(http)
        load(b, ["oversire/cli"])
        let r: Result<TestMap, TestMapBook.Failure> = call { b.save("oversire/cli", base: 3, state: .active, suites: [], project: "OVERSIRE", done: $0) }
        XCTAssertEqual(r.failure, .stale("mini"))
        XCTAssertEqual(r.failure?.localizedDescription, "The map changed on mini. Reload to see it.")
    }

    func testApproveAndRejectKeepTheNewMap() {
        let http = RecordedHTTP()
        ready(http)
        http.on("POST", base + "/v1/test-maps/decide?repo=oversire/cli", 200, map("oversire/cli", revision: 4))
        let b = book(http)
        load(b, ["oversire/cli"])
        XCTAssertNotNil(b.view("oversire/cli")?.map.pending)
        let changed = expectation(forNotification: TestMapBook.changed, object: b)
        let r: Result<TestMap, TestMapBook.Failure> = call { b.decide("oversire/cli", base: 3, approve: true, project: "OVERSIRE", done: $0) }
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(try r.get().revision, 4)
        XCTAssertEqual(b.view("oversire/cli")?.map.revision, 4)
        XCTAssertNil(b.view("oversire/cli")?.map.pending)

        http.on("POST", base + "/v1/test-maps/decide?repo=oversire/cli", 404, "")
        let rejected: Result<TestMap, TestMapBook.Failure> = call { b.decide("oversire/cli", base: 4, approve: false, project: "OVERSIRE", done: $0) }
        XCTAssertEqual(rejected.failure, .daemon("Not found"))
        let body = try? JSONSerialization.jsonObject(with: http.requests.last?.httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(body?["approve"] as? Bool, false)
    }

    func testRefreshWithNoCheckoutKeepsTheText() {
        let http = RecordedHTTP()
        http.on("POST", base + "/v1/test-maps/refresh?repo=fritz/site", 404, #"{"error":"There is no checkout of fritz/site on mbp."}"#)
        let b = book(http)
        let r: Result<TestMap, TestMapBook.Failure> = call { b.refresh("fritz/site", done: $0) }
        XCTAssertEqual(r.failure, .noCheckout("There is no checkout of fritz/site on mbp."))
    }

    func testAskAISendsTheProposalHome() throws {
        let http = RecordedHTTP()
        ready(http)
        http.on("GET", base + "/v1/test-maps/outline?repo=oversire/cli", 200,
                #"{"repo":"oversire/cli","paths":["go.mod","wire/a.go"],"dirs":[],"manifests":["go.mod"]}"#)
        http.on("POST", base + "/v1/test-maps/proposal?repo=oversire/cli", 200, map("oversire/cli", revision: 3, pending: true))
        let engine = FakeAIEngine()
        engine.on(.testMap, .success(#"{"suites":[{"kind":"go","root":".","rules":[{"glob":"docs/**","target":"none"}]}],"notes":["Docs."]}"#))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let b = TestMapBook(home: { c }, local: { c }, ai: { AIClient(cfg: AIConfig(), router: AIRouter(engines: [engine])) }, now: { [at] in at })
        load(b, ["oversire/cli"])
        let r: Result<TestMap, TestMapBook.Failure> = call { b.askAI("oversire/cli", mode: .check, project: "OVERSIRE", done: $0) }
        XCTAssertNotNil(try r.get().pending)
        XCTAssertEqual(engine.tasks.first?.input.context["mode"], "check")
        let sent = try XCTUnwrap(http.requests.last?.httpBody)
        let p = try DaemonClient.decoder.decode(TestMapProposal.self, from: sent)
        XCTAssertEqual(p.base, 3)
        XCTAssertEqual(p.engine, "fake")
        XCTAssertEqual(p.suites.first?.rules?.first?.source, .ai)
    }

    func testAskAIWithABadReplyGivesTheAIError() {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/test-maps/outline?repo=a/b", 200, #"{"repo":"a/b","paths":[],"dirs":[],"manifests":[]}"#)
        let engine = FakeAIEngine()
        engine.on(.testMap, .success("no json"))
        let c = DaemonClient(base: DaemonClient.loopback, token: nil, http: http)
        let b = TestMapBook(home: { c }, local: { c }, ai: { AIClient(cfg: AIConfig(), router: AIRouter(engines: [engine])) })
        let r: Result<TestMap, TestMapBook.Failure> = call { b.askAI("a/b", mode: .draft, project: "P", done: $0) }
        guard case .ai(.badReply)? = r.failure else { return XCTFail("\(r)") }
    }

    func testReposExpandAnOrg() {
        var s = ProjectLocalSettings()
        s.github = ["oversire", "fritz/site", " ", "oversire/cli"]
        let known = ["oversire/oversire", "oversire/cli", "other/x"]
        XCTAssertEqual(TestMapBook.repos(of: s, known: known), ["oversire/cli", "oversire/oversire", "fritz/site"])
    }

    func testTheFrameParsesAndReloadsANewerMap() {
        guard case .testMap(let f)? = DaemonFrame.parse(#"{"type":"testMap","repo":"oversire/cli","revision":5}"#) else { return XCTFail("no frame") }
        XCTAssertEqual(f.revision, 5)
        let http = RecordedHTTP()
        ready(http)
        let b = book(http)
        load(b, ["oversire/cli"])
        http.on("GET", base + "/v1/test-maps?repo=oversire/cli", 200, #"{"maps":["# + map("oversire/cli", revision: 5) + "]}")
        let changed = expectation(forNotification: TestMapBook.changed, object: b)
        b.received(f)
        wait(for: [changed], timeout: 1)
        XCTAssertEqual(b.view("oversire/cli")?.map.revision, 5)
    }

    private func find<T: NSView>(_ v: NSView, _ match: (T) -> Bool = { _ in true }) -> T? {
        if let t = v as? T, match(t) { return t }
        for s in v.subviews { if let f: T = find(s, match) { return f } }
        return nil
    }

    /// Before push and the CI boxes turn on only when home has the feature verify-attest.
    func testTheVerifyCardNeedsTheAttestFeature() throws {
        for attest in [false, true] {
            let http = RecordedHTTP()
            http.on("GET", base + "/v1/whoami", 200, info(["verify", "test-maps"] + (attest ? [TestMapsView.attestFeature] : [])))
            http.on("GET", base + "/v1/test-maps?repo=oversire/cli", 200, #"{"maps":[]}"#)
            http.on("GET", base + "/v1/verify/settings?repo=oversire/cli", 200,
                    #"{"repo":"oversire/cli","pushCheck":"warn","jobs":[{"workflow":"CI","job":"*","commands":[]}]}"#)
            http.on("GET", base + "/v1/ci/workflows?repo=oversire/cli", 404, "")
            let b = book(http)
            load(b, ["oversire/cli"])
            let v = TestMapsView(book: b, project: "OVERSIRE", repos: ["oversire/cli"], reload: {})
            let body = NSStackView()
            v.build(body)
            let push: Segmented? = find(body) { $0.accessibilityLabel() == "Before push" }
            let box: CheckBox? = find(body) { $0.title == "oversire/cli · CI" }
            XCTAssertEqual(push?.isEnabled, attest)
            XCTAssertEqual(box?.isEnabled, attest)
            XCTAssertEqual(box?.isOn, true)
            guard attest, let box else { continue }
            box.onFlip?(true)
            let deadline = Date().addingTimeInterval(1)
            while !http.requests.contains(where: { $0.httpMethod == "PUT" }) && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            let put = try XCTUnwrap(http.requests.first { $0.httpMethod == "PUT" })
            let sent = try JSONDecoder().decode(VerifyRepoSettings.self, from: try XCTUnwrap(put.httpBody))
            XCTAssertEqual(sent.jobs, [VerifyJobCover(workflow: "CI", job: "*", commands: [])])
        }
    }

    /// A save from the Tests page sends the whole settings: the pins and the systems of the repo stay.
    func testTheVerifyCardKeepsThePins() throws {
        let http = RecordedHTTP()
        http.on("GET", base + "/v1/whoami", 200, info(["verify", "test-maps", TestMapsView.attestFeature]))
        http.on("GET", base + "/v1/test-maps?repo=oversire/cli", 200, #"{"maps":[]}"#)
        http.on("GET", base + "/v1/verify/settings?repo=oversire/cli", 200,
                #"{"repo":"oversire/cli","pushCheck":"warn","jobs":[{"workflow":"CI","job":"*","commands":[]}],"pins":["golangci-lint@2.14.0","npm:@biomejs/biome@1.9.4"],"os":["linux","mac"]}"#)
        http.on("GET", base + "/v1/ci/workflows?repo=oversire/cli", 404, "")
        let b = book(http)
        load(b, ["oversire/cli"])
        XCTAssertEqual(b.settings["oversire/cli"]?.pins, ["golangci-lint@2.14.0", "npm:@biomejs/biome@1.9.4"])
        let v = TestMapsView(book: b, project: "OVERSIRE", repos: ["oversire/cli"], reload: {})
        let body = NSStackView()
        v.build(body)
        let box: CheckBox = try XCTUnwrap(find(body) { $0.title == "oversire/cli · CI" })
        box.onFlip?(false)
        let deadline = Date().addingTimeInterval(1)
        while !http.requests.contains(where: { $0.httpMethod == "PUT" }) && Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        }
        let put = try XCTUnwrap(http.requests.first { $0.httpMethod == "PUT" })
        let sent = try JSONDecoder().decode(VerifyRepoSettings.self, from: try XCTUnwrap(put.httpBody))
        XCTAssertEqual(sent.pins, ["golangci-lint@2.14.0", "npm:@biomejs/biome@1.9.4"])
        XCTAssertEqual(sent.os, ["linux", "mac"])
    }

    func testDiffCountsTheChanges() {
        let old = [TestMapSuite(id: "ai:.", kind: .ai, root: ".", units: [TestMapUnit(name: "api", globs: ["api/**"])],
                                rules: [TestMapRule(glob: "docs/**", target: .none)])]
        var new = old
        new[0].units = [TestMapUnit(name: "api", globs: ["api/**", "shared/**"]), TestMapUnit(name: "web", globs: ["web/**"])]
        new[0].rules = [TestMapRule(glob: "scripts/**", target: .none), TestMapRule(glob: "Makefile", target: .all)]
        let d = TestMapDiff(from: old, to: new)
        XCTAssertEqual(d.summary, "+2 rules, −1 rule, +1 unit, 1 unit changed")
        XCTAssertEqual(d.lines.map(\.sign), ["−", "+", "+", "+", "+", "−"])
        XCTAssertEqual(TestMapsView.problem(new), nil)
        new[0].rules?.append(TestMapRule(glob: "x/**", target: .units, units: []))
        XCTAssertEqual(TestMapsView.problem(new), "The rule x/** needs at least one unit.")
    }
}

private extension Result {
    var failure: Failure? { if case .failure(let f) = self { return f }; return nil }
}
