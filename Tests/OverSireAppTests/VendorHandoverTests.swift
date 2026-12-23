import OverSireCore
import XCTest
@testable import OverSireApp

@MainActor
final class VendorHandoverTests: XCTestCase {
    /// The fake world, and the timers of the handover.
    @MainActor
    final class Rig {
        var mode = AppMode.full
        var configRead = true
        var isHome = true
        var info: DaemonInfo? = Rig.daemon([DaemonInfo.vendorAccounts])
        var accounts = [Rig.account(.plane, "a", keys: ["KEY_a"])]
        var secrets = ["KEY_a": "t-a"]
        var secretReads = 0
        var links = [VendorProjectLink(identifier: "FAKE", account: AccountID(provider: .plane, id: "a"))]
        var sends: [VendorAccountsSync] = []
        var error: ProviderError?
        var refused: [VendorAccountRefusal] = []
        /// A held send waits for `release`.
        var hold = false
        private var held: [CheckedContinuation<Void, Never>] = []
        let timers = ManualTimers()

        static func daemon(_ features: [String]) -> DaemonInfo {
            DaemonInfo(machine: "mac", version: "1", contract: 1, roles: [], runtimes: [], harnesses: [], features: features,
                       listen: .init(loopback: "127.0.0.1:7690"))
        }

        static func account(_ p: ProviderID, _ id: String, keys: [String] = []) -> AccountConfig {
            AccountConfig(account: AccountID(provider: p, id: id), values: ["workspace": id], secretKeys: keys)
        }

        func release() {
            let waiting = held
            held = []
            waiting.forEach { $0.resume() }
        }

        private func send(_ s: VendorAccountsSync) async throws -> VendorAccountsSyncResult {
            sends.append(s)
            if hold { await withCheckedContinuation { held.append($0) } }
            if let error { throw error }
            return VendorAccountsSyncResult(accounts: s.accounts.count, refused: refused)
        }

        func handover() -> VendorHandover {
            let h = VendorHandover(world: VendorHandover.World(
                mode: { self.mode }, configRead: { self.configRead }, isHome: { self.isHome },
                info: { await self.info }, accounts: { self.accounts },
                secret: { self.secretReads += 1; return self.secrets[$0] }, links: { self.links },
                send: { try await self.send($0) }))
            let timers = timers
            h.pause = { d in
                await withCheckedContinuation { c in timers.after(Double(d.components.seconds), false) { c.resume() } }
            }
            return h
        }
    }

    func testSends() async {
        let rows: [(name: String, setUp: (Rig) -> Void, sends: Bool, then: ((Rig, VendorHandover) -> Void)?)] = [
            ("full", { _ in }, true, nil),
            ("client mode", { $0.mode = .client }, false, nil),
            ("config not read", { $0.configRead = false }, false, nil),
            ("not home", { $0.isHome = false }, false, nil),
            ("old daemon", { $0.info = Rig.daemon([]) }, false, nil),
            ("a daemon gets the feature", { $0.info = Rig.daemon([]) }, false, { r, h in
                r.info = Rig.daemon([DaemonInfo.vendorAccounts])
                h.connected()
            }),
            ("the Mac becomes the home", { $0.isHome = false }, false, { r, h in
                r.isHome = true
                h.homeChanged()
            }),
        ]
        for row in rows {
            let rig = Rig()
            row.setUp(rig)
            let h = rig.handover()
            h.connected()
            if row.sends {
                await until(row.name) { rig.sends.count == 1 }
            } else {
                await h.flush()
                XCTAssertEqual(rig.sends.count, 0, row.name)
            }
            guard let then = row.then else { continue }
            then(rig, h)
            await until(row.name) { rig.sends.count == 1 }
        }
    }

    func testBody() async {
        let token = Rig.account(.plane, "a", keys: ["KEY_a"])
        let fallback = Rig.account(.plane, "b")
        let gh = Rig.account(.github, "o", keys: ["GH"])
        let actions = Rig.account(.githubActions, "o", keys: ["GH"])
        func row(_ c: AccountConfig, _ t: String?) -> VendorAccountSecret { VendorAccountSecret(account: c.account, values: c.values, token: t) }
        let link = VendorProjectLink(identifier: "FAKE", account: token.account)
        let rows: [(name: String, accounts: [AccountConfig], secrets: [String: String], links: [VendorProjectLink], want: VendorAccountsSync)] = [
            ("token", [token, Rig.account(.daemon, "mac")], ["KEY_a": "t-a"], [link], VendorAccountsSync(accounts: [row(token, "t-a")], projects: [link])),
            ("no Keychain answer", [token], [:], [link], VendorAccountsSync(accounts: [row(token, nil)], projects: [link])),
            ("an old GitHub item", [gh, actions], ["GH": "old"], [link], VendorAccountsSync(accounts: [row(gh, nil), row(actions, nil)], projects: [link])),
            ("no snapshots", [token], ["KEY_a": "t-a"], [], VendorAccountsSync(accounts: [row(token, "t-a")])),
            ("no secretKeys", [fallback], ["PLANE_TOKEN_b": "t-b"], [], VendorAccountsSync(accounts: [row(fallback, "t-b")])),
        ]
        for r in rows {
            let rig = Rig()
            (rig.accounts, rig.secrets, rig.links) = (r.accounts, r.secrets, r.links)
            let h = rig.handover()
            h.connected()
            await until(r.name) { rig.sends.count == 1 }
            XCTAssertEqual(rig.sends.first, r.want, r.name)
            var printed = ""
            dump(rig.sends, to: &printed)
            for secret in r.secrets.values { XCTAssertFalse("\(printed) \(rig.sends)".contains(secret), r.name) }
        }
    }

