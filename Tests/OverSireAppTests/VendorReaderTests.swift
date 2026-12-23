@testable import OverSireCore
import OverSireSync
import XCTest
@testable import OverSireApp

@MainActor
final class VendorReaderTests: XCTestCase {
    /// The daemon of this Mac: the vendor data routes.
    final class Daemon: HTTPTransport, @unchecked Sendable {
        /// The status of the next refresh calls. 0: no answer. An empty list: a good answer.
        var statuses: [Int] = []
        var ready = true
        var sent: [VendorRefresh] = []
        var hold = false
        private var held: [CheckedContinuation<Void, Never>] = []

        func release() {
            let waiting = held
            held = []
            waiting.forEach { $0.resume() }
        }

        @MainActor private func answer(_ r: URLRequest) async throws -> (Int, Data) {
            if r.url!.path == "/v1/vendor-data" {
                return (200, try JSONEncoder().encode(VendorDataState(ready: ready, polling: false, reader: .app, missing: [], accounts: [])))
            }
            sent.append(try JSONDecoder().decode(VendorRefresh.self, from: r.httpBody ?? Data()))
            if hold { await withCheckedContinuation { held.append($0) } }
            let status = statuses.isEmpty ? 200 : statuses.removeFirst()
            if status == 0 { throw ProviderError.transport("refused") }
            return (status, try JSONEncoder().encode(VendorRefreshAnswer(done: true)))
        }

