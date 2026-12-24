import Foundation
import OverSireCore
import OverSireAI

// ─── Session status ──────────────────────────────────────────────────────────
// The home daemon writes the Status of a session with AI (OVERSIRE-1187), and Refresh asks it.
// Without AI, the blocked heuristics of BlockedText run in the app, at a turn end.

struct SessionStatus: Codable, Equatable {
    enum Trigger: String, Codable { case turnEnd, idle, manual, decision }
    enum Handled: String, Codable { case open, approved, held }

    let id: String
    let key: String
    var reply: StatusReply
    var ticks: [Bool]
    let at: Date
    let trigger: Trigger
    var byAI: Bool
    // The facts at read time.
    var phase: SessionState?
    var screen: String?         // the screen fingerprint
    var message: String?        // the hash of the agent message
    var since: Date?            // the screen is the same since then
    var read: String            // what the job read, in words
    var handled = Handled.open
    var snoozedUntil: Date?
    var told: Date?             // the last "Tell the agent"
    var partial: String?        // why the job read the screen only

    var state: StatusReply.State { reply.state }
    var passed: Int { ticks.filter { $0 }.count }

    /// The words of the state: "Looks done", "Blocked on you".
    var word: String {
        switch reply.state {
        case .working: return "Working"
        case .done: return "Looks done"
        case .unfinished: return "Not finished"
        case .blocked: return "Blocked on you"
        case .stuck: return "Looks stuck"
        }
    }

    /// Why the job read the session, in words.
    var cause: String {
        switch trigger {
        case .turnEnd: return "at the turn end"
        case .idle: return "after \(Int(AGENTS.quietMinutes)) min with the same screen"
        case .manual: return "on Refresh"
        case .decision: return "after your decision"
        }
    }

    /// The text that "Tell the agent" sends.
    var report: String {
        var lines = ["Manual check: \(passed) of \(reply.needsYou.count) pass."]
        for (i, s) in reply.needsYou.enumerated() { lines.append("- [\(ticks.indices.contains(i) && ticks[i] ? "x" : " ")] \(s.text)") }
        return lines.joined(separator: "\n")
    }
}

