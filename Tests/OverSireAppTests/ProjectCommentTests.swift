import XCTest
import OverSireCore
@testable import OverSireApp

/// A client reads the comments from the home, and the diff gives the comment news (OVERSIRE-464, OVERSIRE-528).
final class ProjectCommentTests: XCTestCase {
    /// A tracker with comments that the test sets. It logs each comment call.
    final class CommentTracker: Tracker, @unchecked Sendable {
        let id: ProviderID = "comment"
        let account: AccountID
        let capabilities: Set<Capability> = []
        let pollPolicy = PollPolicy(minInterval: .seconds(60), requestsPerHour: 60)
        let keyFormat = KeyFormat.projectDash

        private let lock = NSLock()
        private var answers: [String: [Comment]] = [:]
        private var calls: [(item: String, lane: CallPriority)] = []
        var limited = false

        init(workspace: String = "ws") { account = AccountID(provider: "comment", id: workspace) }

        func setComments(_ item: String, _ list: [Comment]) { lock.withLock { answers[item] = list } }
        /// The ids of the items whose comments were read, in call order.
        var read: [String] { lock.withLock { calls.map(\.item) } }
        var lanes: [CallPriority] { lock.withLock { calls.map(\.lane) } }

        func probe() async throws -> Identity { Identity(person: PersonRef(id: "u1", name: "me")) }
        func poll(since: Cursor?) async throws -> EventPage { EventPage(events: [], cursor: Cursor(rawValue: "0")) }
        func projects() async throws -> [ProjectSummary] { [] }
        func statuses(_ p: ProjectRef) async throws -> [StatusOption] { [] }
        func items(_ p: ProjectRef, since: Date?, limit: Int) async throws -> [Item] { [] }
        func detail(_ i: ItemRef) async throws -> ItemDetail { throw ProviderError.notFound }
        func comments(_ i: ItemRef) async throws -> [Comment] {
            lock.withLock { calls.append((i.id, CallPriority.current)) }
            if lock.withLock({ limited }) { throw ProviderError.rateLimited(retryAfter: .seconds(5)) }
            return lock.withLock { answers[i.id] ?? [] }
        }
        func create(_ d: ItemDraft, in p: ProjectRef) async throws -> ItemRef { throw ProviderError.notFound }
        func update(_ i: ItemRef, _ patch: ItemPatch) async throws {}
        func comment(_ i: ItemRef, markdown: String) async throws {}
    }

    final class Directory: TrackerDirectory {
        let t: any Tracker
        init(_ t: any Tracker) { self.t = t }
        var trackerIds: [String] { [t.account.id] }
        func tracker(_ id: String) -> (any Tracker)? { id == t.account.id ? t : nil }
    }

    private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    private let tracker = CommentTracker()

    private func store() throws -> ProjectStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comments-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return ProjectStore(trackers: Directory(tracker), notifier: ProjectNotifier(),
                            statePath: dir.path + "/state.json", activityPath: dir.path + "/activity.jsonl")
    }

    private func item(_ id: String, at: Date, mine: Bool = true, status: String = "s1", body: String? = nil) -> Item {
        var i = Item(id: id, key: "P1-\(id)", title: "Item \(id)", url: "https://x/P1-\(id)", statusOptionId: status, fields: [:],
                     assignees: mine ? ["me"] : ["bob"], labels: [], author: mine ? "me" : "bob", updatedBy: nil, updatedAt: at, activityAt: at,
                     commentCount: 0, lastComment: nil, mentionsMe: false)
        i.body = body
        return i
    }

    private func comment(_ id: String, at: Date, body: String = "Hello") -> Comment {
        Comment(id: id, author: "ada", createdAt: at, url: "https://x/c/\(id)", body: body)
    }

    private func snap(_ items: [Item], fetchedAt: Date) -> ProjectSnapshot {
        let ref = ProjectRef(account: tracker.account, id: "p1", key: "P1")
        let summary = ProjectSummary(ref: ref, identifier: "P1", title: "Project p1", url: "https://x/p1", closed: false)
        return ProjectSnapshot(summary: summary, statusOptions: [], items: items, fetchedAt: fetchedAt, me: "me")
    }

    // OVERSIRE-528
    func testRemoteCommentsOnClient() async throws {
        final class Seen: @unchecked Sendable { var calls: [(String, JSONValue)] = [] }
        let seen = Seen()
        let s = try store()
        let answer = try MirrorCodec.body(MirrorRows(rows: [comment("c1", at: t0, body: "From mbp")]))
        await MainActor.run {
            s.remote = { what, args in seen.calls.append((what, args)); return answer }
        }
        let r: Result<[Comment], ProviderError> = await withCheckedContinuation { c in
            DispatchQueue.main.async { s.comments(key: "P1-a") { c.resume(returning: $0) } }
        }
        XCTAssertEqual(try r.get().map(\.body), ["From mbp"])
        XCTAssertEqual(seen.calls.map(\.0), ["comments"])
        XCTAssertEqual(seen.calls.first?.1["item"], .string("P1-a"))
        XCTAssertEqual(tracker.read, [], "a client asks no tracker")
    }

    func testRemoteFailureGivesAFailure() async throws {
        let s = try store()
        await MainActor.run { s.remote = { _, _ in throw ProviderError.vendor(code: "503", message: "The OverSire app on mbp is not open.") } }
        let r: Result<[Comment], ProviderError> = await withCheckedContinuation { c in
            DispatchQueue.main.async { s.comments(key: "P1-a") { c.resume(returning: $0) } }
        }
        guard case .failure(let e) = r else { return XCTFail("no failure") }
        XCTAssertEqual(e.message, "The OverSire app on mbp is not open.")
    }

    // MARK: Diff rule

    func testDiffUsesTheCommentStamp() {
        let t1 = t0 + 100, t2 = t0 + 200, t3 = t0 + 300
        var prev = item("i1", at: t1)
        prev.commentsAt = t1
        var new = item("i1", at: t3)
        new.lastComment = comment("c1", at: t2)
        new.commentCount = 1
        new.commentsAt = t3
        let old = snap([prev], fetchedAt: t3)
        let changes = ProjectStore.diff(old, snap([new], fetchedAt: t3)).map(\.1)
        XCTAssertEqual(changes, [.comments(new: 1, last: comment("c1", at: t2))], "t1 < comment < old.fetchedAt")

        new.lastComment = comment("c0", at: t0)
        XCTAssertTrue(ProjectStore.diff(old, snap([new], fetchedAt: t3)).isEmpty, "a comment before the stamp is not news")

        var plain = prev
        plain.commentsAt = nil
        new.lastComment = comment("c2", at: t2)
        XCTAssertTrue(ProjectStore.diff(snap([plain], fetchedAt: t3), snap([new], fetchedAt: t3)).isEmpty,
                      "with no stamp, an old comment that loads late is quiet")
    }
}
