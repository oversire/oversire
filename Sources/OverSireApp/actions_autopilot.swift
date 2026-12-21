import Foundation
import OverSireCore
import OverSireAssistant

// The autopilot actions (OVERSIRE-1100): the switch of each project, through QueuePilot. A person turns autopilot on at
// once. An agent gets a question (AutopilotAsks) unless "Let agents" is on for the project. Off, pause, resume and the
// global pause need no confirm.
struct AutopilotActions {
    let link: ActionLink
    /// The asks of the agents. The app has one book; a test gives its own.
    var asks: () -> AutopilotAsks = { AUTOPILOT_ASKS }
    var now: () -> Date = Date.init

    private static let project = ("string", "The project identifier. Optional.")
    private static let dirs = ("array", "Folders of the caller. The workspace folder that holds one of them picks the project.")
    private static let epic = ("string", "The id or the key of an epic: autopilot takes its ready items. Not with keys.")
    private static let keys = ("array", "The keys of the items that autopilot takes. Not with epic.")
    private static let plans = ("string", "auto: a plan that passes its review goes on to Ship. review: it stops for you.")
    private static let pause = ("string", "How long: 1h to 72h, 1d to 7d, until HH:MM, until tomorrow, or until mon to sun.")
    private static let both = "Give --epic or --keys, not both."

