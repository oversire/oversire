import Foundation
import OverSireCore
import OverSireAI

// The runbook actions: the runbooks of the daemon, and the runs on the sessions machine (RunbookBook).
struct RunbookActions {
    let link: ActionLink
    var runtime: () -> (any RunbookRunning)? = { ENV.runtime as? any RunbookRunning }
    var book = RUNBOOKS

    static let id: (String, String) = ("string", "The runbook id, for example full.")
    static let runbook: (String, String) = ("object", "The runbook: {id?, name, steps: [{id?, name, agent, prompt, pauseBefore?, review?: {fix, rounds}}]}.")
    static let rules = "Rules: ids use only a-z, 0-9 and - (a missing id comes from the name). Each step has a name, an agent of runbook.get `agents`, "
        + "and a prompt with {done}. Placeholders: {key} item key, {url} item link, {title}, {item} item id, {workspace} tracker workspace, "
        + "{project} project key, {round} review round, {notes} the notes of the steps before, {worktree} .wt/<key>, {done} the command that ends the step. "
        + "The first step cannot pause before. A review step has review {fix: a later step that is not a review, rounds: 0 to \(Runbook.maxRounds)}; "
        + "a fix step serves one review. Verdicts: a review ends with pass or gaps (gaps runs the fix step, then the review again), "
        + "the other steps with done; blocked pauses the run for the user. The steps get the item and the notes through the tracker."

    var specs: [ActionSpec] {
        definitions + [start, status]
            + RunbookAction.allCases.map(runAction) + [retry, skip, markDone]
    }

    // MARK: Runbooks

    // The daemon runs these actions (OVERSIRE-1277): they have no body.

    private var definitions: [ActionSpec] {
        [ActionSpec(id: "runbook.list", title: "Runbooks", help: "Lists the runbooks: id, name, step names, and the projects that use each one as default.",
                    kind: .read),
         ActionSpec(id: "runbook.get", title: "Runbook", help: "Reads one runbook as JSON, and `agents`: the agent names that a step can use.",
                    kind: .read, input: ActionSpec.args(["id": Self.id], required: ["id"])),
         ActionSpec(id: "runbook.validate", title: "Check runbook", help: "Checks a runbook (JSON) or a saved runbook (id) and lists its problems. "
                        + "`valid` is false only for an error: a warning does not block the start, and each warning names its `fixes` (runbook.fix). " + Self.rules,
                    kind: .read, input: ActionSpec.args(["id": Self.id, "runbook": Self.runbook])),
         ActionSpec(id: "runbook.create", title: "New runbook", help: "Makes a runbook. It refuses a runbook with an error and saves nothing. "
                        + "A runbook with a warning is saved, and the summary names the warnings. " + Self.rules,
                    kind: .change, input: ActionSpec.args(["runbook": Self.runbook], required: ["runbook"])),
         ActionSpec(id: "runbook.update", title: "Change runbook",
                    help: "Changes a runbook. Give `runbook` (the full runbook) or `patch`: a list of {op: add, step, after?} (after: a step id, \"\" for the start; "
                        + "no after: the end), {op: remove, step: id}, {op: move, step: id, after}, {op: set, step: id, name?, agent?, prompt?, pauseBefore?, review?} "
                        + "(review null removes it), {op: rename, name}. It refuses a result with an error and saves nothing. "
                        + "A result with a warning is saved, and the summary names the warnings. " + Self.rules,
                    kind: .change, input: Self.updateInput),
         ActionSpec(id: "runbook.delete", title: "Delete runbook", help: "Deletes a runbook. The projects that use it go back to Ship. "
                        + "It refuses the last runbook, and a runbook of an open run. runbook.undo brings it back.",
                    kind: .outward, input: ActionSpec.args(["id": Self.id], required: ["id"])),
         ActionSpec(id: "runbook.setDefault", title: "Set default runbook", help: "Sets the runbook that a project ships with. `project.setRunbooks` sets the Plan runbook too.",
                    kind: .change, input: ActionSpec.args(["project": ItemActions.project, "id": Self.id], required: ["project", "id"])),
         ActionSpec(id: "runbook.undo", title: "Undo runbook change", help: "Reverts the last runbook change.", kind: .change),
         ActionSpec(id: "runbook.fix", title: "Fix runbook problem",
                    help: "Fixes a problem of a saved runbook in one step. With `step`: fix `pick` (default 0) of the problem of that step, "
                        + "for example Use claude-sonnet for a typo of an agent name, or Make claude-max (opus · max) for the strong agent. "
                        + "With `all`: the first fix of each problem that has one. runbook.validate lists the fixes. Returns {fixed, problems}.",
                    kind: .change, input: ActionSpec.args(["id": Self.id,
                                                           "step": ("string", "A step id. Fix `pick` of the problem of that step."),
                                                           "pick": ("integer", "The index of the fix, from 0. Default 0."),
                                                           "all": ("boolean", "Apply the first fix of each problem that has one.")], required: ["id"])),
         ActionSpec(id: "runbook.restore", title: "Restore default runbooks", help: "Puts back each default runbook that is not in the list.", kind: .change)]
    }

