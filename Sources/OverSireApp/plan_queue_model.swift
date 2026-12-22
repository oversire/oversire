import Cocoa
import OverSireCore

/// What the Queue segment of the Plan tab shows (OVERSIRE-1094): what runs, what comes next in map order with the
/// reason of each place, how many items wait on a blocker, what needs the user, what merged today and a short log.
/// Pure: the page gives each input, so the unit tests need no view.
struct PlanQueueModel: Equatable {
    /// A step of a run: "Ship 3/4 Review".
    struct Step: Equatable {
        let book: String
        let index: Int
        let count: Int
        let name: String

        var text: String { "\(book) \(index)/\(count) \(name)" }
    }

    struct Running: Equatable {
        let key: String
        let title: String
        let epic: EpicID?
        let step: Step?
        /// The worktree group, for example ".wt/oversire-1094".
        let group: String?
        let since: Date?
        /// False: you started the item, and no agent holds a slot for it.
        let inSlot: Bool
        /// Autopilot took the item (OVERSIRE-1101).
        var byAutopilot = false
    }

    struct Next: Equatable {
        /// The mark of row 1 while autopilot is on or paused (OVERSIRE-1101).
        enum Mark: Equatable { case next, afterPause }

        let number: Int
        let key: String
        let title: String
        let epic: EpicID?
        let why: QueueWhy
        /// "Plan → Ship", "Ship", or the name of the runbook of the entry.
        let run: String
        /// The item is an entry of the queue.
        let queued: Bool
        let pinned: Bool
        /// Row 1, an entry, and `QueueLane.pick` starts it now.
        let isNext: Bool
        let mark: Mark?
    }

    struct Needs: Equatable {
        let key: String
        /// The runbook step that asks, else "".
        let step: String
        let question: String
        /// Autopilot follows the item, so the card can skip it.
        var skip = false
    }

    struct Merged: Equatable {
        /// "" when the row names no item.
        let key: String
        let at: Date
        /// An open item that waits on this one is on the critical path.
        let critical: Bool
        /// The title of the item, else the summary of the row.
        let text: String
        /// What autopilot merged: "plan + code" or "code".
        var what: String? = nil
    }

    struct Line: Equatable {
        let at: Date
        let text: String
    }

    /// What the app knows about a live session of a key.
    struct Session: Equatable {
        let group: String?
        let since: Date?
    }

    /// What autopilot does in the project (OVERSIRE-1101), from the status of the pilot.
    struct Autopilot: Equatable {
        enum State: Equatable { case on, paused, allPaused, off }

        /// An item that autopilot stopped. It waits for you, and its slot is free.
        struct Stop: Equatable {
            let key: String
            let reason: QueueAutopilotStop
            /// "Plan", "Ship" or "Merge".
            let step: String
            let note: String?

            /// The glyph and the word of the reason, so the color is not the only signal.
            static func mark(_ reason: QueueAutopilotStop) -> (glyph: String, word: String, color: NSColor) {
                switch reason {
                case .mergeConflict: return ("!", "merge conflict", Palette.bad)
                case .decision: return ("◆", "decision", Palette.warn)
                case .reviewGaps: return ("▲", "review gaps", Palette.warn)
                case .accountLimit: return ("■", "account limit", Palette.limit)
                case .blocked: return ("✗", "failed test", Palette.bad)
                case .stepEnded: return ("◇", "no verdict", Palette.warn)
                case .startFailed: return ("!", "failed start", Palette.bad)
                case .planReview: return ("◆", "plan review", Palette.warn)
                default: return ("■", reason.rawValue, Palette.warn)
                }
            }
        }

        /// An agent that holds the new starts: its account is at its limit, or the pace holds it.
        struct Limited: Equatable {
            let agent: String
            let resetsAt: Date?
            /// Nil: the account is at its limit.
            var why: QueueAutopilotHoldWhy? = nil

            /// The mark of the line. Its shape tells the why, so the color is not the only signal.
            var mark: (glyph: String, color: NSColor) {
                switch why {
                case .ahead?: ("▲", Palette.warn)
                case .reserve?: ("‖", Palette.warn)
                case .failed?: ("?", Palette.warn)
                default: ("■", Palette.limit)
                }
            }

            /// "■ claude-max is at its account limit until 14:00. A new start that uses it waits for the reset."
            func text(now: Date, calendar: Calendar) -> String {
                let until = resetsAt.map { AutopilotSwitch.timeText($0, now: now, calendar: calendar) }
                return "\(mark.glyph) " + (why ?? .limit).text(agent, until: until)
            }
        }

        let state: State
        /// The end of the pause that holds.
        let until: Date?
        /// The items that autopilot runs, by key.
        let running: Set<String>
        /// The items that wait for you and that autopilot follows, by key.
        let waiting: Set<String>
        let stops: [Stop]
        let limited: [Limited]
        /// The items that autopilot merged today.
        let merged: [Merged]

