import XCTest
import OverSireCore
import OverSireTestKit
@testable import OverSireSync

/// The contract fixture Contract/fixtures/<type>/<name>.json.
func contractFixture(_ type: String, _ name: String, file: String = #filePath) throws -> Data {
    let root = URL(fileURLWithPath: file).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try Data(contentsOf: root.appendingPathComponent("Contract/fixtures/\(type)/\(name).json"))
}

func contract<T: Decodable>(_: T.Type, _ type: String, _ name: String) throws -> T {
    try DaemonClient.decode(try contractFixture(type, name))
}

/// A Keychain in memory.
final class MemoryKeychain: CredentialKeeping, @unchecked Sendable {
    let items = Locked<[String: String]>([:])
    func get(_ key: String) -> String? { items.get()[key] }
    func set(_ key: String, _ value: String) { items.with { $0[key] = value } }
}

final class DaemonSourceTests: XCTestCase {
    let loopback = DaemonClient.loopback

    private func session(_ id: String, at: Date = Date(timeIntervalSince1970: 1_000)) -> ProviderEvent {
        let account = AccountID(provider: "orca", id: "mbp")
        let ref = SessionRef(workspace: WorkspaceRef(account: account, id: "wt-1"), id: id)
        return ProviderEvent(id: "mbp-\(id)", provider: "orca", account: account, kind: .session, action: "waiting",
                             subject: .session(ref), at: at)
    }

    // MARK: CloudSource as a daemon source

