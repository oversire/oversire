import XCTest
import OverSireCore
@testable import OverSireTestKit

final class FakeConformanceTests: XCTestCase {
    func testFakesPassProviderConformance() async {
        let tracker = await ProviderConformance.run { s in
            let t = FakeTracker()
            _ = try await t.create(ItemDraft(title: "Seed"), in: t.project)
            if s == .unauthorized { t.base.fail(.unauthorized) }
            return t
        }
        XCTAssertTrue(tracker.passed, tracker.description)
        let host = await ProviderConformance.run { s in
            let h = FakeCodeHost()
            if s == .unauthorized { h.base.fail(.unauthorized) }
            return h
        }
        XCTAssertTrue(host.passed, host.description)
        let ci = await ProviderConformance.run { s in
            let c = FakeCI()
            if s == .unauthorized { c.base.fail(.unauthorized) }
            return c
        }
        XCTAssertTrue(ci.passed, ci.description)
        let rt = await ProviderConformance.run { s in
            let r = FakeRuntime()
            if s == .unauthorized { r.base.fail(.unauthorized) }
            return r
        }
        XCTAssertTrue(rt.passed, rt.description)
    }

    func testFakeTrackerListsItsUploads() async throws {
        let t = FakeTracker()
        let ref = try await t.create(ItemDraft(title: "Shots"), in: t.project)
        _ = try await t.attach(AttachmentUpload(name: "a.png", mimeType: "image/png", data: Data([1, 2])), to: ref)
        _ = try await t.attach(AttachmentUpload(name: "b.pdf", mimeType: "application/pdf", data: Data([3])), to: ref)
        let list = try await t.attachments(of: ref)
        XCTAssertEqual(list.map(\.name), ["a.png", "b.pdf"])
        XCTAssertEqual(list.map(\.isImage), [true, false])
    }

    func testFakeRuntimePassesItsSuite() async {
        let rt = await RuntimeConformance.run(repo: "/fake/app") { FakeRuntime() }
        XCTAssertTrue(rt.passed, rt.description)
    }

    func testBrokenFakesFail() async {
        let logs = ProviderConformance.capabilities(FakeCodeHost(capabilities: [.changeActions, .deleteBranch, .openChange, .changeFiles, .logs]))
        XCTAssertEqual(logs.problems, ["capability logs needs LogReading"])
        let dispatch = ProviderConformance.capabilities(FakeCodeHost(capabilities: [.changeActions, .deleteBranch, .openChange, .changeFiles, .dispatch]))
        XCTAssertEqual(dispatch.problems, ["capability dispatch needs Dispatching"])
        let files = ProviderConformance.capabilities(FakeCodeHost(capabilities: [.changeActions, .deleteBranch, .openChange]))
        XCTAssertEqual(files.problems, ["ChangeFilesReading needs the capability changeFiles"])
        let mute = ProviderConformance.capabilities(FakeRuntime(capabilities: []))
        XCTAssertEqual(Set(mute.problems), ["SessionIO needs the capability sessionInput", "SessionIO needs the capability sessionTail",
                                            "Revealing needs the capability reveal", "HostFileWriting needs the capability hostFiles",
                                            "SessionHistoryReading needs the capability sessionHistory",
                                            "WorkspaceRemoving needs the capability removeWorkspace",
                                            "RunbookRunning needs the capability runbooks"])
        let tailOnly = ProviderConformance.capabilities(FakeRuntime(capabilities: [.sessionTail, .reveal, .hostFiles, .sessionHistory, .removeWorkspace, .runbooks]))
        XCTAssertTrue(tailOnly.passed, "one SessionIO capability is enough: \(tailOnly)")

        // A fake that accepts any token.
        let open = await ProviderConformance.run { _ in FakeCI() }
        XCTAssertEqual(open.problems, ["probe with a refused token did not throw", "poll with a refused token did not throw"])
    }

