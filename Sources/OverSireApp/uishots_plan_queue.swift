import Cocoa
import OverSireCore

// ─── --uishots: the Queue of the Plan tab ────────────────────────────────────
// project-plan-queue: Plan › Queue of OVERSIRE. A Ship run at "Ship 3/4 Review", a codex session, an item that you started,
// a pin, a question, two merged items and log rows. project-plan-queue-settings: the settings popover is open with its five
// rows: slots, the start rule, the plan review rule, the session place and the runbooks of the project.

extension UIShots {
    func planQueueScene(_ scene: String, in w: AppWindow) {
        QueueSettingsPopover.dismiss()
        DispatchQueue.main.async {
            guard let page = w.page as? ProjectPage, let snap = self.projectStore.snapshot("OVERSIRE"),
                  let found = self.projectStore.item(key: "OVERSIRE-425") else { print("UISHOTS no project page"); return }
            let now = Date(), today = Calendar.current.startOfDay(for: now), ref = snap.summary.ref, pk = ref.storeKey
            // Minutes ago, but never before today.
            func ago(_ minutes: Int) -> Date { max(today, now.addingTimeInterval(-Double(minutes) * 60)) }

            // 431 is In Progress, so it is an item that you started with no agent.
            if let doing = snap.statusOptions.first(where: { $0.group == "started" }) {
                let items = snap.items.map { i -> Item in
                    guard i.key == "OVERSIRE-431", var o = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(i))) as? [String: Any] else { return i }
                    o["statusOptionId"] = doing.id
                    return (try? JSONSerialization.data(withJSONObject: o)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) } ?? i
                }
                self.projectStore.seed(ProjectSnapshot(summary: snap.summary, statusOptions: snap.statusOptions, items: items, fetchedAt: now, fields: snap.fields,
                                                       me: snap.me, meId: snap.meId, index: snap.index, intake: snap.intake, epics: snap.epics))
            }
            // The lane: two entries and one pin. A pin of a ready item that is no entry.
            for e in self.queue.lane(pk)?.entries ?? [] { self.queue.remove(e.key) }
            for (key, book) in [("OVERSIRE-433", Runbook.shipID), ("OVERSIRE-440", nil)] {
                if let f = self.projectStore.item(key: key) { self.queue.add(f.item, snap: f.snap, runbook: book) }
            }
            self.queue.reorder(pk, keys: ["OVERSIRE-441"])
            AGENTS.slots[pk] = 3
            var local = PROJECTS_CFG.local("OVERSIRE")
            local.queue = ProjectQueueSettings(startWhen: .ciPassed, afterPlan: .ship)
            PROJECTS_CFG.setLocal("OVERSIRE", local)

            // A Ship run with four steps, at Review.
            let ship = Runbook(id: Runbook.shipID, name: "Ship", steps: [
                RunbookStep(id: "implement", name: "Implement", agent: "claude", prompt: ""),
                RunbookStep(id: "verify", name: "Verify", agent: "codex", prompt: ""),
                RunbookStep(id: "review", name: "Review", agent: "claude-max", prompt: "", review: .init(fix: "fixes")),
                RunbookStep(id: "fixes", name: "Fixes", agent: "claude", prompt: ""),
            ])
            let ws = WorkspaceRef(account: AccountID(provider: "orca", id: "mba"), id: "wt-oversire-425")
            func step(_ id: String, _ state: StepRun.State, _ from: Int, _ to: Int?) -> StepRun {
                StepRun(step: id, state: state, session: SessionRef(workspace: ws, id: "term-\(id)"), started: ago(from), ended: to.map(ago))
            }
            if let item = found.item.ref(in: ref) {
                RUNBOOKS.set([RunbookRun(id: "rb_uishots_queue", item: item, title: found.item.title, machine: "mba", runtime: "orca", repo: "/Users/fritz/Projects/oversire-workspace",
                                         runbook: ship, agents: [:], state: .running, current: "review",
                                         steps: [step("implement", .done, 95, 70), step("verify", .done, 69, 40), step("review", .working, 38, nil)],
                                         started: ago(95), updated: now)])
            }
            self.bindings.seed(WorktreeBinding(key: "OVERSIRE-425", machine: "mbp", root: "/Users/fritz/Projects/oversire-workspace",
                                               group: WorktreeBinding.defaultGroup("OVERSIRE-425"), branch: "oversire-425"))
            func row(_ n: Int, _ minutes: Int, _ kind: Event.Kind, _ item: String, _ summary: String) -> Event {
                let t = ago(minutes)
                return Event(seq: Int64(n), seenAt: t, draft: EventDraft(id: "uishots-queue-\(n)", at: t, kind: kind, item: item, project: "OVERSIRE",
                                                                          actorType: .system, actor: "queue", via: "daemon", summary: summary))
            }
            self.queueLog.seed("OVERSIRE", [
                row(1, 95, .queuePicked, "OVERSIRE-425", "Started from the OVERSIRE lane"),
                row(2, 80, .queueHeld, "OVERSIRE-433", "⏸ Waits on OVERSIRE-432"),
                row(3, 62, .prMerged, "OVERSIRE-302", "oversire/oversire#412 merged"),
                row(4, 60, .itemShipped, "OVERSIRE-302", "Shipped Verdict store"),
                row(5, 38, .itemShipped, "OVERSIRE-308", "Shipped Run engine"),
                row(6, 31, .queuePinned, "OVERSIRE-441", "Pinned OVERSIRE-441 first in the queue of OVERSIRE"),
                row(7, 20, .queuePicked, "OVERSIRE-460", "Started from the OVERSIRE lane"),
            ])
            page.show(plan: .queue)

            guard scene.hasSuffix("-settings") else { return }
            DispatchQueue.main.async {
                guard let root = w.window?.contentView else { return }
                root.layoutSubtreeIfNeeded()
                guard let b = root.descendant({ ($0 as? NSButton)?.title == "Queue settings" }) as? ActionButton else { print("UISHOTS no Queue settings button"); return }
                b.onClick?()
            }
        }
    }
}
