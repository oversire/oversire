import Foundation
import OverSireCore

// ─── Epic auto-close ─────────────────────────────────────────────────────────
// An open epic with all items done goes to Done. Only the automations owner runs it.
// It closes an epic one time for each change to "all items done". A reopen by hand stays open until an item opens.
// It writes no event row. The next poll writes `epic.closed` with the actor `epic-auto-close`.

final class EpicAutoClose {
    struct Memory: Codable, Equatable {
        /// "<storeKey>/<epicId>" → the time of the auto-close.
        var closed: [String: Date] = [:]
    }

    static let actor = EventActor(type: .system, name: "epic-auto-close")
    /// A mark ends after this time, or when an item of the epic opens.
    static let markLife: TimeInterval = 30 * 86400

    private(set) var memory = Memory()
    private(set) var inFlight: Set<String> = []
    private let path: String?
    private let store: ProjectStore
    /// False when another app owns the automations (AutomationOwner).
    var mayAct: () -> Bool = { true }
    /// The argument is the project identifier.
    var enabled: (String) -> Bool = { PROJECTS_CFG.local($0).closeDoneEpics }
    var now: () -> Date = { Date() }
    var onError: ((String) -> Void)?

    init(path: String?, store: ProjectStore) {
        self.path = path
        self.store = store
        if let path, let m = Memory.read(atPath: path) { memory = m }
    }

    private static func key(_ snap: ProjectSnapshot, _ e: Epic) -> String { "\(snap.summary.ref.storeKey)/\(e.id.rawValue)" }

    /// Runs after each tracker refresh. Main thread.
    func check(_ snaps: [ProjectSnapshot]) {
        var m = memory
        let t = now()
        for snap in snaps {
            for e in snap.epics ?? [] where snap.rollup(e).open > 0 { m.closed[Self.key(snap, e)] = nil }
        }
        m.closed = m.closed.filter { t.timeIntervalSince($0.value) < Self.markLife }
        var todo: [(Epic, String)] = []
        if mayAct() {
            for snap in snaps where enabled(snap.summary.identifier) {
                for e in snap.epics ?? [] where snap.rollup(e).readyToClose {
                    let k = Self.key(snap, e)
                    guard m.closed[k] == nil, !inFlight.contains(k) else { continue }
                    m.closed[k] = t
                    todo.append((e, k))
                }
            }
        }
        if m != memory {
            memory = m
            save()
        }
        for (e, k) in todo { close(e, key: k) }
    }

    /// The epics that the app closed on this day, with the time. Key: "<storeKey>/<epicId>".
    func closed(on day: Date, calendar: Calendar = .current) -> [String: Date] {
        memory.closed.filter { calendar.isDate($0.value, inSameDayAs: day) }
    }

    /// For `--uishots`: marks an epic as closed by the app, in memory only.
    func seed(_ key: String, at time: Date) { memory.closed[key] = time }

    private func close(_ e: Epic, key k: String) {
        inFlight.insert(k)
        store.updateEpic(e, EpicPatch(state: .done), by: Self.actor) { [weak self] ok in
            guard let self else { return }
            self.inFlight.remove(k)
            guard !ok else { return }
            self.memory.closed[k] = nil
            self.save()
            self.onError?("Epic auto-close: could not close \(e.title)")
        }
    }

    private func save() {
        guard let path else { return }
        memory.write(atPath: path)
    }
}

/// The per-project switch. The settings page and the `epic.autoClose` action use it.
enum EpicAutoCloseSetting {
    /// Saves the setting and writes the `project.settings_changed` row. Gives false when the value stays the same.
    @discardableResult
    static func set(_ on: Bool, project p: ProjectSummary, events: EventDesk, actor: EventActor) -> Bool {
        var l = PROJECTS_CFG.local(p.identifier)
        guard l.closeDoneEpics != on else { return false }
        l.closeDoneEpics = on
        PROJECTS_CFG.setLocal(p.identifier, l)
        saveConfig()
        ChangeBus.shared.post(.config())
        events.action(.projectSettingsChanged, item: nil, project: p.identifier, verb: "settings",
                      "Settings of \(p.identifier) changed: epicAutoClose",
                      payload: ["project": .string(p.identifier), "fields": .array([.string("epicAutoClose")])],
                      actorType: actor.type, actor: actor.name, via: actor.via)
        return true
    }
}