    var specs: [ActionSpec] {
        let link = link, asks = asks, now = now
        return [
            ActionSpec(id: "autopilot.get", title: "Autopilot status",
                       help: "Gives the Autopilot switch of a project and what runs: on, paused until a time, or off. Give `project`, or `dirs` (folders) to find the project. "
                           + "Returns AutopilotStatus.",
                       kind: .read, input: ActionSpec.args(["project": Self.project, "dirs": Self.dirs])) { a in
                await link.run { d, done in
                    guard let p = Self.project(a, d) else { done(.notAllowed(Self.noProject(a))); return }
                    let st = Self.status(d, p)
                    done(Self.ok(Self.line(st, until: st.until.map { d.pilot.when($0, now: now()) } ?? ""), st))
                }
            },
            ActionSpec(id: "autopilot.preview", title: "Autopilot dry run",
                       help: "Gives what autopilot does in a project when it is on: the items that start first, the runbooks, the merge rule and the stop rules. "
                           + "It changes nothing. `slots`, `epic`, `keys` and `plans` are those of autopilot.set. Give `project`, or `dirs` (folders) to find the project. "
                           + "Returns AutopilotPreview.",
                       kind: .read,
                       input: ActionSpec.args(["project": Self.project, "dirs": Self.dirs, "slots": ("integer", "1 to 4."), "epic": Self.epic, "keys": Self.keys,
                                               "plans": Self.plans])) { a in
                await link.run { d, done in
                    guard let p = Self.project(a, d) else { done(.notAllowed(Self.noProject(a))); return }
                    let options: QueueAutopilotOptions
                    switch Self.options(a, d) {
                    case .failure(let r): done(.notAllowed(r.text)); return
                    case .success(let o): options = o
                    }
                    let pv = d.pilot.preview(p, options: options)
                    let ready = pv.order.count + (pv.moreReady ?? 0)
                    var summary = "Dry run for \(Self.title(pv.name, pv.project)): \(pv.slots) slot\(pv.slots == 1 ? "" : "s"), \(ready) ready item\(ready == 1 ? "" : "s") now."
                    if let r = pv.refusal { summary += " Autopilot does not turn on: \(r)" }
                    done(Self.ok(summary, pv))
                }
            },
            ActionSpec(id: "autopilot.set", title: "Turn autopilot on or off",
                       help: "Turns autopilot on or off for a project. On: it plans, ships, merges on this Mac and sets Done, in `slots` (1 to 4); it never pushes. "
                           + "A person turns it on at once. An agent gets a question in the app, unless the project lets agents do it: the call then waits for the answer. "
                           + "`epic` or `keys` limit the items, `plans` says what a passed plan does. Give `project`, or `dirs` (folders) to find the project. Returns AutopilotStatus.",
                       kind: .outward,
                       input: ActionSpec.args(["project": Self.project, "dirs": Self.dirs, "on": ("boolean", "True: turn autopilot on. False: turn it off."),
                                               "slots": ("integer", "1 to 4. The other args apply with on."), "epic": Self.epic, "keys": Self.keys, "plans": Self.plans],
                                              required: ["on"])) { a in
                await link.run { d, done in
                    guard let p = Self.project(a, d) else { done(.notAllowed(Self.noProject(a))); return }
                    let pilot = d.pilot, actor = a.caller.actor, name = Self.title(p.title, p.identifier)
                    guard let on = a.bool("on") else { done(.notAllowed("Give on: true or false.")); return }
                    let options: QueueAutopilotOptions
                    switch Self.options(a, d) {
                    case .failure(let r): done(.notAllowed(r.text)); return
                    case .success(let o): options = o
                    }
                    guard on else {
                        let was = pilot.turnOff(p, by: actor)
                        done(Self.ok("Autopilot of \(name) \(was ? "is" : "was") off.", Self.status(d, p)))
                        return
                    }
                    if let r = pilot.refusal(p) { done(.notAllowed(r.text)); return }
                    let turnsOn = { (summary: String) in done(Self.ok(summary, Self.status(d, p))) }
                    // The confirm rule: a person turns autopilot on at once. An agent asks you, unless the project lets agents do it.
                    guard actor.type == .agent, pilot.setting(p.ref.storeKey)?.agentsMay != true else {
                        switch pilot.turnOn(p, options: options, by: actor, asked: actor.type == .agent) {
                        case .failure(let r): done(.notAllowed(r.text))
                        case .success: turnsOn("Autopilot of \(name) is on.")
                        }
                        return
                    }
                    let preview = pilot.preview(p, options: options)
                    Task { @MainActor in
                        switch await asks().ask(p, options: options, by: actor, preview: preview) {
                        case .confirmed: turnsOn("Autopilot of \(name) is on.")
                        case .declined: done(.notAllowed("You said no in OverSire."))
                        case .waits: done(Self.ok("Autopilot of \(name) waits for your yes in OverSire.", Self.status(d, p)))
                        }
                    }
                }
            },
            ActionSpec(id: "autopilot.pause", title: "Pause autopilot",
                       help: "Pauses the new starts of a project until a time. The running steps finish. `for` says how long. Returns AutopilotStatus.",
                       kind: .change, input: ActionSpec.args(["project": Self.project, "dirs": Self.dirs, "for": Self.pause], required: ["for"])) { a in
                await link.run { d, done in
                    guard let p = Self.project(a, d) else { done(.notAllowed(Self.noProject(a))); return }
                    switch Self.pauseSpec(a, d.pilot, now) {
                    case .failure(let r): done(.notAllowed(r.text))
                    case .success(let spec, let until):
                        switch d.pilot.pause(p, until: until, spec: spec, by: a.caller.actor) {
                        case .failure(let r): done(.notAllowed(r.text))
                        case .success: done(Self.ok("Autopilot of \(Self.title(p.title, p.identifier)) is paused.", Self.status(d, p)))
                        }
                    }
                }
            },
            ActionSpec(id: "autopilot.resume", title: "Resume autopilot",
                       help: "Ends the pause of a project now. A global pause stays. Returns AutopilotStatus.",
                       kind: .change, input: ActionSpec.args(["project": Self.project, "dirs": Self.dirs])) { a in
                await link.run { d, done in
                    guard let p = Self.project(a, d) else { done(.notAllowed(Self.noProject(a))); return }
                    let was = d.pilot.resume(p, by: a.caller.actor)
                    done(Self.ok("Autopilot of \(Self.title(p.title, p.identifier)) \(was ? "is" : "was") \(was ? "resumed" : "not paused").", Self.status(d, p)))
                }
            },
            ActionSpec(id: "autopilot.skip", title: "Skip an item",
                       help: "Autopilot no longer follows the item, until the next turn on. A running step goes on.",
                       kind: .change, input: ActionSpec.args(["key": ItemActions.key], required: ["key"])) { a in
                await link.run { d, done in
                    guard let k = a.string("key"), !k.isEmpty else { done(.notAllowed("Give the key of an item, for example OVERSIRE-12.")); return }
                    switch d.pilot.skip(k, by: a.caller.actor) {
                    case .failure(let r): done(.notAllowed(r.text))
                    case .success: done(.ok(summary: "\(k.uppercased()) is skipped until the next turn on."))
                    }
                }
            },
            ActionSpec(id: "autopilot.list", title: "List autopilot",
                       help: "Gives the Autopilot switch of each project, and the global pause. When `project` or `dirs` (folders) names a project, `here` holds its full status. "
                           + "Returns AutopilotOverview.",
                       kind: .read, input: ActionSpec.args(["project": Self.project, "dirs": Self.dirs])) { a in
                await link.run { d, done in
                    let o = d.pilot.overview(here: Self.project(a, d))
                    done(Self.ok(Self.line(o, calendar: d.pilot.calendar), o))
                }
            },
            ActionSpec(id: "autopilot.pauseAll", title: "Pause all projects",
                       help: "Pauses the new starts of all projects until a time. The switches stay, so autopilot comes back at the time. `for` says how long. Returns AutopilotOverview.",
                       kind: .change, input: ActionSpec.args(["for": Self.pause], required: ["for"])) { a in
                await link.run { d, done in
                    switch Self.pauseSpec(a, d.pilot, now) {
                    case .failure(let r): done(.notAllowed(r.text))
                    case .success(let spec, let until):
                        d.pilot.pauseAll(until: until, spec: spec, by: a.caller.actor)
                        done(Self.ok("All projects are paused until \(AutopilotConfirm.dayTime(until, calendar: d.pilot.calendar)).", d.pilot.overview(here: nil)))
                    }
                }
            },
            ActionSpec(id: "autopilot.resumeAll", title: "Resume all projects",
                       help: "Ends the global pause now. A project with its own pause stays paused. Returns AutopilotOverview.",
                       kind: .change) { a in
                await link.run { d, done in
                    let was = d.pilot.resumeAll(by: a.caller.actor)
                    done(Self.ok(was ? "All projects are resumed." : "No global pause.", d.pilot.overview(here: nil)))
                }
            },
        ]
    }

