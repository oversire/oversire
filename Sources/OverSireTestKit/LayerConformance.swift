import Foundation
import OverSireCore
import OverSireSync

public enum RuntimeConformance {
    /// Launches one session, then uses SessionIO and Revealing when the runtime has them.
    /// `events` reads the event rows of an item: the rows of the launch must follow the catalog.
    public static func run(repo: String, events: (@Sendable (Event.Query) async throws -> Event.Page)? = nil,
                           make: @Sendable () async throws -> any AgentRuntime) async -> ConformanceReport {
        var r = ConformanceReport()
        guard let rt = await r.step("make", make) else { return r }
        if let envs = await r.step("environments", { try await rt.environments() }) {
            r.expect(!envs.isEmpty, "no environment")
        }
        _ = await r.step("repos", { try await rt.repos(in: nil) })
        let req = LaunchRequest(repo: repo, name: "CONFORMANCE-1", agent: .claude, prompt: "Say hello.")
        guard let l = await r.step("launch", { try await rt.launch(req) }) else { return r }
        if let ws = await r.step("workspaces", { try await rt.workspaces() }) {
            r.expect(ws.contains { $0.id == l.card }, "workspaces does not list the card \(l.card)")
        }
        let w = WorkspaceRef(account: rt.account, id: l.card)
        guard let sessions = await r.step("sessions", { try await rt.sessions(w) }) else { return r }
        guard let s = sessions.first(where: { $0.ref.id == l.handle })?.ref else {
            r.expect(false, "sessions does not list the handle \(l.handle)")
            return r
        }
        if let events, let page = await r.step("events", { try await events(Event.Query(item: "CONFORMANCE-1")) }) {
            r.expect(page.events.contains { $0.kind == .sessionStarted }, "the launch gives no session.started row")
            r.expectEvents(page.events.map(\.draft), "runtime")
        }
        if let io = rt as? any SessionIO {
            _ = await r.step("send", { try await io.send(s, text: "Conformance input") })
            if let lines = await r.step("tail", { try await io.tail(s, lines: 3) }) {
                r.expect(lines.count <= 3, "tail gave \(lines.count) lines for 3")
            }
        }
        if let rv = rt as? any Revealing {
            _ = await r.step("reveal", { try await rv.reveal(s) })
        }
        if let hf = rt as? any HostFileWriting {
            let file = HostFile(name: "conformance.txt", data: Data("hello".utf8))
            if let paths = await r.step("writeFiles", { try await hf.writeFiles([file], workspacePath: repo, dir: "/tmp/oversire/conformance") { _, _ in } }) {
                r.expect(paths.count == 1, "writeFiles gave \(paths.count) paths for 1 file")
            }
        }
        if let io = rt as? any SessionIO {
            _ = await r.step("close", { try await io.close(s) })
        }
        if let rm = rt as? any WorkspaceRemoving, let ws = try? await rt.workspaces(), let card = ws.first(where: { $0.id == l.card }) {
            r.expect(card.kind != .main, "the launch card \(l.card) is a main checkout")
            _ = await r.step("remove", { try await rm.remove(card, force: true, runHooks: false) })
            if let after = await r.step("workspaces after remove", { try await rt.workspaces() }) {
                r.expect(!after.contains { $0.id == l.card }, "workspaces still lists the removed card \(l.card)")
            }
        }
        return r
    }

}

public enum QuestionChannelConformance {
    /// Reads the open questions of `sessions` twice, answers the first answerable one twice,
    /// and checks the form questions and the questions that are not answerable. The channel must have at least one answerable question.
    public static func run(sessions: [SessionRef], make: @Sendable () async throws -> any QuestionChannel) async -> ConformanceReport {
        var r = ConformanceReport()
        guard let ch = await r.step("make", make) else { return r }
        r.merge(ProviderConformance.capabilities(ch))
        r.expect(ch.capabilities.contains(.questions), "a QuestionChannel needs the capability questions")
        guard let first = await r.step("openQuestions", { try await ch.openQuestions(in: sessions) }),
              let second = await r.step("openQuestions again", { try await ch.openQuestions(in: sessions) }) else { return r }
        r.expect(first.map(\.id) == second.map(\.id), "two reads give other ids: \(first.map(\.id)) and \(second.map(\.id))")
        r.expect(Set(first.map(\.id)).count == first.count, "a read has two questions with the same id")
        for q in first {
            r.expect(sessions.contains(q.session), "question \(q.id) is for a session that was not asked for")
            r.expect(!q.items.isEmpty, "question \(q.id) has no items")
        }

        for q in first where q.via == .form {
            r.expect(q.answerable, "form question \(q.id) is not answerable")
        }
        for q in first where !q.answerable {
            do {
                _ = try await ch.answer(q, answer(for: q))
                r.expect(false, "answer on question \(q.id) that is not answerable did not throw")
            } catch let e as QuestionError {
                r.expect(e == .notAnswerable, "answer on question \(q.id) threw \(e)")
            } catch {
                r.expect(false, "answer on question \(q.id) threw \(error), not QuestionError.notAnswerable")
            }
        }

        guard let q = first.first(where: \.answerable) else {
            r.expect(false, "no answerable question to test")
            return r
        }
        let a = answer(for: q)
        r.expect((try? q.validate(a)) != nil, "the sample answer does not fit question \(q.id)")
        if let res = await r.step("answer", { try await ch.answer(q, a) }) {
            r.expect(res == .sent, "answer gave \(res), not sent")
        }
        if let res = await r.step("answer again", { try await ch.answer(q, a) }) {
            r.expect(res == .sent || res == .alreadyAnswered, "a repeated answer gave \(res)")
        }
        if let after = await r.step("openQuestions after the answer", { try await ch.openQuestions(in: sessions) }) {
            r.expect(!after.contains { $0.id == q.id }, "question \(q.id) is still open after the answer")
        }
        let missing = SessionQuestion(id: QuestionID(rawValue: q.id.rawValue + "-missing"), session: q.session, origin: q.origin,
                                      items: q.items, via: q.via, askedAt: q.askedAt)
        if let res = await r.step("answer a question that is not open", { try await ch.answer(missing, answer(for: missing)) }) {
            r.expect(res == .alreadyAnswered || res == .gone, "answer on a question that is not open gave \(res)")
        }
        return r
    }

    /// A valid answer: the first option of each item, or a short text.
    public static func answer(for q: SessionQuestion) -> QuestionAnswer {
        QuestionAnswer(question: q.id, items: q.items.map { i in
            if let o = i.options.first { return QuestionAnswer.Item(id: i.id, choices: [o.label]) }
            return QuestionAnswer.Item(id: i.id, other: "Conformance answer")
        })
    }
}