    func testChanges() async {
        let rig = Rig()
        let h = rig.handover()
        for _ in 0..<3 { h.changed() }
        await until { rig.timers.pending == 1 }
        rig.hold = true
        rig.timers.fireAll()
        await until { rig.sends.count == 1 }

        // A change during a send gives one more.
        h.changed()
        await until { rig.timers.pending == 1 }
        rig.timers.fireAll()
        await flush()
        rig.hold = false
        rig.release()
        await until { rig.sends.count == 2 }

        // An equal list of links gives none, and reads no Keychain item.
        await flush()
        let reads = rig.secretReads
        h.linksChanged()
        await flush()
        XCTAssertEqual(rig.timers.pending, 0)
        XCTAssertEqual(rig.secretReads, reads)

        rig.links.append(VendorProjectLink(identifier: "MORE", account: AccountID(provider: .plane, id: "a")))
        h.linksChanged()
        await until { rig.timers.pending == 1 }
        rig.timers.fireAll()
        await until { rig.sends.count == 3 }

        rig.secrets["KEY_a"] = "t-new"
        h.changed()
        await until { rig.timers.pending == 1 }
        rig.timers.fireAll()
        await until { rig.sends.last?.accounts.first?.token == "t-new" }
        XCTAssertEqual(rig.sends.count, 4)
    }

    func testRetries() async {
        let failing = Rig()
        failing.error = .transport("down")
        let h = failing.handover()
        h.connected()
        await until { failing.sends.count == 1 }
        for (i, wait) in [30.0, 60, 300, 300].enumerated() {
            await until { failing.timers.pending == 1 }
            XCTAssertEqual(failing.timers.fire(through: wait - 1), 0, "retry \(i)")
            XCTAssertEqual(failing.timers.fire(through: 1), 1, "retry \(i)")
            await until { failing.sends.count == i + 2 }
        }

        let silent = Rig()
        silent.info = nil
        let h2 = silent.handover()
        h2.connected()
        await until { silent.timers.pending == 1 }
        silent.info = Rig.daemon([DaemonInfo.vendorAccounts])
        silent.timers.fire(through: 30)
        await until { silent.sends.count == 1 }

        let refused = Rig()
        refused.error = .vendor(code: "409", message: "mbp is home")
        let h3 = refused.handover()
        h3.connected()
        await until { refused.sends.count == 1 }
        await h3.flush()
        refused.timers.fireAll()
        h3.changed()
        await h3.flush()
        XCTAssertEqual(refused.sends.count, 1)
        h3.homeChanged()
        await until { refused.sends.count == 2 }
    }

    func testFlush() async {
        // It waits for the answer. When a send runs, it sends again.
        let rig = Rig()
        rig.hold = true
        let h = rig.handover()
        h.connected()
        await until { rig.sends.count == 1 }
        var done = false
        Task { await h.flush(); done = true }
        await flush()
        rig.release()
        await until { rig.sends.count == 2 }
        XCTAssertFalse(done)
        rig.release()
        await until { done }

        // It ends after its limit.
        done = false
        Task { await h.flush(); done = true }
        await until { rig.sends.count == 3 }
        rig.timers.fire(through: 4)
        await flush()
        XCTAssertFalse(done)
        rig.timers.fire(through: 1)
        await until { done }
        rig.release()
    }

    func testAcceptedOnlyAfterAGoodAnswerOfThisConnection() async {
        let rig = Rig()
        let h = rig.handover()
        var calls = 0
        h.onAccepted = { calls += 1 }
        h.connected()
        XCTAssertFalse(h.accepted)
        await until { h.accepted }
        XCTAssertEqual(calls, 1)
        rig.refused = [VendorAccountRefusal(account: AccountID(provider: .plane, id: "a"), reason: .needsToken)]
        h.connected()
        XCTAssertFalse(h.accepted)
        await until { rig.sends.count == 2 }
        await h.flush()
        XCTAssertFalse(h.accepted)
        XCTAssertEqual(calls, 1)
    }

}