        var on: Bool { state == .on }
        var paused: Bool { state == .paused || state == .allPaused }
        /// The pins of Up next work while autopilot is on or paused. Off: each row gets Start in place of the pin.
        var pins: Bool { state != .off }

        /// The lead of the strip: "● Autopilot on", "‖ Paused until Mon 09:00", "‖ All paused until Mon 09:00", "○ Autopilot off".
        func lead(now: Date, calendar: Calendar) -> String {
            switch state {
            case .on: return "● Autopilot on"
            case .off: return "○ Autopilot off"
            case .paused, .allPaused:
                let who = state == .allPaused ? "All paused" : "Paused"
                return "‖ \(who) until \(until.map { AutopilotSwitch.timeText($0, now: now, calendar: calendar) } ?? "")"
            }
        }

        /// What the state means for the new starts.
        func body(running: Int) -> String {
            switch state {
            case .on: return ""
            case .off: return "An item starts only when you start it. The order and the pins stay."
            case .paused, .allPaused:
                let first = state == .allPaused ? "No new item starts in any project." : "No new item starts."
                return running == 0 ? first : first + " The \(running) running step\(running == 1 ? " finishes." : "s finish.")"
            }
        }
    }

    static let planThenShip = "Plan → Ship"
    static let ship = "Ship"
    static let logRows = 8

    /// The slot holders first, then the items that you started with no agent.
    let running: [Running]
    /// The ready items of the map in map order, without the items that run.
    let next: [Next]
    let ready: Int
    /// The count of the open items that wait on an open blocker and that no agent works on.
    let waiting: Int
    let needs: [Needs]
    /// One row for each item that shipped or merged today, newest first.
    let merged: [Merged]
    /// The 8 newest rows, newest first.
    let log: [Line]
    let busy: Int
    let slots: Int
    /// The first day after the open work.
    let end: PlanDay
    /// The autopilot parts of the page (OVERSIRE-1101). Nil: the page has no status of the pilot.
    let autopilot: Autopilot?

