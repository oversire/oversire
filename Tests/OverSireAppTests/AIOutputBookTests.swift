import XCTest
import OverSireCore
import OverSireAI
import OverSireSync
import OverSireTestKit
@testable import OverSireApp

/// The owner app writes the AI results to the synced store. The other app shows them and makes no AI call (OVERSIRE-327).
@MainActor
final class AIOutputBookTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 2_000_000)
    private var root: URL!
    private let hub = FakeStoreHub()

    private struct App {
        let store: SyncedStore
        let writes: StoreWrites
        let book: AIOutputBook
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("ai-outputs-\(UUID().uuidString)")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func app(_ name: String) throws -> App {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let store = SyncedStore(local: LocalStore(dir: dir.appendingPathComponent("store")), replication: hub.replication(), device: name,
                                dir: dir.appendingPathComponent("sync"), cursors: CursorStore(url: dir.appendingPathComponent("cursors.json")),
                                autoSync: false)
        let writes = StoreWrites(store: store)
        let book = AIOutputBook(writes: writes)
        return App(store: store, writes: writes, book: book)
    }

    private func output(_ kind: String, _ subject: String, _ body: JSONValue) -> AIOutput {
        AIOutput(kind: kind, subject: subject, hash: "h", body: body, at: now)
    }

    func testTheOtherAppShowsTheDigestAndKeepsItsDismiss() async throws {
        let owner = try app("mbp"), other = try app("mba")
        let a = CIAssist(path: root.path + "/mbp/ci.json", ai: { nil }), b = CIAssist(path: root.path + "/mba/ci.json", ai: { nil })
        a.outputs = owner.book
        b.outputs = other.book
        owner.book.put(.ciDigest, "today", hash: "2026-12-01", Digest(day: "2026-12-01", facts: ["2 runs failed."]), at: now, keep: 1)
        _ = await Wait.until(timeout: .seconds(1)) { (try? await owner.store.local.all(AIOutput.self).contains(where: { $0.kind == "ci-digest" })) ?? false }
        await owner.store.sync()
        await other.store.sync()
        let got = expectation(forNotification: CIAssist.changed, object: b) { _ in b.digest != nil }
        other.writes.changed(AIOutput.collection)
        await fulfillment(of: [got], timeout: 5)
        XCTAssertEqual(b.digest?.facts, ["2 runs failed."])

        b.dismissDigest()
        other.writes.changed(AIOutput.collection)
        XCTAssertEqual(b.digest?.facts, [], "a dismiss stays on this Mac")
    }

    func testLegacyItemSummaryRecordsAreDeletedOnBothMacs() async throws {
        let owner = try app("mbp"), other = try app("mba")
        let legacy = output("item-summary", "A-1", .object(["gist": .string("Old summary.")]))
        let digest = output("ci-digest", "today", .object(["facts": .array([.string("2 runs failed.")])]))
        try await owner.store.put(legacy)
        try await owner.store.put(digest)

        owner.writes.changed(AIOutput.collection)
        let removed = await Wait.until(timeout: .seconds(1)) {
            let all = (try? await owner.store.local.all(AIOutput.self)) ?? []
            return !all.contains { $0.kind == "item-summary" }
        }
        XCTAssertTrue(removed, "the owner deletes the legacy record")
        let pushed = await Wait.until(timeout: .seconds(1)) {
            await owner.store.sync()
            return await hub.ops().contains { $0.id == legacy.id && $0.op == .delete }
        }
        XCTAssertTrue(pushed, "the delete goes to the hub")
        await other.store.sync()
        other.writes.changed(AIOutput.collection)

        for a in [owner, other] {
            let all = try await a.store.local.all(AIOutput.self)
            XCTAssertFalse(all.contains { $0.kind == "item-summary" }, "no item-summary record")
            XCTAssertTrue(all.contains { $0.kind == "ci-digest" }, "the digest stays")
            XCTAssertTrue(a.book.contains(.ciDigest, "today"))
        }
    }

    func testRemoveItemSummaryCache() throws {
        let dir = root.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cache = dir.appendingPathComponent("summaries.json")
        let other = dir.appendingPathComponent("recaps.json")
        try Data("{}".utf8).write(to: cache)
        try Data("{}".utf8).write(to: other)

        LegacyMigration.removeItemSummaryCache(dir: dir.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cache.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path), "a different file stays")
        LegacyMigration.removeItemSummaryCache(dir: dir.path)
        LegacyMigration.removeItemSummaryCache(dir: root.appendingPathComponent("missing").path)
    }
}