    func testEpicConflictFlag() async throws {
        let t = FakeTracker()
        let i1 = try await t.create(ItemDraft(title: "One"), in: t.project)
        let a = try await t.createEpic(EpicDraft(title: "A"), in: t.project)
        let b = try await t.createEpic(EpicDraft(title: "B"), in: t.project)
        t.putInEpics(i1.id, [a.id, b.id])
        var item = try await t.items(t.project, since: nil, limit: 10)[0]
        XCTAssertEqual(item.epicId, a.id)
        XCTAssertEqual(item.otherEpicIds, [b.id])
        try await t.setEpic(b.id, for: i1)
        item = try await t.items(t.project, since: nil, limit: 10)[0]
        XCTAssertEqual(item.epicId, b.id)
        XCTAssertNil(item.otherEpicIds)
        do {
            try await t.setEpic("nope", for: i1)
            XCTFail("an unknown epic must throw")
        } catch { XCTAssertEqual(error as? ProviderError, .notFound) }
    }

    func testCapabilityNeedsEpicUpdating() {
        let r = ProviderConformance.capabilities(FakeCodeHost(capabilities: [.epicHealth]))
        XCTAssertTrue(r.problems.contains("capability epicHealth needs EpicUpdating"), r.description)
        XCTAssertTrue(ProviderConformance.capabilities(FakeTracker()).passed)
    }

    func testCapabilityNeedsEpicTracking() {
        let r = ProviderConformance.capabilities(FakeCodeHost(capabilities: [.epics]))
        XCTAssertTrue(r.problems.contains("capability epics needs EpicTracking"), r.description)
        XCTAssertTrue(ProviderConformance.capabilities(FakeTracker()).passed)
    }

    func testCapabilityNeedsRuntimeAgentListing() {
        let r = ProviderConformance.capabilities(FakeRuntime(capabilities: [.agentKinds]))
        XCTAssertTrue(r.problems.contains("capability agentKinds needs RuntimeAgentListing"), r.description)
        XCTAssertTrue(ProviderConformance.capabilities(FakeRuntime()).passed)
    }

    func testFakeQuestionChannelPassesItsSuite() async {
        let r = await QuestionChannelConformance.run(sessions: [FakeQuestionChannel().session("s1")]) {
            let ch = FakeQuestionChannel()
            for (id, via) in [("1", SessionQuestion.Via.turn), ("2", .form)] {
                ch.ask(SessionQuestion(id: QuestionID(rawValue: "fake:\(id)"), session: ch.session("s1"), origin: .session,
                                       items: [QuestionItem(id: "q1", text: "Which?", kind: .multi, options: [.init(label: "A")])],
                                       via: via, askedAt: Date(timeIntervalSince1970: 1)))
            }
            return ch
        }
        XCTAssertTrue(r.passed, r.description)
        let empty = await QuestionChannelConformance.run(sessions: []) { FakeQuestionChannel() }
        XCTAssertEqual(empty.problems, ["no answerable question to test"])
    }

    func testPollGivesEachEventOnce() async throws {
        let t = FakeTracker()
        let ref = try await t.create(ItemDraft(title: "A"), in: t.project)
        let first = try await t.poll(since: nil)
        try await t.comment(ref, markdown: "hi")
        let next = try await t.poll(since: first.cursor)
        XCTAssertEqual(first.events.map(\.action), ["created"])
        XCTAssertEqual(next.events.map(\.kind), [.comment])
        let none = try await t.poll(since: next.cursor)
        XCTAssertTrue(none.events.isEmpty)
    }

    func testMemoryStore() async throws {
        let store = MemoryStore()
        let stream = await store.changes()
        try await store.put(Pin(id: "p1", subject: .project(FakeTracker().project), at: Date(timeIntervalSince1970: 1)))
        try await store.delete(Pin.self, id: "p1")
        let all = try await store.all(Pin.self)
        XCTAssertEqual(all, [])
        var seen: [Bool] = []
        for await c in stream {
            seen.append(c.deleted)
            if seen.count == 2 { break }
        }
        XCTAssertEqual(seen, [false, true])
    }
}