    // MARK: Parts

    /// A refusal of a bad arg, as `notAllowed`.
    private struct Refusal: Error {
        let text: String
        init(_ text: String) { self.text = text }
    }

    /// The status of the project, as `autopilot.get` gives it.
    private static func status(_ d: AppData, _ p: ProjectSummary) -> QueueAutopilotStatus { d.pilot.status(p) }

    /// The project of the `project` arg, else the project of the `dirs`. Nil: no project matches.
    private static func project(_ a: ActionArgs, _ d: AppData) -> ProjectSummary? {
        ProjectMatch.forReview(project: a.string("project"), key: nil, dirs: a.list("dirs"), config: PROJECTS_CFG, projects: d.projectStore.tracked)
    }

    private static func noProject(_ a: ActionArgs) -> String {
        if let p = a.string("project"), !p.isEmpty { return "OverSire has no loaded project \(p)." }
        return "Give --project. No project has this folder as your workspace."
    }

    /// The options of the args: the slots, the scope and the plans. A failure gives the refusal.
    private static func options(_ a: ActionArgs, _ d: AppData) -> Result<QueueAutopilotOptions, Refusal> {
        let epic = a.string("epic").flatMap { $0.isEmpty ? nil : EpicID(rawValue: $0) }
        let keys = a["keys"].map { _ in a.list("keys") }
        if epic != nil, keys != nil { return .failure(Refusal(both)) }
        if let ks = keys, let k = ks.first(where: { d.projectStore.item(key: $0.uppercased()) == nil }) { return .failure(Refusal("OverSire has no loaded item \(k).")) }
        var plans: QueueAutopilot.Plans?
        if let raw = a.string("plans") {
            guard let v = QueueAutopilot.Plans(rawValue: raw.lowercased()) else { return .failure(Refusal("plans is auto or review.")) }
            plans = v
        }
        return .success(QueueAutopilotOptions(slots: a.int("slots").map { min(4, max(1, $0)) }, epic: epic, keys: keys, plans: plans))
    }

    /// The `for` arg as a spec and its end time. A failure gives the refusal.
    private static func pauseSpec(_ a: ActionArgs, _ pilot: QueuePilot, _ now: () -> Date) -> Result<(spec: String, until: Date), Refusal> {
        let bad = Refusal(QueueAutopilotPause.BadSpec().errorDescription ?? "Give a time.")
        guard let spec = a.string("for")?.trimmingCharacters(in: .whitespaces), !spec.isEmpty else { return .failure(bad) }
        do { return .success((spec, try QueueAutopilotPause.until(spec, now: now(), calendar: pilot.calendar))) } catch { return .failure(bad) }
    }

    /// `.ok` with the data of the value. `.failed` when the value does not encode.
    private static func ok(_ summary: String, _ value: some Encodable) -> ActionResult {
        guard let data = try? JSONValue.encoded(value) else { return .failed("The answer did not encode.") }
        return .ok(summary: summary, data: data)
    }

    /// The name of a project in a sentence: its title, else its identifier.
    private static func title(_ name: String?, _ project: String) -> String { name.flatMap { $0.isEmpty ? nil : $0 } ?? project }

    /// The one-line summary of a status: "Autopilot on · Carromator · 2 of 2 slots busy". `until`: the end of the pause as text.
    static func line(_ st: QueueAutopilotStatus, until: String) -> String {
        let name = title(st.name, st.project), slots = st.slots, busy = st.busy ?? 0
        switch st.state {
        case .on: return "Autopilot on · \(name) · \(busy) of \(slots) slot\(slots == 1 ? "" : "s") busy"
        case .paused: return "Autopilot paused until \(until)\(st.pausedBy == .all ? " in all projects" : "") · \(name)"
        case .off: return "Autopilot off · \(name)"
        }
    }

    /// The one-line summary of an overview: "Autopilot on in 2 projects · all paused until Mon 09:00".
    static func line(_ o: QueueAutopilotOverview, calendar: Calendar) -> String {
        let on = o.projects.filter { $0.state != .off }.count
        var s = on == 0 ? "Autopilot is on in no project." : "Autopilot on in \(on) project\(on == 1 ? "" : "s")"
        if let until = o.allPausedUntil { s += " · all paused until \(AutopilotConfirm.dayTime(until, calendar: calendar))" }
        return s
    }
}
