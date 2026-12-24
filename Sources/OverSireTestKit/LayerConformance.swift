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
        if let rb = rt as? any RunbookRunning, rt.capabilities.contains(.runbooks) { r.merge(await runbooks(rb, repo: repo)) }
        return r
    }

    /// One run of a runbook with a review that finds gaps once: one, check, fix, check, done.
    static func runbooks(_ rt: any RunbookRunning, repo: String) async -> ConformanceReport {
        var r = ConformanceReport()
        let project = ProjectRef(account: AccountID(provider: "plane", id: "conformance"), id: "p1", key: "CONFORMANCE")
        let item = ItemRef(project: project, id: "i2", key: "CONFORMANCE-2", url: URL(string: "https://example.com/CONFORMANCE-2")!)
        let done = " Then run {done}."
        let book = Runbook(id: "conformance", name: "Conformance", steps: [
            RunbookStep(id: "one", name: "One", agent: "claude", prompt: "Work on {key}." + done),
            RunbookStep(id: "check", name: "Check", agent: "claude", prompt: "Check {key}." + done, review: .init(fix: "fix")),
            RunbookStep(id: "fix", name: "Fix", agent: "claude", prompt: "Fix {key}." + done),
        ])
        let start = RunbookStart(item: item, repo: repo, runbook: book, agents: ["claude": AgentLaunchSpec(cli: "claude", profile: "claude")])
        var bad = start
        bad.runbook.steps[0].prompt = "No end."
        do {
            _ = try await rt.startRunbook(bad)
            r.expect(false, "a start of a runbook with problems did not throw")
        } catch let e as RunbookRefusal {
            r.expect(e.problems.contains { $0.step == "one" }, "the refusal does not name the step one: \(e.problems)")
        } catch {
            r.expect(false, "a start of a runbook with problems threw \(error), not a RunbookRefusal")
        }
        guard var run = await r.step("startRunbook", { try await rt.startRunbook(start) }) else { return r }
        r.expect(run.state == .running && run.current == "one", "a new run is \(run.state.rawValue) at \(run.current ?? "no step")")
        let id = run.id
        await r.expectError("a second start for the item", { if case .vendor("409", _) = $0 { true } else { false } }) {
            _ = try await rt.startRunbook(start)
        }
        if let open = await r.step("runbookRuns", { try await rt.runbookRuns(item: item.key, open: true) }) {
            r.expect(open.map(\.id) == [id], "the open runs of the item are \(open.map(\.id))")
        }
        await r.expectError("done of a step that is not current", { if case .vendor("409", _) = $0 { true } else { false } }) {
            _ = try await rt.act(.done(StepDone(verdict: .pass)), step: "check", on: id)
        }
        await r.expectError("the verdict pass for a step that is not a review", { if case .vendor("400", _) = $0 { true } else { false } }) {
            _ = try await rt.act(.done(StepDone(verdict: .pass)), step: "one", on: id)
        }
        let path: [(String, StepDone.Verdict, String?)] = [("one", .done, "check"), ("check", .gaps, "fix"), ("fix", .done, "check"), ("check", .pass, nil)]
        for (step, verdict, next) in path {
            guard let after = await r.step("done \(step) \(verdict.rawValue)", {
                try await rt.act(.done(StepDone(verdict: verdict, note: "conformance")), step: step, on: id)
            }) else { return r }
            run = after
            r.expect(run.current == next, "after \(step) \(verdict.rawValue) the current step is \(run.current ?? "none"), not \(next ?? "none")")
        }
        r.expect(run.state == .done, "the run is \(run.state.rawValue) at the end, not done")
        r.expect(run.rounds(of: "check").map(\.state) == [.gaps, .pass], "the check rounds are \(run.rounds(of: "check").map(\.state.rawValue))")
        if let got = await r.step("runbookRun", { try await rt.runbookRun(id) }) {
            r.expect(got == run, "runbookRun gives another run than the last change")
        }
        await r.expectError("approve of a run that is done", { if case .vendor("409", _) = $0 { true } else { false } }) {
            _ = try await rt.act(.approve, on: id)
        }
        await r.expectError("an unknown run", { $0 == .notFound }) { _ = try await rt.runbookRun("rb_00000000") }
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
