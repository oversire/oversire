import Cocoa
import OverSireCore

// ─── --uishots: the queues ───────────────────────────────────────────────────
// The sample of the queues: OVERSIRE has a Ship run in a slot, two entries and a pin. The first open item runs, the next two
// are entries, and the fourth is a pin. work-queues: Work › Queues, with a second tracked project that has two entries and no run.
// runbook:lane: Plan › Queue of OVERSIRE with that run in a slot.

extension UIShots {
    /// Seeds the queue of OVERSIRE. The first open item runs. Two items that Up next lists are entries, and a third is a pin.
    /// False when the map has fewer than three ready items.
    @discardableResult
    func seedQueueScene() -> Bool {
        guard let over = projectStore.snapshot("OVERSIRE") else { return false }
        let ref = over.summary.ref, pk = ref.storeKey, now = Date()
        for e in queue.lane(pk)?.entries ?? [] { queue.remove(e.key) }
        guard let run = over.rootItems.first(where: { !projectStore.isDone(key: $0.key) }), let item = run.ref(in: ref) else { return false }
        let plan = PlanModel.build(data: self, snap: over, controls: PlanControls())
        let ready = Set(PlanQueueModel.upNext(plan: plan, lane: nil, running: [run.key]))
        let todo = over.rootItems.filter { ready.contains($0.key.uppercased()) }
        guard let pin = todo.dropFirst(2).first else { print("UISHOTS queue: needs three ready items in OVERSIRE"); return false }
        for i in todo.prefix(2) { queue.add(i, snap: over) }
        queue.reorder(pk, keys: [pin.key])
        AGENTS.slots[pk] = 3
        let ship = Runbook(id: Runbook.shipID, name: "Ship", steps: [
            RunbookStep(id: "implement", name: "Implement", agent: "claude", prompt: ""),
            RunbookStep(id: "verify", name: "Verify", agent: "codex", prompt: ""),
            RunbookStep(id: "review", name: "Review", agent: "claude-max", prompt: "", review: .init(fix: "fixes")),
            RunbookStep(id: "fixes", name: "Fixes", agent: "claude", prompt: ""),
        ])
        let ws = WorkspaceRef(account: AccountID(provider: "orca", id: "mba"), id: "wt-oversire-queue")
        RUNBOOKS.set([RunbookRun(id: "rb_uishots_queue_index", item: item, title: run.title, machine: "mba", runtime: "orca", repo: "/Users/fritz/Projects/oversire-workspace",
                                 runbook: ship, agents: [:], state: .running, current: "verify",
                                 steps: [StepRun(step: "implement", state: .done, session: SessionRef(workspace: ws, id: "term-implement"),
                                                 started: now.addingTimeInterval(-7200), ended: now.addingTimeInterval(-3600)),
                                         StepRun(step: "verify", state: .working, session: SessionRef(workspace: ws, id: "term-verify"), started: now.addingTimeInterval(-1800))],
                                 started: now.addingTimeInterval(-7200), updated: now)])
        return true
    }

    func queueIndexScene(in w: AppWindow) {
        guard seedQueueScene(), let over = projectStore.snapshot("OVERSIRE"),
              let next = projectStore.tracked.first(where: { $0.ref.storeKey != over.summary.ref.storeKey }),
              let snap = projectStore.snapshot(next.ref.storeKey) else { return }
        // The second project waits: two entries, no run.
        let sk = snap.summary.ref.storeKey
        for e in queue.lane(sk)?.entries ?? [] { queue.remove(e.key) }
        for i in snap.rootItems.filter({ !projectStore.isDone(key: $0.key) }).prefix(2) { queue.add(i, snap: snap) }
        AGENTS.slots[sk] = 2
        w.router.go(.work(.lanes))
    }

    /// The row of OVERSIRE on Work › Queues opens this page: the pending segment goes through the same path as a click.
    func queueLaneScene(in w: AppWindow) {
        guard seedQueueScene() else { return }
        ProjectPage.pending["OVERSIRE"] = PlanFocus(segment: .queue, key: nil, epic: nil)
        w.router.go(.project("OVERSIRE"))
    }
}