    // MARK: Runs

    private var start: ActionSpec {
        let link = link, runtime = runtime, book = book
        return ActionSpec(id: "runbook.start", title: "Run runbook", help: "Starts a runbook run on the item, on the sessions machine. "
                            + "`id`: the runbook (default: the default of the project). `at`: the first step; the steps before are skipped.",
                          kind: .outward,
                          input: ActionSpec.args(["key": ItemActions.key, "id": Self.id, "at": ("string", "A step id."),
                                                  "in": ("string", "tab or workspace. Empty: the project setting.")], required: ["key"]),
                          capability: .runbooks) { a in
            typealias Picked = (book: Runbook, item: Item, snap: ProjectSnapshot)
            let picked: Result<Picked, ActionError> = await link.main(.failure(ActionError("The app is closing."))) { d, done in
                guard let key = a.string("key")?.uppercased(), let f = d.projectStore.item(key: key) else {
                    done(.failure(ActionError("OverSire has no loaded item \(a.string("key") ?? "")."))); return
                }
                if let r = book.run(for: key), r.state.isOpen {
                    done(.failure(ActionError("\(key) has an open run of \(r.runbook.name). Stop it first."))); return
                }
                let id = a.string("id")
                guard let b = id.map({ Self.find($0) }) ?? PROJECTS_CFG.runbook(for: f.snap.summary.identifier) else {
                    done(.failure(ActionError(Self.unknown(id).summary))); return
                }
                if let at = a.string("at"), b.step(at) == nil { done(.failure(ActionError("\(b.name) has no step \(at)."))); return }
                done(.success((b, f.item, f.snap)))
            }
            guard case .success(let p) = picked else {
                if case .failure(let e) = picked { return .notAllowed(e.text) }
                return .failed("The app is closing.")
            }
            let place: SessionPlace?
            switch SessionTab.place(a.string("in")) {
            case .success(let v): place = v
            case .failure(let e): return .failed(e.message)
            }
            var starter = RunbookStarter()
            starter.runtime = runtime
            do {
                let r = try await starter.start(p.book, item: p.item, in: p.snap.summary, at: a.string("at"), place: place, snap: p.snap)
                await link.run { _, done in book.apply(r); done(.ok(summary: "")) }
                return .ok(summary: Self.line(r), data: r.brief)
            } catch { return .failed(Self.why(error)) }
        }
    }

    private var status: ActionSpec {
        let link = link, runtime = runtime, book = book
        return ActionSpec(id: "runbook.status", title: "Runbook run", help: "Reads the last runbook run of an item: its state, the current step, and each step with its rounds, verdict and note.",
                          kind: .read, input: ActionSpec.args(["key": ItemActions.key], required: ["key"]), capability: .runbooks) { a in
            guard let key = a.string("key")?.uppercased(), !key.isEmpty else { return .notAllowed("Give the key of an item, for example OVERSIRE-12.") }
            if let rt = runtime(), let r = (try? await rt.runbookRuns(item: key, open: false))?.max(by: { $0.started < $1.started }) {
                await link.run { _, done in book.apply(r); done(.ok(summary: "")) }
            }
            return await link.run { _, done in
                guard let r = book.run(for: key) else { done(.notAllowed("\(key) has no runbook run.")); return }
                done(.ok(summary: Self.line(r), data: r.brief))
            }
        }
    }

