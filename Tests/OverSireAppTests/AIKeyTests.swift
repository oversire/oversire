import XCTest
import OverSireAI
import OverSireCore
import OverSireTestKit
@testable import OverSireApp

/// The app gives its AI key and settings to the daemon (OVERSIRE-1284).
@MainActor
final class AIKeyTests: XCTestCase {
    private var saved: (ai: AIConfig, mode: AppMode)!

    override func setUp() async throws {
        saved = (AI_CFG, MODE)
        AI_CFG = AIConfig()
        AI_CFG.format = .anthropic
        AI_CFG.baseURL = "https://api.example.com"
        MODE = .full
    }

    override func tearDown() async throws { (AI_CFG, MODE) = saved }

    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [MemberCallRequest] = []

        var all: [MemberCallRequest] { lock.withLock { list } }
        func add(_ r: MemberCallRequest) { lock.withLock { list.append(r) } }
    }

    private static let route = DaemonClient.loopback.absoluteString + "/v1/ai/key"
    /// The print of "test-key", as `ai.status` gives it.
    private static let keyPrint = "62af8704"

    /// An app with the key "test-key" on the home Mac. `homePrint`: the print of the key of the daemon.
    private func rig(homePrint: String?) -> (AIHome, RecordedHTTP, Calls) {
        let http = RecordedHTTP(), calls = Calls()
        http.on("PUT", Self.route, 204)
        let ai = AIHome()
        let print = homePrint.map { #","keyPrint":"\#($0)""# } ?? ""
        ai.forward = { req in
            calls.add(req)
            return AppCallResult(id: "a-1", status: .ok, summary: "",
                                 data: try JSONDecoder().decode(JSONValue.self, from: Data(#"{"ready":false,"engines":[]\#(print)}"#.utf8)))
        }
        ai.key = { "test-key" }
        ai.thisHome = { DaemonClient(base: DaemonClient.loopback, token: nil, http: http) }
        return (ai, http, calls)
    }

    private func bodies(_ http: RecordedHTTP) -> [[String: String]] {
        http.requests.compactMap { $0.httpBody.flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } }
    }

    func testTheHomeDaemonGetsTheKeyOnlyWhenItHasAnother() async {
        let plain = ["key": "test-key"]
        let pair = ["key": "test-key", "format": "anthropic", "baseURL": "https://api.example.com"]
        let cases: [(name: String, homePrint: String?, tested: Bool, mode: AppMode, isHome: Bool, want: [[String: String]])] = [
            ("no key on the daemon, no passed Test", nil, false, .full, true, [plain]),
            ("an old key", "00000000", false, .full, true, [plain]),
            ("a passed Test sends the pair", nil, true, .full, true, [pair]),
            ("the same key", Self.keyPrint, true, .full, true, []),
            ("a client", nil, true, .client, true, []),
            ("another Mac is the home", nil, true, .full, false, []),
        ]
        for c in cases {
            MODE = c.mode
            AI_CFG.verified = c.tested ? AI_CFG.fingerprint(key: "test-key") : ""
            let (ai, http, _) = rig(homePrint: c.homePrint)
            if !c.isHome { ai.thisHome = { nil } }
            await ai.sendKey()
            XCTAssertEqual(bodies(http), c.want, c.name)
        }
    }

    func testASaveSendsTheSectionAndTheKey() async {
        let (ai, http, calls) = rig(homePrint: nil)
        let why = await ai.send(["model": .string("m")])
        XCTAssertNil(why)
        XCTAssertEqual(calls.all.first, MemberCallRequest(action: "settings.set",
                                                          args: .object(["section": .string("engine"), "values": .object(["model": .string("m")])])))
        XCTAssertEqual(bodies(http), [["key": "test-key"]])
    }

    func testARemovedKeyLeavesTheDaemon() async {
        let (ai, http, _) = rig(homePrint: Self.keyPrint)
        await ai.removeKey()
        XCTAssertEqual(bodies(http), [["key": ""]])
    }
}