    func testADaemonSourceWithNoTokenSendsNoAuthorization() async throws {
        let daemon = FakeDaemon()
        let cursors = CursorStore(url: nil)
        let source = CloudSource(base: loopback, token: nil, name: "mba", cursorKey: "daemon:mba", http: daemon, socket: daemon,
                                 cursors: cursors, clock: ManualClock())
        let stream = source.events()
        await eventually("live") { await source.health() == .live }
        daemon.emit(session("t1"))
        let got = await take(1, from: stream)
        XCTAssertEqual(got.map(\.id), ["mbp-t1"])
        XCTAssertFalse(daemon.requests.isEmpty)
        XCTAssertTrue(daemon.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == nil })
        XCTAssertEqual(daemon.requests.first?.url?.absoluteString, "ws://127.0.0.1:7690/v1/connect")
        await eventually("ack") { daemon.acks == [1] }
        XCTAssertEqual(cursors["daemon:mba"]?.rawValue, "1")
        XCTAssertNil(cursors[CloudSource.cursorKey], "each source keeps its own cursor")
        await source.stop()
    }

    func testEachSourceHasItsOwnCursor() async throws {
        let a = FakeDaemon(), b = FakeDaemon()
        let cursors = CursorStore(url: nil)
        let sa = CloudSource(base: loopback, token: nil, name: "mba", cursorKey: "daemon:mba", http: a, socket: a, cursors: cursors, clock: ManualClock())
        let sb = CloudSource(base: loopback, token: nil, name: "mbp", cursorKey: "daemon:mbp", http: b, socket: b, cursors: cursors, clock: ManualClock())
        let streamA = sa.events(), streamB = sb.events()
        await eventually("live") { let a = await sa.health(); let b = await sb.health(); return a == .live && b == .live }
        a.emit(session("t1"))
        b.emit(session("t2"))
        b.emit(session("t3"))
        _ = await take(1, from: streamA)
        _ = await take(2, from: streamB)
        await eventually("cursors") { cursors["daemon:mba"]?.rawValue == "1" && cursors["daemon:mbp"]?.rawValue == "2" }
        await sa.stop()
        await sb.stop()
    }

    func testTheHealthTextUsesTheName() async throws {
        let daemon = FakeDaemon(token: "good")
        let source = CloudSource(base: URL(string: "http://mbp:7690")!, token: "bad", name: "mbp", cursorKey: "daemon:mbp",
                                 http: daemon, socket: daemon, cursors: CursorStore(url: nil), clock: ManualClock())
        let stream = source.events()
        await eventually("failed") { await source.health() == .failed("mbp rejected this Mac's token") }
        await source.stop()
        _ = stream
    }

    func testAGroupFrameCallsOnGroup() async throws {
        let daemon = FakeDaemon()
        let groups = Locked(0)
        let source = CloudSource(base: loopback, token: nil, name: "mba", cursorKey: "daemon:mba", http: daemon, socket: daemon,
                                 cursors: CursorStore(url: nil), clock: ManualClock(), onGroup: { groups.with { $0 += 1 } })
        let stream = source.events()
        await eventually("live") { await source.health() == .live }
        daemon.groupChanged()
        await eventually("group") { groups.get() == 1 }
        await source.stop()
        _ = stream
    }

    // MARK: DaemonClient

    /// ReplayTransport files with the bodies of the contract fixtures (GET only).
    private func replay(_ routes: [(String, Data)], token: String? = nil) throws -> (DaemonClient, ReplayTransport) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daemon-replay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = URL(string: "http://mbp:7690")!
        let builder = DaemonClient(base: base, token: token, http: FakeDaemon())
        for (path, body) in routes {
            let r = builder.request(path)
            let f: [String: Any] = ["method": "GET", "url": r.url!.absoluteString, "status": 200, "headers": [String: String](),
                                    "body": String(decoding: body, as: UTF8.self)]
            try JSONSerialization.data(withJSONObject: f).write(to: dir.appendingPathComponent(ReplayTransport.name(r) + ".json"))
        }
        let t = ReplayTransport(dir: dir, record: false)
        return (DaemonClient(base: base, token: token, http: t), t)
    }

    func testDaemonClientReadsTheContractFixtures() async throws {
        let (client, t) = try replay([
            ("/v1/whoami", try contractFixture("daemon-info", "tailscale-device")),
            ("/v1/sessions?schema=3", try contractFixture("daemon-sessions-page", "two")),
            ("/v1/group?devices=all", try contractFixture("group", "two-members")),
            ("/v1/questions", try contractFixture("daemon-questions-page", "two")),
        ], token: "osd1.x")
        let me = try await client.whoami()
        XCTAssertEqual(me.machine, "mbp")
        XCTAssertEqual(me.group, "9f3c1a2b7d4e5f60")
        let page = try await client.sessions()
        XCTAssertEqual(page.sessions.map(\.id), ["tab-2:leaf-1", "s-4f8a2c1e"])
        XCTAssertEqual(page.sessions[0].reason, .question)
        let g = try await client.group()
        XCTAssertEqual(g.members.map(\.machine), ["mbp", "mba"])
        let qs = try await client.questions()
        XCTAssertFalse(qs.questions.isEmpty)
        XCTAssertEqual(t.missing, [])
    }

    func testDaemonClientSendsTheCredentialAndMapsErrors() async throws {
        let daemon = FakeDaemon(token: "osd1.x")
        let good = DaemonClient(base: URL(string: "http://mbp:7690")!, token: "osd1.x", http: daemon)
        _ = try await good.whoami()
        XCTAssertEqual(daemon.requests.last?.value(forHTTPHeaderField: "Authorization"), "Bearer osd1.x")
        let bad = DaemonClient(base: URL(string: "http://mbp:7690")!, token: "other", http: daemon)
        do { _ = try await bad.sessions(); XCTFail("no error") } catch ProviderError.unauthorized {}
        do { _ = try await good.group(); XCTFail("no error") } catch ProviderError.notFound {}
        daemon.online = false
        do { _ = try await good.whoami(); XCTFail("no error") } catch ProviderError.transport {}
    }

    /// Answers each request with one status and body, and keeps the requests.
    private final class Canned: HTTPTransport, @unchecked Sendable {
        let status: Int
        let body: Data
        let requests = Locked<[URLRequest]>([])
        init(_ status: Int, _ body: Data) {
            self.status = status
            self.body = body
        }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.with { $0.append(request) }
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    private func canonicalJSON(_ data: Data) throws -> String {
        let obj = try JSONSerialization.jsonObject(with: data)
        return String(decoding: try JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    func testMirrorPutSendsJSON() async throws {
        let batch = try contractFixture("mirror-put", "batch")
        let head = try String(decoding: contractFixture("mirror-head", "live"), as: UTF8.self)
        let canned = Canned(200, Data(#"{"head":\#(head),"applied":2,"same":1}"#.utf8))
        let client = DaemonClient(base: URL(string: "http://mbp:7690")!, token: "osd1.x", http: canned)
        let put: MirrorPut = try contract(MirrorPut.self, "mirror-put", "batch")
        let res = try await client.mirrorPut(put)
        XCTAssertEqual(res.applied, 2)
        XCTAssertEqual(res.same, 1)
        XCTAssertEqual(res.head.head, 14)
        let r = try XCTUnwrap(canned.requests.get().last)
        XCTAssertEqual(r.httpMethod, "PUT")
        XCTAssertEqual(r.url?.path, "/v1/mirror/docs")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(r.value(forHTTPHeaderField: "Authorization"), "Bearer osd1.x")
        XCTAssertEqual(try canonicalJSON(try XCTUnwrap(r.httpBody)), try canonicalJSON(batch))
    }

    func testMirrorReadsSendTheCursorAndDecode() async throws {
        let canned = Canned(200, try contractFixture("mirror-page", "page"))
        let client = DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: canned)
        let page = try await client.mirrorPage(after: 5, limit: 200, epoch: "e7c1a9f04b2d4c58")
        XCTAssertEqual(page.docs.map(\.seq), [12, 14])
        XCTAssertEqual(page.docs[1].deleted, true)
        let r = try XCTUnwrap(canned.requests.get().last)
        XCTAssertEqual(r.httpMethod ?? "GET", "GET")
        XCTAssertEqual(r.url?.path, "/v1/mirror/docs")
        XCTAssertEqual(r.url?.query, "after=5&limit=200&epoch=e7c1a9f04b2d4c58")
        let noEpoch = try await DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: canned)
            .mirrorPage(after: 0, limit: 10, epoch: nil)
        XCTAssertEqual(noEpoch.next, 14)
        XCTAssertEqual(canned.requests.get().last?.url?.query, "after=0&limit=10")

        let head = try await DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: Canned(200, try contractFixture("mirror-head", "no-source"))).mirrorHead()
        XCTAssertEqual(head.head, 0)
        XCTAssertNil(head.source)
        let index = try await DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: Canned(200, try contractFixture("mirror-index", "index"))).mirrorIndex()
        XCTAssertEqual(index.docs.map(\.kind), [.catalog, .item])
    }

    func testMirrorIndexWithCI() async throws {
        let canned = Canned(200, try contractFixture("mirror-index", "with-ci"))
        let client = DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: canned)
        let index = try await client.mirrorIndex(withCI: true)
        XCTAssertEqual(index.docs.map(\.kind), [.catalog, .ciState, .ciJobs, .ciChecks])
        let r = try XCTUnwrap(canned.requests.get().last)
        XCTAssertEqual(r.url?.path, "/v1/mirror/index")
        XCTAssertEqual(r.url?.query, "with=ci")
        _ = try await client.mirrorIndex()
        XCTAssertNil(canned.requests.get().last?.url?.query)
    }

    func testMirrorNotHomeGivesStoreNotHome() async throws {
        let client = DaemonClient(base: URL(string: "http://mba:7690")!, token: nil,
                                  http: Canned(409, Data(#"{"error":"mba is home","home":"mbp"}"#.utf8)))
        do { _ = try await client.mirrorHead(); XCTFail("no error") } catch let e as StoreNotHome {
            XCTAssertEqual(e, StoreNotHome(home: "mbp", message: "mba is home"))
        }
    }

    func testMirrorMapsTheOtherErrors() async throws {
        func call(_ status: Int, _ body: String) async -> Error? {
            let client = DaemonClient(base: URL(string: "http://mbp:7690")!, token: nil, http: Canned(status, Data(body.utf8)))
            do { _ = try await client.mirrorPut(MirrorPut(epoch: "e", source: "app-1", sourceName: "mbp", appVersion: "1", docs: [])); return nil } catch { return error }
        }
        let epoch = await call(409, #"{"error":"The mirror changed. Send all again.","epoch":"e2"}"#)
        XCTAssertEqual(epoch as? ProviderError, .vendor(code: "409", message: "The mirror changed. Send all again."))
        let big = await call(413, #"{"error":"The batch is too large."}"#)
        XCTAssertEqual(big as? ProviderError, .vendor(code: "413", message: "The batch is too large."))
        let lease = await call(403, #"{"error":"mba does not hold the automations lease."}"#)
        XCTAssertEqual(lease as? ProviderError, .vendor(code: "forbidden", message: "mba does not hold the automations lease."))
        let bare = await call(403, "")
        XCTAssertEqual(bare as? ProviderError, .forbidden)
        let gone = await call(404, "")
        XCTAssertEqual(gone as? ProviderError, .notFound)
    }

    func testDaemonClientIssuesAnAppCredential() async throws {
        let daemon = FakeDaemon()
        let c = try await DaemonClient(base: loopback, token: nil, http: daemon).issueApp(name: "OverSire on mba")
        XCTAssertEqual(c.deviceId, "APP1")
        let body = try JSONSerialization.jsonObject(with: daemon.requests.last!.httpBody!) as! [String: String]
        XCTAssertEqual(body, ["name": "OverSire on mba", "kind": "app"])
    }

    // MARK: Machines

    func testMachinesFromAGroup() async throws {
        let g = try contract(Group.self, "group", "two-members")
        let daemon = FakeDaemon(machine: "mba", group: g)
        let keychain = MemoryKeychain()
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: daemon), keychain: keychain, http: daemon, deviceName: "OverSire on mba")
        await m.refresh()
        let links = await m.links()
        XCTAssertEqual(links, [
            MachineLink(machine: "mbp", base: URL(string: "http://100.97.81.23:7690")!, token: "osd1.APP1.secret", local: false),
            MachineLink(machine: "mba", base: loopback, token: nil, local: true),
        ])
        XCTAssertEqual(keychain.get("daemon.group.9f3c1a2b7d4e5f60"), "osd1.APP1.secret")
        // The credential is issued once.
        await m.refresh()
        XCTAssertEqual(daemon.issued, 1)
    }

    func testAnUnchangedGroupDoesNotWriteTheCache() async throws {
        var g = try contract(Group.self, "group", "two-members")
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("machines-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: cache) }
        let daemon = FakeDaemon(machine: "mba", group: g)
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: daemon), keychain: MemoryKeychain(), http: daemon, cache: cache)
        await m.refresh()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
        try FileManager.default.removeItem(at: cache)
        await m.refresh()
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        g.members.append(GroupMember(machine: "mini", host: "mini", addrs: [], port: 7690, roles: ["serve"], joinedAt: Date()))
        daemon.group = g
        await m.refresh()
        XCTAssertTrue(FileManager.default.fileExists(atPath: cache.path))
    }

    private func member(_ host: String, _ addrs: [String], machine: String? = nil) -> GroupMember {
        GroupMember(machine: MachineName(rawValue: machine ?? host), host: host, addrs: addrs, port: 7690, roles: ["serve"], joinedAt: Date())
    }

    func testDialURLPrefersTheTailnetAddress() {
        func m(_ addrs: [String]) -> GroupMember { member("mbp.local", addrs, machine: "mbp") }
        XCTAssertEqual(m(["fd7a:115c:a1e0::1", "100.97.81.23"]).dialURL, URL(string: "http://100.97.81.23:7690"))
        XCTAssertEqual(m(["fd7a:115c:a1e0::1"]).dialURL, URL(string: "http://mbp:7690"), "the name wins over IPv6")
        XCTAssertEqual(m([]).dialURL, URL(string: "http://mbp:7690"), "no address: the short name, never .local")
    }

    func testDialURLsListIPv4ThenTheNameThenIPv6() {
        let m = member("mbp", ["fd7a:115c:a1e0::1", "100.97.81.23"])
        XCTAssertEqual(m.dialURLs.map(\.absoluteString), ["http://100.97.81.23:7690", "http://mbp:7690", "http://[fd7a:115c:a1e0::1]:7690"])
        XCTAssertEqual(member("", [], machine: "mbp.local").dialURLs.map(\.absoluteString), ["http://mbp:7690"], "an empty host uses the machine")
    }

    func testDialURLsKeepAMagicDNSNameAndDropDuplicates() {
        XCTAssertEqual(member("mbp.tail2123.ts.net", ["100.97.81.23"]).dialURLs.map(\.absoluteString),
                       ["http://100.97.81.23:7690", "http://mbp.tail2123.ts.net:7690"])
        XCTAssertEqual(member("100.97.81.23", ["100.97.81.23"]).dialURLs.map(\.absoluteString), ["http://100.97.81.23:7690"])
        XCTAssertEqual(member("mbp.local", []).dialURLs.map(\.absoluteString), ["http://mbp:7690"])
    }

    func testARosterChangeGivesNewLinks() async throws {
        var g = try contract(Group.self, "group", "two-members")
        let daemon = FakeDaemon(machine: "mba", group: g)
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: daemon), keychain: MemoryKeychain(), http: daemon)
        var changes = await m.changes().makeAsyncIterator()
        var seen: [[String]] = []
        seen.append(await changes.next()?.map(\.machine) ?? ["end"])
        await m.refresh()
        seen.append(await changes.next()?.map(\.machine) ?? ["end"])
        g.members.append(GroupMember(machine: "mini", host: "mini", addrs: [], port: 7690, roles: ["serve"], joinedAt: Date()))
        daemon.group = g
        await m.refresh()
        seen.append(await changes.next()?.map(\.machine) ?? ["end"])
        g.members.removeAll { $0.machine == "mbp" }
        daemon.group = g
        await m.refresh()
        seen.append(await changes.next()?.map(\.machine) ?? ["end"])
        XCTAssertEqual(seen, [[], ["mbp", "mba"], ["mbp", "mba", "mini"], ["mba", "mini"]])
    }

    func testAMachineWithoutAGroupHasOnlyItsLocalLink() async throws {
        let daemon = FakeDaemon(machine: "mba")
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: daemon), keychain: MemoryKeychain(), http: daemon)
        await m.refresh()
        let links = await m.links()
        XCTAssertEqual(links, [MachineLink(machine: "mba", base: loopback, token: nil, local: true)])
        XCTAssertEqual(daemon.issued, 0)
    }

    func testWithNoLocalDaemonTheFirstMemberThatAnswersGivesTheGroup() async throws {
        let g = try contract(Group.self, "group", "two-members")
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("machines-\(UUID().uuidString).json")
        let remote = FakeDaemon(machine: "mbp", group: g, token: "osd1.app")
        let keychain = MemoryKeychain()
        // The app joined as kind app (the settings page). The join keeps the group and the credential.
        let first = Machines(local: DaemonClient(base: loopback, token: nil, http: remote), keychain: keychain, http: remote, cache: cache)
        remote.online = true
        let join = JoinResult(group: g, credential: DeviceCredential(deviceId: "D1", token: "osd1.app"))
        await first.joined(join)
        // A new start with no local daemon: the cache gives the members.
        let offline = FakeDaemon()
        offline.online = false
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: offline), keychain: keychain, http: remote, cache: cache)
        await m.refresh()
        let links = await m.links()
        XCTAssertEqual(links.map(\.machine), ["mbp", "mba"])
        XCTAssertTrue(links.allSatisfy { $0.token == "osd1.app" && !$0.local })
        let info = await m.info
        XCTAssertNil(info)
        try? FileManager.default.removeItem(at: cache)
    }

    // MARK: App-only walk of the members

    private func staleGroup(version: Int, mbp: String = "100.109.201.2") -> Group {
        Group(id: "g", name: "My machines", home: "mbp", version: version,
              members: [member("mbp", [mbp]), member("mini", ["100.1.1.1"])], devices: [])
    }

    /// An app-only Mac with the group in its cache. `routes` answer by host name.
    private func appOnly(cached: Group, routes: [String: FakeDaemon]) throws -> (Machines, HostRouter, URL) {
        let cache = FileManager.default.temporaryDirectory.appendingPathComponent("machines-\(UUID().uuidString).json")
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(cached).write(to: cache)
        let router = HostRouter(routes)
        let keychain = MemoryKeychain()
        keychain.set(Machines.credentialKey(cached.id), "osd1.app")
        let offline = FakeDaemon()
        offline.online = false
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: offline), keychain: keychain, http: router, cache: cache)
        return (m, router, cache)
    }

    func testAppOnlyMacReachesAStaleMemberByItsName() async throws {
        let (m, _, cache) = try appOnly(cached: staleGroup(version: 41), routes: [
            "mbp": FakeDaemon(machine: "mbp", group: staleGroup(version: 42, mbp: "100.97.81.23")),
            "mini": FakeDaemon(machine: "mini", group: staleGroup(version: 41)),
        ])
        defer { try? FileManager.default.removeItem(at: cache) }
        await m.refresh()
        let version = await m.group?.version
        let links = await m.links()
        XCTAssertEqual(version, 42)
        XCTAssertEqual(links.first { $0.machine == "mbp" }?.base, URL(string: "http://mbp:7690"))
        XCTAssertEqual(links.first { $0.machine == "mini" }?.base, URL(string: "http://mini:7690"))
        let saved: Group = try DaemonClient.decode(try Data(contentsOf: cache))
        XCTAssertEqual(saved.version, 42)
    }

    func testAppOnlyMacKeepsTheHighestVersion() async throws {
        for newest in ["mbp", "mini"] {
            let (m, _, cache) = try appOnly(cached: staleGroup(version: 40), routes: [
                "mbp": FakeDaemon(machine: "mbp", group: staleGroup(version: newest == "mbp" ? 42 : 41)),
                "mini": FakeDaemon(machine: "mini", group: staleGroup(version: newest == "mini" ? 42 : 41)),
            ])
            await m.refresh()
            let version = await m.group?.version
            XCTAssertEqual(version, 42, "newest on \(newest)")
            try? FileManager.default.removeItem(at: cache)
        }
    }

    func testAppOnlyMacSkipsAnotherDaemonAtTheName() async throws {
        let (m, _, cache) = try appOnly(cached: staleGroup(version: 41), routes: [
            "mbp": FakeDaemon(machine: "other", group: staleGroup(version: 42)),
            "mini": FakeDaemon(machine: "mini", group: staleGroup(version: 41)),
        ])
        defer { try? FileManager.default.removeItem(at: cache) }
        await m.refresh()
        let version = await m.group?.version
        let links = await m.links()
        XCTAssertEqual(version, 41)
        XCTAssertEqual(links.first { $0.machine == "mbp" }?.base, staleGroup(version: 41).members[0].dialURL)
    }

    func testAppOnlyMacWithNoAnswerKeepsTheFirstURL() async throws {
        let g = staleGroup(version: 41)
        let (m, router, cache) = try appOnly(cached: g, routes: [:])
        defer { try? FileManager.default.removeItem(at: cache) }
        await m.refresh()
        let links = await m.links()
        XCTAssertEqual(links.map(\.base), g.members.compactMap(\.dialURL))
        XCTAssertEqual(router.hosts.sorted(), ["100.1.1.1", "100.109.201.2", "mbp", "mini"], "each candidate, one whoami each")
    }

    func testAnAppOnlyMacProbesLoopbackEachHalfHour() async {
        let daemon = FakeDaemon(machine: "mba")
        daemon.online = false
        let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let states = Locked<[LocalDaemon]>([])
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: daemon), keychain: MemoryKeychain(), http: daemon,
                         appOnly: { true }, now: { now.get() }, onLocal: { s in states.with { $0.append(s) } })
        let probes = { daemon.requests.filter { $0.url?.path == "/v1/whoami" }.count }
        for _ in 0..<10 {
            await m.refresh()
            now.with { $0 += 170 }
        }
        XCTAssertEqual(probes(), 1, "one probe in 30 min")
        XCTAssertEqual(states.get(), [.absent(since: Date(timeIntervalSince1970: 1_800_000_000))], "one change: one warning")
        now.with { $0 += 200 }
        await m.refresh()
        XCTAssertEqual(probes(), 2, "the next probe after 30 min")
        await m.refresh(probe: true)
        XCTAssertEqual(probes(), 3, "a wake or Settings › Machines probes at once")
        XCTAssertEqual(states.get().count, 1)
        daemon.online = true
        await m.refresh(probe: true)
        let state = await m.localState
        XCTAssertEqual(state, .present)
        XCTAssertEqual(states.get().count, 2)
    }

    func testAMacWithADaemonProbesAtEachRead() async {
        let daemon = FakeDaemon(machine: "mba")
        daemon.online = false
        let m = Machines(local: DaemonClient(base: loopback, token: nil, http: daemon), keychain: MemoryKeychain(), http: daemon)
        await m.refresh()
        await m.refresh()
        XCTAssertEqual(daemon.requests.filter { $0.url?.path == "/v1/whoami" }.count, 2)
    }

    func testMachinesConfigDefaults() throws {
        let c = MachinesConfig()
        let local = MachineLink(machine: "mba", base: loopback, token: nil, local: true)
        let remote = MachineLink(machine: "mbp", base: URL(string: "http://mbp:7690")!, token: "t", local: false)
        let other = MachineLink(machine: "mini", base: URL(string: "http://mini:7690")!, token: "t", local: false)
        XCTAssertEqual(c.sessionsLink([remote, local]), local, "this Mac by default")
        var picked = c
        picked.sessions = "mbp"
        XCTAssertEqual(picked.sessionsLink([local, remote]), remote)
        picked.sessions = "gone"
        XCTAssertNil(picked.sessionsLink([local, remote, other]))
        let old = try JSONDecoder().decode(MachinesConfig.self, from: Data(#"{"muted":["mbp"],"runtimeAccounts":{"mbp":"lab","mba":"local"}}"#.utf8))
        XCTAssertEqual(old.muted, ["mbp"])
        XCTAssertNil(old.sessions)
        XCTAssertEqual(MachinesConfig.sessions(orcaEnvironment: "lab", legacy: old.legacyAccounts), "mbp")
        XCTAssertEqual(MachinesConfig.sessions(orcaEnvironment: "mini", legacy: old.legacyAccounts), "mini")
        XCTAssertNil(MachinesConfig.sessions(orcaEnvironment: nil, legacy: old.legacyAccounts))
        let again = try JSONDecoder().decode(MachinesConfig.self, from: JSONEncoder().encode(picked))
        XCTAssertEqual(again, picked)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(old), as: UTF8.self).contains("runtimeAccounts"))
    }

    func testRepairedSessionsMachine() {
        let m = { (n: MachineName) in GroupMember(machine: n, host: n.rawValue, addrs: [], port: 7690, roles: ["serve"], joinedAt: Date()) }
        let g = Group(id: "g", name: "My machines", home: "mini.ts.net", version: 1, members: [m("mbp.ts.net"), m("mini.ts.net")], devices: [])
        var c = MachinesConfig()
        XCTAssertNil(c.repaired(in: g, adopt: false), "this Mac keeps an empty pick")
        XCTAssertEqual(c.repaired(in: g, adopt: true), "mini.ts.net", "an app join adopts the home")
        c.sessions = "mbp.ts.net"
        XCTAssertNil(c.repaired(in: g, adopt: true), "a member stays")
        c.sessions = "mbp.local"
        XCTAssertEqual(c.repaired(in: g, adopt: false), "mbp.ts.net", "a stale name gets the same short name")
        c.sessions = "gone"
        XCTAssertEqual(c.repaired(in: g, adopt: false), "mini.ts.net", "else the home")
        let empty = Group(id: "g", name: "My machines", home: "mini.ts.net", version: 1, members: [], devices: [])
        XCTAssertNil(c.repaired(in: empty, adopt: true))
    }
}