    private func runAction(_ act: RunbookAction) -> ActionSpec {
        let (title, help, kind): (String, String, ActionKind) = switch act {
        case .approve: ("Approve step", "Approves the gate of the run of the item: the step that waits starts.", .change)
        case .pause: ("Pause runbook", "Pauses the run of the item. The live step goes on; the next step does not start.", .change)
        case .resume: ("Resume runbook", "Resumes a paused run. After the round limit it runs one more fix and review round.", .change)
        case .stop: ("Stop runbook", "Stops the run of the item for good. The live step session stays open.", .outward)
        }
        return runSpec("runbook.\(act.rawValue)", title, help, kind) { _, rt, r, _ in try await rt.act(act, on: r.id) }
    }

    private var retry: ActionSpec {
        runSpec("runbook.retry", "Retry step", "Runs the step again in a new session. `step`: default the current step.", .change, step: true) { _, rt, r, s in
            try await rt.act(.retry, step: s, on: r.id)
        }
    }

    private var skip: ActionSpec {
        runSpec("runbook.skip", "Skip step", "Skips the step and goes on with the next one. `step`: default the current step.", .change, step: true) { _, rt, r, s in
            try await rt.act(.skip, step: s, on: r.id)
        }
    }

    private var markDone: ActionSpec {
        runSpec("runbook.markDone", "Mark step done", "Ends the step for the agent, as `oversire step done` does. `verdict`: pass or gaps for a review, "
                + "done for the other steps, blocked to pause the run. `note`: one line.", .change, step: true,
                extra: ["verdict": ("string", "pass, gaps, done or blocked."), "note": ("string", "One line.")]) { a, rt, r, s in
            let review = r.runbook.step(s)?.review != nil
            let word = a.string("verdict")?.lowercased() ?? (review ? "" : "done")
            guard let v = StepDone.Verdict(rawValue: word), v != .skipped else {
                throw ActionError(review ? "Give the verdict of the review: pass, gaps or blocked." : "The verdict must be done or blocked.")
            }
            if review ? v == .done : [.pass, .gaps].contains(v) {
                throw ActionError(review ? "A review ends with pass, gaps or blocked." : "Only a review ends with pass or gaps.")
            }
            return try await rt.act(.done(StepDone(verdict: v, note: a.string("note"))), step: s, on: r.id)
        }
    }

    /// An action on the open run of the `key` item. `step`: the action takes a step, default the current one.
    private func runSpec(_ id: String, _ title: String, _ help: String, _ kind: ActionKind, step: Bool = false,
                         extra: [String: (String, String)] = [:],
                         _ body: @escaping @Sendable (ActionArgs, any RunbookRunning, RunbookRun, String) async throws -> RunbookRun) -> ActionSpec {
        let link = link, runtime = runtime, book = book
        var props: [String: (String, String)] = ["key": ItemActions.key]
        if step { props["step"] = ("string", "A step id. Default: the current step.") }
        props.merge(extra) { a, _ in a }
        return ActionSpec(id: id, title: title, help: help, kind: kind, input: ActionSpec.args(props, required: ["key"]), capability: .runbooks) { a in
            guard let key = a.string("key")?.uppercased(), !key.isEmpty else { return .notAllowed("Give the key of an item, for example OVERSIRE-12.") }
            let run: RunbookRun? = await link.main(nil) { _, done in done(book.run(for: key)) }
            guard let r = run, r.state.isOpen else { return .notAllowed("\(key) has no open runbook run.") }
            guard let rt = runtime(), rt.capabilities.contains(.runbooks) else { return .notAllowed(SessionStartError.noRunbooks.localizedDescription) }
            let s = a.string("step") ?? r.current ?? ""
            if step, r.runbook.step(s) == nil { return .notAllowed("\(r.runbook.name) has no step \(s.isEmpty ? "that runs now" : s).") }
            do {
                let next = try await body(a, rt, r, s)
                await link.run { _, done in book.apply(next); done(.ok(summary: "")) }
                return .ok(summary: Self.line(next), data: next.brief)
            } catch let e as ActionError {
                return .notAllowed(e.text)
            } catch { return .failed(Self.why(error)) }
        }
    }

    // MARK: Parts