    /// - Parameters:
    ///   - lane: the queue lane of the project. Nil: no entry and no pin.
    ///   - running: the slot holders (`WorkQueue.running(lane)`).
    ///   - runs: the open runs by item key.
    ///   - human: the started items that have no agent.
    ///   - questions: the open questions by item key.
    ///   - rows: the event rows of today of the project.
    ///   - runbookName: the name of a runbook id, for the run tag of an entry.
    ///   - pick: what `QueueLane.pick` starts now. Nil: no entry is next.
    ///   - sessions: the live sessions by item key, for the group and the time of a Running row.
    ///   - pins: the pins in place of those of the lane. A preview of a plan change gives the order of its lines.
    ///   - status: the autopilot status of the project (`QueuePilot.status`). It gives the marks of Up next, the stopped
    ///     items, the agents at their limit and the items that autopilot merged today.
    static func build(plan: PlanModel, lane: QueueLane?, running: [String], runs: [String: RunbookRun], human: Set<String>, slots: Int,
                      questions: [String: String], rows: [Event], runbookName: (String) -> String?, now: Date,
                      pick: QueueLane.Pick? = nil, sessions: [String: Session] = [:], pins: [String]? = nil,
                      status: QueueAutopilotStatus? = nil) -> PlanQueueModel {
        let graph = plan.graph, schedule = plan.schedule, pins = pins ?? lane?.pins ?? []
        let holders = running.map { $0.uppercased() }.sorted(by: PlanGraph.keyOrder)
        let mine = Self.startedByYou(running: [], human: human, graph: graph)
        let byPilot = Set((status?.running ?? []).map { $0.key.uppercased() })
        let waits = Set((status?.needsYou ?? []).map { $0.key.uppercased() })
        func runningRow(_ k: String, inSlot: Bool) -> Running {
            let r = runs[k], s = sessions[k]
            let step = r.flatMap { run in
                run.current.flatMap { cur in
                    run.position.map { p in Step(book: run.runbook.name, index: p, count: run.runbook.steps.count, name: run.runbook.step(cur)?.name ?? cur) }
                }
            }
            return Running(key: k, title: plan.title(k), epic: graph.nodes[k]?.epic, step: step, group: s?.group, since: r?.started ?? s?.since, inSlot: inSlot,
                           byAutopilot: byPilot.contains(k))
        }
        let entries = Dictionary((lane?.entries ?? []).map { ($0.key.uppercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let state: Autopilot.State = status?.state == .on ? .on : status?.pausedBy == .all ? .allPaused : status?.state == .paused ? .paused : .off
        let next = Self.upNext(plan: plan, lane: lane, running: holders, human: human, pins: pins).enumerated().map { i, k in
            let book = entries[k]?.runbook
            let mark: Next.Mark? = i == 0 && status != nil ? (state == .on ? .next : state == .off ? nil : .afterPause) : nil
            return Next(number: i + 1, key: k, title: plan.title(k), epic: graph.nodes[k]?.epic,
                        why: QueueOrder.why(k, graph: graph, schedule: schedule, pins: pins),
                        run: book.map { runbookName($0) ?? $0 } ?? (QueueOrder.run(k, graph: graph) == .planThenShip ? planThenShip : ship),
                        queued: entries[k] != nil, pinned: pins.contains { $0.uppercased() == k },
                        isNext: i == 0 && pick?.entry?.key.uppercased() == k, mark: mark)
        }
        let needs = graph.order.compactMap { k -> Needs? in
            guard let q = questions[k], graph.nodes[k]?.isOpen == true else { return nil }
            let step = runs[k].flatMap { r in r.current.map { RunbookBook.label(r, r.last($0) ?? StepRun(step: $0, state: .waits)) } } ?? ""
            return Needs(key: k, step: step, question: q, skip: waits.contains(k.uppercased()))
        }
        let cal = Calendar.current
        var newest: [String: Event] = [:]
        for e in rows where e.kind == .itemShipped || e.kind == .prMerged {
            guard cal.isDate(e.at, inSameDayAs: now) else { continue }
            let k = e.item?.uppercased() ?? ""
            if newest[k].map({ $0.at < e.at }) ?? true { newest[k] = e }
        }
        func known(_ k: String) -> String? { graph.nodes[k]?.title ?? plan.snap.items.first { $0.key.uppercased() == k }?.title }
        func critical(_ k: String) -> Bool { graph.dependents(of: k).contains { schedule.slots[$0]?.critical == true } }
        let merged = newest.sorted { ($0.value.at, $0.key) > ($1.value.at, $1.key) }.map { k, e in
            Merged(key: k, at: e.at, critical: critical(k), text: known(k) ?? e.summary)
        }
        let log = rows.sorted { ($0.at, $0.id) > ($1.at, $1.id) }.prefix(Self.logRows).map { Line(at: $0.at, text: $0.summary) }
        // The autopilot parts (OVERSIRE-1101): the items that autopilot merged come first, then the merge rows of the day.
        let asks = Set(needs.map { $0.key.uppercased() })
        let pilotMerged = (status?.mergedToday ?? []).map { Merged(key: $0.key, at: $0.at ?? now, critical: critical($0.key), text: known($0.key) ?? $0.key,
                                                                   what: $0.what == .planCode ? "plan + code" : "code") }
        let pilotKeys = Set(pilotMerged.map { $0.key.uppercased() })
        let autopilot = status.map { s in
            Autopilot(state: state, until: s.until, running: byPilot, waiting: waits,
                      stops: (s.needsYou ?? []).compactMap { n in
                          guard let reason = n.reason, !asks.contains(n.key.uppercased()) else { return nil }
                          let step = n.step.map { $0.rawValue.prefix(1).uppercased() + $0.rawValue.dropFirst() } ?? ""
                          return Autopilot.Stop(key: n.key, reason: reason, step: String(step), note: n.note)
                      },
                      limited: (s.limited ?? []).map { .init(agent: $0.agent, resetsAt: $0.resetsAt, why: $0.why) }, merged: pilotMerged)
        }
        return PlanQueueModel(running: holders.map { runningRow($0, inSlot: true) } + mine.map { runningRow($0, inSlot: false) },
                              next: next, ready: next.count, waiting: QueueOrder.waiting(graph: graph).count, needs: needs,
                              merged: pilotMerged + merged.filter { !pilotKeys.contains($0.key.uppercased()) }, log: log,
                              busy: holders.count, slots: max(1, slots), end: plan.summary.end, autopilot: autopilot)
    }

    /// The items that you started and that have no agent: open, with no working agent and no question, and not a slot holder.
    /// They show in RUNNING as "you · not in a slot", so they are not in Up next.
    static func startedByYou(running: [String], human: Set<String>, graph: PlanGraph) -> [String] {
        let run = Set(running.map { $0.uppercased() })
        return human.map { $0.uppercased() }.filter { k in
            guard !run.contains(k), let n = graph.nodes[k], n.isOpen, n.started else { return false }
            return n.state != .working && n.state != .input
        }.sorted(by: PlanGraph.keyOrder)
    }

    /// The keys of Up next: the ready items of the map in map order, without the items that run and those that you started.
    /// `pins`: the pins in place of those of the lane.
    static func upNext(plan: PlanModel, lane: QueueLane?, running: [String], human: Set<String> = [], pins: [String]? = nil) -> [String] {
        var out = Set(running.map { $0.uppercased() })
        out.formUnion(startedByYou(running: [], human: human, graph: plan.graph))
        return QueueOrder.ready(graph: plan.graph, schedule: plan.schedule, pins: pins ?? lane?.pins ?? [], excluding: out)
    }

    /// The label of the Queue segment: "Queue 6".
    static func segmentLabel(_ count: Int) -> String { "Queue \(count)" }

    /// The tooltip of the Queue segment, in words: "Queue, 6 items".
    static func segmentTip(_ count: Int) -> String { "Queue, \(count) item\(count == 1 ? "" : "s")" }
}