        func send(_ r: URLRequest) async throws -> (Data, HTTPURLResponse) {
            let (status, data) = try await answer(r)
            return (data, HTTPURLResponse(url: r.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    @MainActor final class Rig {
        let daemon = Daemon()
        let timers = ManualTimers()
        let suite = "oversire-vendor-reader-\(UUID().uuidString)"
        lazy var choice = UserDefaults(suiteName: suite)!
        var isHome = true
        var accepted = true
        var pulls = 0
        var changes: [VendorReader.Reader] = []

        func reader(kept: Bool = false) -> VendorReader {
            if kept { choice.set(true, forKey: VendorReader.choiceKey) }
            let client = DaemonClient(base: URL(string: "http://127.0.0.1:7690")!, token: nil, http: daemon)
            let r = VendorReader(client: { client }, choice: choice, isHome: { self.isHome },
                                 pull: { await MainActor.run { self.pulls += 1 }; return true }, accepted: { self.accepted })
            let timers = timers
            r.pause = { d in await withCheckedContinuation { c in timers.after(Double(d.components.seconds), false) { c.resume() } } }
            r.onChange = { self.changes.append($0) }
            return r
        }
    }

    private let both = [DaemonInfo.vendorAccounts, DaemonInfo.vendorData]
    private var rigs: [Rig] = []

    private func rig() -> Rig {
        let r = Rig()
        rigs.append(r)
        return r
    }

    override func tearDown() async throws {
        for r in rigs { r.choice.removePersistentDomain(forName: r.suite) }
        rigs = []
    }

    func testTakeOver() async {
        struct Row {
            var name: String
            var features: [String]
            var accepted = true
            var ready = true
            var isHome = true
            var takes: Bool
        }
        let rows = [
            Row(name: "ready daemon", features: both, takes: true),
            Row(name: "old daemon", features: [DaemonInfo.vendorAccounts], takes: false),
            Row(name: "not ready", features: both, ready: false, takes: false),
            Row(name: "no accepted list", features: both, accepted: false, takes: false),
            Row(name: "not the home", features: both, isHome: false, takes: false),
        ]
        for row in rows {
            let rig = rig()
            rig.accepted = row.accepted
            rig.daemon.ready = row.ready
            rig.isHome = row.isHome
            let r = rig.reader()
            r.featuresChanged(row.features)
            await flush()
            XCTAssertEqual(r.reader, row.takes ? .daemon : .app, row.name)
            XCTAssertEqual(r.keepsChoice, row.takes, row.name)
        }
    }

    func testAsksAgainUntilReady() async {
        let rig = rig()
        rig.daemon.ready = false
        let r = rig.reader()
        r.featuresChanged(both)
        await flush()
        rig.daemon.ready = true
        rig.timers.fire(through: 30)
        await until { r.reader == .daemon }
    }

    func testAcceptedListTakesOverAtOnce() async {
        let rig = rig()
        rig.accepted = false
        let r = rig.reader()
        r.featuresChanged(both)
        await flush()
        rig.accepted = true
        r.accountsAccepted()
        await until { r.reader == .daemon }
    }

    func testStart() async {
        let fresh = rig().reader()
        fresh.start()
        XCTAssertEqual(fresh.reader, .app)

        let rig = rig()
        rig.daemon.ready = false
        rig.accepted = false
        let client: DaemonClient? = nil
        let r = VendorReader(client: { client }, choice: { rig.choice.set(true, forKey: VendorReader.choiceKey); return rig.choice }(),
                             isHome: { true }, pull: { true }, accepted: { false })
        let timers = rig.timers
        r.pause = { d in await withCheckedContinuation { c in timers.after(Double(d.components.seconds), false) { c.resume() } } }
        XCTAssertEqual(r.reader, .daemon)
        r.start()
        await flush()
        rig.timers.fire(through: 60)
        await until { r.reader == .app }
        XCTAssertTrue(r.keepsChoice)
        r.featuresChanged(both)
        XCTAssertEqual(r.reader, .daemon, "no other check")
    }

    func testKeptChoiceEnds() async {
        struct Row {
            var name: String
            var features: [String]
            var isHome = true
        }
        // The first row is a roll back of the daemon: a later connect has no vendor-data.
        for row in [Row(name: "old daemon", features: [DaemonInfo.vendorAccounts]), Row(name: "home moved", features: both, isHome: false)] {
            let rig = rig()
            let r = rig.reader(kept: true)
            r.featuresChanged(both)
            XCTAssertEqual(r.reader, .daemon, row.name)
            rig.isHome = row.isHome
            r.featuresChanged(row.features)
            XCTAssertEqual(r.reader, .app, row.name)
            XCTAssertFalse(r.keepsChoice, row.name)
        }
    }

    func testReadPullsAfterTheAnswerAndAHintDoesNot() async {
        let rig = rig()
        let r = rig.reader(kept: true)
        _ = await r.read(VendorRefresh(repos: ["o/r"], hint: true))
        XCTAssertEqual(rig.pulls, 0)
        let a = await r.read(VendorRefresh(repos: ["o/r"], wait: 20))
        XCTAssertTrue(a.done)
        XCTAssertEqual(rig.pulls, 1)
    }

    func testRefusedReadGoesAgainWithItsMarks() async {
        let mark = VendorMark(kind: .item, id: "i1", actor: EventActor(type: .system, name: "t"))
        for status in [409, 0] {
            let rig = rig()
            rig.daemon.statuses = [status, status]
            let r = rig.reader(kept: true)
            let read = Task { await r.read(VendorRefresh(repos: ["o/r"], wait: 600, marks: [mark])) }
            await until { rig.timers.pending == 2 }
            rig.timers.fire(through: 2)
            await until { rig.daemon.sent.count == 2 && rig.timers.pending == 2 }
            rig.timers.fire(through: 2)
            let a = await read.value
            XCTAssertEqual(a, VendorRefreshAnswer(done: true), "\(status)")
            XCTAssertEqual(rig.daemon.sent.map(\.marks), [[mark], [mark], [mark]], "\(status)")
        }
    }

    func testWaitEndsAndTheTriesGoOn() async {
        for (status, failed) in [(409, []), (0, [VendorFailure(place: "o/r", error: "refused")])] {
            let rig = rig()
            rig.daemon.statuses = [status]
            let r = rig.reader(kept: true)
            let read = Task { await r.read(VendorRefresh(repos: ["o/r"], wait: 1)) }
            await until { rig.timers.pending == 2 }
            rig.timers.fire(through: 1)
            let a = await read.value
            XCTAssertEqual(a, VendorRefreshAnswer(done: false, failed: failed), "\(status)")
            rig.timers.fire(through: 2)
            await until { rig.daemon.sent.count == 2 }
        }
    }

    func testRequestsJoinAndAChangeToTheAppEndsTheTries() async {
        let rig = rig()
        rig.daemon.statuses = [409, 409]
        let r = rig.reader(kept: true)
        let first = Task { await r.read(VendorRefresh(repos: ["o/a"], wait: 600)) }
        await until { rig.timers.pending == 2 }
        let second = Task { await r.read(VendorRefresh(repos: ["o/b"], wait: 600)) }
        await until { rig.timers.pending == 3 }
        rig.daemon.statuses = [409]
        rig.timers.fire(through: 2)
        await until { rig.daemon.sent.count == 3 }
        XCTAssertEqual(rig.daemon.sent.last?.repos, ["o/a", "o/b"])
        r.featuresChanged([])
        let (a, b) = (await first.value, await second.value)
        XCTAssertFalse(a.done || b.done)
    }

    func testSettleWaitsForAReadOfTheSameTurn() async {
        let rig = rig()
        rig.daemon.hold = true
        let r = rig.reader(kept: true)
        var settled = 0
        Task { _ = await r.read(VendorRefresh(repos: ["o/r"])) }
        Task { await r.settle(limit: .seconds(15)); settled += 1 }
        await until { rig.daemon.sent.count == 1 }
        await flush()
        XCTAssertEqual(settled, 0)
        rig.daemon.release()
        await until { settled == 1 }

        Task { _ = await r.read(VendorRefresh(repos: ["o/r"])) }
        Task { await r.settle(limit: .seconds(15)); settled += 1 }
        await until { rig.daemon.sent.count == 2 }
        await flush()
        rig.timers.fire(through: 15)
        await until { settled == 2 }
        rig.daemon.release()
    }

    func testPollLineOpensAndEndsAProblem() {
        let problems = ProblemTracker(path: nil)
        var opened = 0
        problems.opened = { _ in opened += 1 }
        let account = AccountID(provider: .github, id: "github.com")
        let bad = VendorReader.pollLine(VendorAccountState(account: account, ready: true, error: "HTTP 401"), name: "GitHub")
        problems.record(bad)
        problems.record(bad)
        XCTAssertEqual(opened, 1)
        XCTAssertEqual(problems.open.map(\.job), ["GitHub poll"])
        problems.record(VendorReader.pollLine(VendorAccountState(account: account, ready: true), name: "GitHub"))
        XCTAssertEqual(problems.open, [])

        // A poll of the app opened this one.
        problems.record(LogEntry(level: .error, area: .sync, job: "Plane poll", subject: "FAKE", host: "ws", message: "HTTP 401"))
        let plane = VendorAccountState(account: AccountID(provider: .plane, id: "ws"), ready: true)
        problems.record(VendorReader.pollLine(plane, name: "Plane"))
        XCTAssertEqual(problems.open, [])
    }

    private func change(_ n: Int, _ author: String = "Me", state: String = "OPEN") throws -> ChangeRequest {
        try JSONDecoder().decode(ChangeRequest.self, from: Data("""
        {"number":\(n),"title":"t","state":"\(state)","author":{"login":"\(author)"},"headRefName":"h","baseRefName":"main","url":"u",
         "createdAt":"","updatedAt":"","additions":0,"deletions":0,"isDraft":false,"labels":[]}
        """.utf8))
    }

    func testHomeLists() throws {
        let run = Run(id: "1", name: "ci", displayTitle: "t", status: "completed", conclusion: "success", headBranch: "main", headSha: "",
                      event: "push", url: "u", updatedAt: "", createdAt: "", startedAt: nil, number: 1, workflowName: nil, actorLogin: nil)
        var d = MirrorDelta()
        d.runs = ["o/other": [run]]
        d.prs = ["o/a": [try change(2), try change(5, "you")]]
        d.ended = ["o/a": [try change(1, state: "MERGED"), try change(2, state: "MERGED"), try change(3, state: "CLOSED"),
                           try change(4, state: "MERGED")]]
        let old = [("o/a", [try change(1), try change(2), try change(3)])]
        let l = HomeLists(d, repos: ["o/a"], runs: [("o/a", [run])], prs: old, login: "me")
        XCTAssertEqual(l.runs.map(\.0), ["o/a"])
        XCTAssertEqual(l.runs[0].1, [], "a repo with no doc stays, a doc of another repo is left out")
        XCTAssertEqual(l.prs[0].1.map(\.mine), [true, false])
        XCTAssertEqual(l.merged.flatMap { $0.changes.map(\.number) }, [1])
        XCTAssertEqual(HomeLists(d, repos: ["o/a"], runs: [], prs: [], login: nil).prs[0].1.map(\.mine), [false, false])

        let empty = HomeLists(MirrorDelta(), repos: ["o/a"], runs: [("o/a", [run])], prs: old, login: "me")
        XCTAssertEqual(empty.runs[0].1.count, 1)
        XCTAssertEqual(empty.prs[0].1.count, 3)
        XCTAssertTrue(empty.merged.isEmpty)
    }
}