    /// The patch ops are objects, not the string items of ActionSpec.args.
    private static var updateInput: JSONValue {
        var o = ActionSpec.args(["id": id, "runbook": runbook, "patch": ("array", "The changes, in order.")], required: ["id"]).object ?? [:]
        var props = o["properties"]?.object ?? [:]
        var patch = props["patch"]?.object ?? [:]
        patch["items"] = .object(["type": .string("object")])
        props["patch"] = .object(patch)
        o["properties"] = .object(props)
        return .object(o)
    }

    private static func find(_ id: String?) -> Runbook? { id.flatMap { PROJECTS_CFG.runtime.runbook($0.lowercased()) } }

    static func unknown(_ id: String?) -> ActionResult {
        .notAllowed("There is no runbook \(id ?? ""). The runbooks: \(PROJECTS_CFG.runtime.runbooks.map(\.id).joined(separator: ", ")).")
    }

    /// "Ship on OVERSIRE-349: Implement (step 1 of 3), working."
    static func line(_ r: RunbookRun) -> String {
        let step = r.current.flatMap(r.runbook.step).map { s in " \(s.name) (step \(r.position ?? 0) of \(r.runbook.steps.count))," } ?? ""
        let state = r.current.flatMap(r.last)?.state.rawValue
        let word = r.state == .running ? state ?? "running" : r.state == .gate ? "waits for your approval" : r.state.rawValue
        return "\(r.runbook.name) on \(r.item.key):\(step) \(word)." + (r.reason.map { " \($0)" } ?? "")
    }

    static func why(_ e: Error) -> String {
        switch e {
        case let r as RunbookRefusal: return ([r.message] + r.problems.map { "! \($0.text)" }).joined(separator: "\n")
        case let p as ProviderError: return p.message
        case let d as DecodingError:
            switch d {
            case .keyNotFound(let k, let c): return "The runbook has no \((c.codingPath.map(\.stringValue) + [k.stringValue]).joined(separator: "."))."
            case .typeMismatch(_, let c), .valueNotFound(_, let c), .dataCorrupted(let c):
                return "The runbook JSON is not valid at \(c.codingPath.map(\.stringValue).joined(separator: "."))."
            @unknown default: return "The runbook JSON is not valid."
            }
        case let a as ActionError: return a.text
        default: return e.localizedDescription
        }
    }
}

extension RunbookActions {
    /// Why `b` cannot go: the last runbook, or a runbook of an open run or of a queue entry. The editor asks the same.
    static func deleteRefusal(_ b: Runbook, book: RunbookBook, queue: WorkQueue) -> String? {
        guard PROJECTS_CFG.runtime.runbooks.count > 1 else { return "\(b.name) is the last runbook." }
        if let r = book.open.first(where: { $0.runbook.id == b.id }) { return "\(r.item.key) has an open run of \(b.name). Stop the run first." }
        if let e = queue.lanes.flatMap(\.entries).first(where: { $0.runbook == b.id }) { return "\(e.key) waits in the queue with \(b.name)." }
        return nil
    }
}

/// A refusal with a reason for the user.
struct ActionError: Error, Sendable {
    let text: String
    init(_ text: String) { self.text = text }
}

extension RunbookRun {
    /// The compact JSON of runbook.status: no prompts, no launch specs.
    var brief: JSONValue {
        var o: [String: JSONValue] = ["id": .string(id.rawValue), "key": .string(item.key), "runbook": .string(runbook.name),
                                      "state": .string(state.rawValue), "machine": .string(machine.rawValue)]
        if let current { o["current"] = .string(current) }
        if let reason { o["reason"] = .string(reason) }
        o["steps"] = .array(runbook.steps.map { s in
            var x: [String: JSONValue] = ["id": .string(s.id), "name": .string(s.name), "agent": .string(s.agent)]
            let rounds = self.rounds(of: s.id)
            x["state"] = .string(rounds.last?.state.rawValue ?? "waits")
            if rounds.count > 1 { x["rounds"] = .int(rounds.count) }
            if let n = rounds.last?.note { x["note"] = .string(n) }
            if let a = rounds.last?.started { x["minutes"] = .int(Int(((rounds.last?.ended ?? Date()).timeIntervalSince(a)) / 60)) }
            return .object(x)
        })
        return .object(o)
    }
}
