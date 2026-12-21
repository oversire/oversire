import AppKit
import OverSireCore

// ─── Work › Queues (OVERSIRE-1095) ───────────────────────────────────────────
// One row for each project with a queue: its slots, what runs and what comes next in map order.
// A row opens Plan › Queue of the project. The Planner line, the held work orders and the area chips are there (cloud).

final class QueueIndexPage: Page {
    /// A project with a lane or a pin.
    struct ProjectQueue: Equatable {
        let identifier: String
        /// The store key of the project.
        let key: String
        let slots: Int
        /// The sessions and the runs that hold a slot.
        let busy: Int
        /// The count of Up next. Nil: this Mac does not track the project, so its map is unknown.
        let next: Int?
        /// The error of the last start in the lane.
        let error: String?
    }

    private let plan = PlanControls()

    override var watches: DataDomains { [.queue, .agents, .projects, .relations, .questions, .runbooks, .config, .planner, .connection] }

    /// Why autopilot does not run on this Mac (OVERSIRE-412). nil: it runs here.
    /// device: the id of this app. Only the app on the home Mac holds the lease (OVERSIRE-1023), so the note does not read it.
    static func autopilotNote(_ r: AutomationRole?, device: String) -> (title: String, body: String, action: String?)? {
        switch r {
        case .away(let h, .some)?:
            return ("Autopilot runs on \(h), the home.", "The app on the home runs the automations. This Mac shows the results.", nil)
        case .away(let h, nil)?:
            // Before the first read, the home has no name.
            return ("Autopilot waits for OverSire on \(h.isEmpty ? "the home Mac" : h).",
                    "OverSire is closed on \(h.isEmpty ? "the home Mac" : h), the home. The automations run again when it is open there.", nil)
        case .paused(let h)?:
            return ("Autopilot waits for \(h.isEmpty ? "the home Mac" : h).",
                    "The home Mac gives the automations to one Mac. It is offline now.", "Retry")
        default:
            return nil
        }
    }

    /// The projects with a lane, by identifier. A lane with no entry stays only for a pin or a state.
    static func queues(_ data: AppData, controls: PlanControls) -> [ProjectQueue] {
        data.queue.lanes.map { lane in
            let next = data.projectStore.snapshots[lane.project].map {
                PlanQueuePane.upNextCount(PlanModel.build(data: data, snap: $0, controls: controls), data: data)
            }
            return ProjectQueue(identifier: lane.identifier.uppercased(), key: lane.project, slots: AGENTS.slots(lane.project),
                                busy: data.queue.running(lane).count, next: next, error: data.queue.state(lane.project)?.error)
        }
    }

    override func viewed() {
        // Up next reads the map of each project, so the relations of its plan keys load.
        for lane in data.queue.lanes { data.projectStore.ensurePlan(lane.project) }
    }

    override func sections() -> [PageSection]? {
        let queues = Self.queues(data, controls: plan)
        // The note shows when a project has autopilot on.
        let on = data.pilot.overview(here: nil).projects.contains { $0.state != .off }
        var top = [PageRow("header", queues.count, on) { [weak self] in
            let settings = ActionButton("Queue settings") { self?.go(.settings(.agents, tab: .queue)) }
            settings.toolTip = "AI checks and how items join the queue. Autopilot is a switch of each project."
            return PageHeader("Queues", caption: "One queue for each project. The map gives the order. A row opens Plan › Queue.", actions: [settings])
        }] + DaemonBanner.rows()
        // Why autopilot does not run on this Mac.
        let owner = MachinesController.shared.owner()
        if on, let note = Self.autopilotNote(UIShots.autoRole ?? owner?.role, device: owner?.device ?? AppEnvironment.appDevice) {
            top.append(PageRow("auto", note.title, note.action) {
                guard let verb = note.action else { return Banner(.info, title: note.title, body: note.body, actions: []) }
                let c = MachinesController.shared
                // The only action is "Retry": it asks the home daemon again.
                let b = ActionButton(verb) { if verb == "Retry" { c.retryAutomations() } }
                b.setAccessibilityLabel("Retry the automations")
                return Banner(.info, title: note.title, body: note.body, actions: [b])
            })
        }
        var rows = queues.map { q in
            PageRow(q.identifier, q.slots, q.busy, q.next ?? -1, q.error) { [weak self] in self?.row(q) ?? NSView() }
        }
        if rows.isEmpty {
            rows = [PageRow("empty", 0) { EmptyNote("No project has a queue. Add an item on its page, or on Plan › Queue.", symbol: "list.bullet") }]
        } else { rows = [PageRow.list("list", rows: rows) { ListCard() }] }
        let held = orphans()
        if !held.isEmpty {
            rows.append(PageRow("held", held.map { "\($0.id)|\(String(describing: $0.hold))" }) { [weak self] in self?.heldCard(held) ?? NSView() })
        }
        return [PageSection("top", pinned: true, rows: top), PageSection("queues", rows: rows)]
    }

    // Opens Plan › Queue of the project. The project page shows the segment that another page asks for.
    private func open(_ q: ProjectQueue) {
        ProjectPage.pending[q.identifier] = PlanFocus(segment: .queue, key: nil, epic: nil)
        go(.project(q.identifier))
    }

    /// The row of a project: its identifier, the slot meter with the count of busy slots, then the count of Up next.
    /// The error of the last start in the lane shows under the identifier.
    private func row(_ q: ProjectQueue) -> NSView {
        let head: NSView = q.error.map { e in
            TwoLine(q.identifier, subView: NSTextField.text("▲ " + e, size: 11.5, color: Palette.warn, lines: 2), weight: .semibold) as NSView
        } ?? NSTextField.text(q.identifier, size: 13, weight: .semibold)
        let busy = "\(q.busy) of \(q.slots) slot\(q.slots == 1 ? "" : "s") busy"
        let next = q.next.map { "\($0) up next" } ?? "map not loaded"
        let count = NSTextField.text(next, size: 12.5, color: Palette.mut)
        count.font = .monospacedDigitSystemFont(ofSize: 12.5, weight: .regular)
        return Row([head, SlotMeter(busy: q.busy, slots: q.slots), NSTextField.text(busy, size: 12, color: Palette.mut), Spacer(), count,
                    Glyph("chevron.right", color: Palette.dim, size: 10)],
                   height: 44, inset: 14, label: "\(q.identifier): \(busy), \(next). Opens Plan › Queue") { [weak self] in self?.open(q) }
    }

    /// The held work orders of the cloud that match no tracked project. The others are on Plan › Queue of their project.
    private func orphans() -> [WorkOrder] {
        guard hasCloud, let orders = cloudAIRecords?.orders else { return [] }
        let prefixes = data.projectStore.tracked.map { $0.identifier.uppercased() + "-" }
        return orders.filter { o in
            guard o.state == .held, let k = o.itemKey?.uppercased() else { return false }
            return !prefixes.contains { k.hasPrefix($0) }
        }.sorted { $0.createdAt < $1.createdAt }
    }

    private func heldCard(_ orders: [WorkOrder]) -> NSView {
        let c = Card(title: "Held work orders", trailing: [PlannerCard.cloudMark()], padding: 12, spacing: 2)
        for o in orders {
            guard let key = o.itemKey else { continue }
            let title = data.projectStore.item(key: key)?.item.title
            c.add(HeldRow(key: key, title: title, note: o.hold.flatMap(QueueBoard.note) ?? "Held") { [weak self] in self?.go(.item(key, .overview)) })
        }
        return c
    }
}