// The blocked heuristics of an agent message. They run when no AI engine is set.
enum BlockedText {
    static let strong = ["need you", "needs you", "i can't do", "i cannot do", "manual check", "your approval",
                         "tell me when", "when you have done", "you need to", "you must", "waiting for your", "your go-ahead"]
    static let weak = ["not set", "still blocked", "not ready yet"]
    static let tellRE = try! NSRegularExpression(pattern: #"\bwhen [^.?!]{1,100}, tell me\b"#, options: [.caseInsensitive])
    static let keyRE = try! NSRegularExpression(pattern: #"\b[A-Z][A-Z0-9]*-\d+\b"#)

    static func strong(_ s: String) -> Bool {
        let l = s.lowercased().replacingOccurrences(of: "’", with: "'")
        return strong.contains { l.contains($0) } || HarnessScreen.matches(tellRE, s)
    }

    static func weak(_ s: String) -> Bool { let l = s.lowercased(); return weak.contains { l.contains($0) } }

    /// The steps when the text asks the user for them. Nil: no clear sign.
    /// A weak sign counts only while the Plane item is open, or when the recap names the user.
    static func read(message: String, turn: String, recap: String?, status: StatusCategory?, key: String = "")
        -> (steps: [StatusReply.Step], blockedBy: [String])? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? turn : message
        let blocks = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let hard = blocks.filter(strong)
        let soft = blocks.filter(weak)
        let recapAsks = recap.map { strong($0) || $0.range(of: #"\byou\b"#, options: [.regularExpression, .caseInsensitive]) != nil } ?? false
        let open = status == nil || status == .todo || status == .progress || status == .blocked
        guard !hard.isEmpty || (!soft.isEmpty && (open || recapAsks)) else { return nil }
        var steps = hard.flatMap { bullets($0) }
        if steps.isEmpty { steps = soft.flatMap { bullets($0) } }
        if steps.isEmpty { steps = (hard + soft).flatMap(sentences).filter { strong($0) || weak($0) } }
        let fallback = kind((hard + soft).joined(separator: "\n"), fallback: "other")
        let out = Array(steps.prefix(8)).map { StatusReply.Step(text: String($0.prefix(200)), kind: kind($0, fallback: fallback)) }
        let own = key.uppercased()
        let blockedBy = text.components(separatedBy: "\n").filter { $0.lowercased().contains("blocked") }.flatMap { l in
            keyRE.matches(in: l, range: NSRange(l.startIndex..., in: l)).compactMap { Range($0.range, in: l).map { String(l[$0]) } }
        }.filter { $0 != own }
        return (out, Array(Set(blockedBy)).sorted())
    }

    static func bullets(_ block: String) -> [String] {
        block.components(separatedBy: "\n").compactMap { l in
            let t = l.trimmingCharacters(in: .whitespaces)
            guard let r = t.range(of: #"^([-*•]|\d+[.)])\s+"#, options: .regularExpression) else { return nil }
            return plain(String(t[r.upperBound...]))
        }
    }

    static func sentences(_ block: String) -> [String] {
        block.replacingOccurrences(of: "\n", with: " ").components(separatedBy: ". ")
            .map { plain($0.trimmingCharacters(in: .whitespaces)) }.filter { !$0.isEmpty }
    }

    static func plain(_ s: String) -> String { s.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }

    static func kind(_ s: String, fallback: String) -> String {
        let l = s.lowercased()
        func has(_ w: [String]) -> Bool { w.contains { l.contains($0) } }
        if has(["secret", "token", "api key", "password", "credential", "not set"]) { return "secret" }
        if has(["approv", "go-ahead", "go ahead"]) { return "approval" }
        if has(["login", "log in", "sign in", "passkey", "oauth"]) { return "login" }
        if has(["deploy", "release", "publish", "upload"]) { return "deploy" }
        if has(["check", "test", "verify", "capture", "permission", "connect", "button", "opens"]) { return "manual-check" }
        return fallback
    }
}

final class StatusJob {
    static let changed = Notification.Name("StatusJobChanged")

    private(set) var statuses: [SessionStatus] = []
    private(set) var reading: Set<String> = []     // keys with a read that runs
    private(set) var errors: [String: String] = [:]
    private let path: String
    let agents: AgentIndex
    private let queue: WorkQueue
    private var world: (workstreams: WorkstreamIndex, store: ProjectStore)?
    var now: () -> Date = Date.init
    var ai: () -> AIClient? = { AIClient.current }
    /// The call to the home daemon. Nil: this Mac has none.
    var daemon: (MemberCallRequest) async throws -> AppCallResult? = { _ in nil }
    /// The event rows of the item tree. The decisions of the user come from them.
    var rows: (String) -> [Event]? = { JOURNAL.rows($0) }
    /// The statuses that the Macs of the user share. The ticks, holds and snoozes stay on each Mac.
    var outputs: AIOutputBook? { didSet { attach() } }
    private var outputsObserver: NSObjectProtocol?

    init(path: String, agents: AgentIndex, queue: WorkQueue) {
        self.path = path
        self.agents = agents
        self.queue = queue
        load()
        agents.blocked = { [weak self] key, a in
            guard let self, let s = self.status(key) else { return false }
            return s.state == .blocked && s.message == a.messageHash && !self.itemDone(key) && self.decided(after: s) == nil
        }
    }

    private func load() {
        guard let d = FileManager.default.contents(atPath: path) else { return }
        do { statuses = try JSONDecoder().decode([SessionStatus].self, from: d) } catch {
            log.error("Status: load of \(self.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            try? FileManager.default.moveItem(atPath: path, toPath: path + ".bad")
        }
    }

    var on: Bool { AGENTS.aiMode != .off && AI_CFG.agentChecks }

    /// The last status of the key.
    func status(_ key: String) -> SessionStatus? {
        let k = key.uppercased()
        return statuses.first { $0.key == k }
    }

    /// True when the tracker item is Completed or Cancelled, and its sub-items are closed.
    private func itemDone(_ key: String) -> Bool { agents.tracked(key) && !agents.open(key) }

    /// The decisions of the user on the key after its last turn, oldest first: an answer or an approval.
    static func decisions(_ rows: [Event], key: String) -> [Event] {
        let k = key.uppercased()
        let own = rows.filter { $0.item?.uppercased() == k }.sorted { ($0.at, $0.seq) < ($1.at, $1.seq) }
        let start = own.lastIndex { [.turnEnded, .turnInterrupted].contains($0.kind) }.map { $0 + 1 } ?? 0
        return own[start...].filter { $0.actorType == .human && [.questionAnswered, .reviewApproved, .reviewUnapproved].contains($0.kind) }
    }

    func decisions(_ key: String) -> [Event] { Self.decisions(rows(key) ?? [], key: key) }

    /// The last decision that is newer than the status.
    func decided(after s: SessionStatus) -> Event? { decisions(s.key).last { $0.at > s.at } }

    /// Why the status is older than the screen or the item, or nil while it holds.
    func outOfDate(_ s: SessionStatus) -> String? {
        // The status job does not read a done item again, so only "Looks done" holds.
        if s.state != .done, itemDone(s.key) { return "Out of date: the item is done" }
        guard let st = agents.state(s.key) else { return "Session closed" }
        if let d = decided(after: s) { return "Out of date: you decided at \(clockFmt.string(from: d.at))" }
        if let w = agents.watch(s.key), let screen = s.screen, w.fingerprint != screen {
            return "Out of date: the screen changed at \(clockFmt.string(from: w.changedAt))"
        }
        if let a = agents.agent(s.key), let m = s.message, m != a.messageHash, st != .working { return "Out of date: a new agent message" }
        return nil
    }

    /// The statuses to act on: Looks done, Not finished and Looks stuck, while they hold.
    var pending: [SessionStatus] {
        agents.agents.keys.compactMap { k -> SessionStatus? in
            guard let s = status(k), s.handled == .open, [.done, .unfinished, .stuck].contains(s.state),
                  let st = agents.state(k), st != .closed, st != .needsInput, st != .limited, outOfDate(s) == nil else { return nil }
            return s
        }.sorted { $0.at > $1.at }
    }

    /// The sessions that wait for steps of the user, without the snoozed ones.
    var blocking: [SessionStatus] {
        agents.agents.compactMap { k, a -> SessionStatus? in
            guard agents.state(k) == .blocked, let s = status(k), s.message == a.messageHash,
                  (s.snoozedUntil ?? .distantPast) < now(), decided(after: s) == nil else { return nil }
            return s
        }.sorted { $0.at > $1.at }
    }

    /// A pending status whose Approve frees the slot of a quiet session.
    static func frees(_ s: SessionStatus) -> Bool { s.state == .done && (s.phase == nil || s.phase == .quiet || s.phase == .done) }

    // MARK: Triggers

    /// Without AI, reads the last message of each turn end for blocked steps. With AI, the home daemon reads.
    func tick(workstreams: WorkstreamIndex, store: ProjectStore) {
        world = (workstreams, store)
        guard !on || ai() == nil else { return }
        for (key, a) in agents.agents where a.phase == .done || a.phase == .waiting {
            guard let st = agents.state(key), st != .closed, st != .limited, !store.isDone(key: key), let w = agents.watch(key),
                  w.readAt >= a.since, status(key)?.message != a.messageHash else { continue }
            let status = store.item(key: key).flatMap { $0.snap.option($0.item.statusOptionId)?.category }
            guard let b = BlockedText.read(message: a.message ?? "", turn: w.turn, recap: w.recap, status: status, key: key) else { continue }
            let r = StatusReply(state: .blocked, headline: w.recap ?? "The agent waits for steps that only you can do.",
                                needsYou: b.steps, blockedBy: b.blockedBy)
            // A read of the same steps keeps their ticks.
            let old = self.status(key)
            let ticks = r.needsYou.map { s in
                old.flatMap { o in o.reply.needsYou.firstIndex(of: s).flatMap { o.ticks.indices.contains($0) ? o.ticks[$0] : nil } } ?? false
            }
            statuses.insert(SessionStatus(id: UUID().uuidString, key: key, reply: r, ticks: ticks, at: now(), trigger: .turnEnd, byAI: false,
                                          phase: st, screen: w.fingerprint, message: a.messageHash, since: w.changedAt,
                                          read: "Read the last agent message"), at: 0)
            save()
        }
    }

    /// Refresh: the home daemon reads each session at once, also while it works.
    func refresh(keys: [String]) {
        let ks = keys.map { $0.uppercased() }.filter { !reading.contains($0) }
        guard !ks.isEmpty else { return }
        reading.formUnion(ks)
        changed()
        Task { @MainActor in
            var failed: String?
            do {
                let r = try await daemon(MemberCallRequest(action: "status.refresh", args: .object(["keys": .array(ks.map { .string($0) })])))
                if let data = r?.data, let d = try? JSONSerialization.data(withJSONObject: data.any),
                   let records = try? DaemonClient.decoder.decode([SessionStatus].self, from: d) { absorb(records) }
                failed = r.map { $0.status == .ok ? nil : $0.summary } ?? "No home daemon."
            } catch { failed = error.localizedDescription }
            for k in ks { errors[k] = failed }
            reading.subtract(ks)
            changed()
        }
    }

    /// The keys that "Status for all" reads: each open session of an item that is not Completed or Cancelled.
    var refreshable: [String] {
        agents.agents.keys.filter { k in
            agents.state(k).map { $0 != .closed && $0 != .limited } ?? false && world?.store.isDone(key: k) != true
        }.sorted()
    }

    // At the first start the newest local status of each key goes to the store. Then the file is a cache only.
    private func attach() {
        outputsObserver.map(NotificationCenter.default.removeObserver)
        guard let outputs else { return }
        var pushed = Set<String>()
        for s in statuses where s.byAI && !pushed.contains(s.key) && !outputs.contains(.sessionStatus, s.key) {
            pushed.insert(s.key)
            outputs.put(.sessionStatus, s.key, hash: s.message ?? "", s, at: s.at, keep: 200)
        }
        outputsObserver = NotificationCenter.default.addObserver(forName: AIOutputBook.changed, object: outputs, queue: .main) { [weak self] _ in self?.absorb() }
        absorb()
    }

    private func absorb() {
        guard let outputs else { return }
        absorb(outputs.all(.sessionStatus, as: SessionStatus.self).map(\.value))
    }

    // A newer shared status of a key goes first.
    private func absorb(_ records: [SessionStatus]) {
        var changed = false
        for var s in records where (status(s.key)?.at ?? .distantPast) < s.at && !statuses.contains(where: { $0.id == s.id }) {
            // The release of a slot stays in the app until OVERSIRE-1296.
            if AGENTS.aiMode == .auto && s.handled == .open && s.phase == .quiet && StatusJob.frees(s) {
                s.handled = .approved
                queue.release(s.key)
            }
            statuses.insert(s, at: 0)
            changed = true
        }
        guard changed else { return }
        statuses.sort { $0.at > $1.at }
        save()
        self.changed()
    }

    // MARK: Actions

    private func update(_ id: String, _ body: (inout SessionStatus) -> Void) {
        guard let i = statuses.firstIndex(where: { $0.id == id }) else { return }
        body(&statuses[i])
        save()
    }

    /// Looks done: frees the slot. Looks stuck: sends the nudge.
    /// A failed nudge keeps the status open and gives the error to done.
    func approve(_ id: String, done: ((ProviderError?) -> Void)? = nil) {
        guard let s = statuses.first(where: { $0.id == id }) else { done?(nil); return }
        if s.state == .stuck, !s.reply.nudge.isEmpty {
            agents.send(s.key, text: s.reply.nudge) { [weak self] err in
                if err == nil { self?.update(id) { $0.handled = .approved } }
                done?(err)
            }
            return
        }
        if s.state == .done, StatusJob.frees(s) { queue.release(s.key) }
        update(id) { $0.handled = .approved }
        done?(nil)
    }

    func approve(all ids: [String]) { ids.forEach { approve($0) } }

    /// Frees the slot instead of a nudge.
    func release(_ id: String) {
        guard let s = statuses.first(where: { $0.id == id }) else { return }
        queue.release(s.key)
        update(id) { $0.handled = .approved }
    }

    func hold(_ id: String) { update(id) { $0.handled = .held } }

    /// Not finished: the developer says that the session waits for them.
    func markBlocked(_ id: String) {
        update(id) { s in
            s.reply.state = .blocked
            if s.reply.needsYou.isEmpty { s.reply.needsYou = s.reply.next.map { StatusReply.Step(text: $0) } }
            s.ticks = s.reply.needsYou.map { _ in false }
        }
    }

    /// Not finished: asks the agent to go on with the open steps.
    func ask(_ id: String, done: ((ProviderError?) -> Void)? = nil) {
        guard let s = statuses.first(where: { $0.id == id }) else { done?(nil); return }
        let open = s.reply.next.map { "- " + $0 }.joined(separator: "\n")
        agents.send(s.key, text: open.isEmpty ? "The goal of \(s.key) is not met yet. Continue." :
                        "The goal of \(s.key) is not met yet. Continue with:\n" + open) { [weak self] err in
            if err == nil { self?.update(id) { $0.handled = .approved } }
            done?(err)
        }
    }

    /// Ticks or clears one step. The ticks stay on this Mac.
    func toggle(_ id: String, step: Int) {
        update(id) { s in
            guard s.reply.needsYou.indices.contains(step) else { return }
            while s.ticks.count < s.reply.needsYou.count { s.ticks.append(false) }
            s.ticks[step].toggle()
        }
    }

    /// Sends "N of M pass" and the checklist to the session. `extra`: a failure report.
    func tell(_ id: String, extra: String = "", done: @escaping (ProviderError?) -> Void) {
        guard let s = statuses.first(where: { $0.id == id }) else { return }
        agents.send(s.key, text: extra.isEmpty ? s.report : s.report + "\n\n" + extra) { [weak self] err in
            if err == nil { self?.update(id) { $0.told = self?.now() } }
            done(err)
        }
    }

    func snooze(_ id: String, for t: TimeInterval = 86400) { update(id) { $0.snoozedUntil = self.now().addingTimeInterval(t) } }

    /// For `--uishots`.
    func seed(_ s: SessionStatus) { statuses.insert(s, at: 0) }

    private func changed() { NotificationCenter.default.post(name: StatusJob.changed, object: self) }

    private func save() {
        statuses = Array(statuses.prefix(200))
        do { try JSONEncoder().encode(statuses).write(to: URL(fileURLWithPath: path), options: .atomic) }
        catch { log.error("Status: save to \(self.path, privacy: .public) failed: \(error.localizedDescription, privacy: .public)") }
        changed()
    }
}
