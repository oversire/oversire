import Cocoa
import OverSireCore
import OverSireAI

// The actions of the app. Buttons, row menus, the ⌘K palette and the commands run them here.
// The specs call the same models as the pages. The models live on the main thread.
final class AppActionCatalog: ActionCatalog, @unchecked Sendable {
    let link: ActionLink
    let all: [ActionSpec]
    private let byId: [String: ActionSpec]

    init(data: AppData, extra: [ActionSpec] = []) {
        let link = ActionLink(data)
        self.link = link
        all = ItemActions(link: link).specs + SessionActions(link: link).specs + QueueActions.specs + RunbookActions(link: link).specs
            + RepoActions().specs + IntakeActions().specs + MachineActions(link: link).specs
            + EpicActions.specs + ProjectActions(link: link).specs
            + CIActions.specs + FindingActions(link: link).specs
            + MemberActions().specs + AppStartupActions(link: link).specs + ReadActions(link: link).specs + AlertActions().specs
            + LimitActions.specs + PriceActions.specs + AgentActions.specs + TimeActions.specs
            + AutopilotActions.specs + ConductActions(link: link).specs
            + VendorAccountActions().specs + CloudActions().specs + extra
        byId = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    func spec(_ id: String) -> ActionSpec? { byId[id] }

    /// Sends an action to the home daemon. The daemon runs it, or sends it to the source app.
    var forward: (@Sendable (MemberCallRequest) async throws -> AppCallResult)?
    /// True in Full mode. The app then sends only the actions with no body.
    var full = false
    /// The name of the machine of the source app.
    var sourceName: @Sendable () -> String = { "home" }
    /// Runs after a forwarded action that worked, with its id. The app pulls the mirror then.
    var forwarded: (@Sendable (String) -> Void)?

    /// The link state of a client, for any thread. Nil in Full mode.
    var linkState: @Sendable () -> ClientLink? = { nil }

    /// True when the app sends the action: it has no body, or a client does not run it on its own Mac.
    func forwards(_ id: String) -> Bool {
        guard forward != nil, let spec = byId[id] else { return false }
        return spec.perform == nil || (!full && !MemberCalls.local.contains(id))
    }

    /// Why a client cannot run the action now, or nil. Only a forwarded action that changes something waits for the link.
    func refusal(_ id: String) -> String? {
        guard forwards(id), let kind = byId[id]?.kind, kind != .read, let link = linkState(), !link.canChange else { return nil }
        return link.refusal(sourceName())
    }

    /// False when a client cannot run the action now. A local action is always available.
    func available(_ id: String) -> Bool { refusal(id) == nil }

    /// The link of a client changed. Off controls look again.
    static let availabilityChanged = Notification.Name("ActionAvailabilityChanged")

    /// The busy text of a button on a client, or nil when the action runs on this Mac or in Full mode.
    func sentText(_ id: String) -> String? { !full && forwards(id) ? "Sent to \(sourceName())…" : nil }

    static let noDaemon = "The OverSire daemon does not answer. Open Settings › Machines."

    /// A live read of a client: `mirror.read` on the source app. It gives the `data` of the answer.
    func read(_ values: [String: JSONValue]) async throws -> JSONValue {
        switch await run("mirror.read", ActionArgs(.object(values))) {
        case .ok(_, let data):
            guard let data else { throw ProviderError.decoding("The source app sent no data.") }
            return data
        case .failed(let m), .notAllowed(let m): throw ProviderError.vendor(code: "read", message: m)
        }
    }

    /// An old home refuses a new action or a new read word. The client tells the user to update it.
    /// An older home also refuses an action that it ran only as a local one.
    private func oldHome(_ refusal: String, action id: String) -> String {
        let old = (refusal.hasPrefix("No action ") && refusal.hasSuffix(".")) || refusal.hasPrefix("mirror.read has no read ")
            || refusal == MemberCalls.localRefusal(id)
        return old ? "Update OverSire on \(sourceName()) to use this." : refusal
    }

    /// Runs a daemon action that has no entry here, as the catalog is frozen.
    func daemon(_ id: String, _ values: [String: JSONValue]) async -> ActionResult {
        guard let forward else { return .notAllowed(Self.noDaemon) }
        return await send(id, ActionArgs(.object(values)), via: forward)
    }

    /// `daemon` with a toast that shows the answer. `done` runs on the main thread.
    func daemonCall(_ id: String, _ values: [String: JSONValue], done: @escaping (ActionResult) -> Void = { _ in }) {
        guard forward != nil else { return }
        Task {
            let r = await daemon(id, values)
            await MainActor.run {
                switch r {
                case .ok(let m, _): ClickToast.show(m, bad: false)
                case .failed(let m), .notAllowed(let m): ClickToast.show(m, bad: true)
                }
                done(r)
            }
        }
    }

    private func send(_ id: String, _ args: ActionArgs, via forward: @Sendable (MemberCallRequest) async throws -> AppCallResult) async -> ActionResult {
        do {
            let r = try await forward(MemberCallRequest(action: id, args: args.values))
            switch r.status {
            case .ok:
                forwarded?(id)
                return .ok(summary: r.summary, data: r.data)
            case .failed: return .failed(r.summary)
            case .notAllowed: return .notAllowed(oldHome(r.summary, action: id))
            }
        } catch let e as ProviderError {
            if case .transport = e { return .failed(full ? Self.noDaemon : "\(sourceName()) is offline. Try again when it is back.") }
            return .failed(e.message)
        } catch let e as StoreNotHome {
            return .failed(e.message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// All actions that a provider supports.
    func specs() async -> [ActionSpec] {
        await link.main([]) { d, done in done(self.supported(d)) }
    }

    func run(_ id: String, _ args: ActionArgs) async -> ActionResult {
        guard let spec = byId[id] else { return .notAllowed("No action \(id).") }
        if let text = refusal(id) { return .notAllowed(text) }
        if let forward, forwards(id) { return await send(id, args, via: forward) }
        guard let perform = spec.perform else { return .notAllowed(Self.noDaemon) }
        return await perform(args)
    }

    /// For a click. `done` runs on the main thread.
    func run(_ id: String, _ values: [String: JSONValue], done: @escaping (ActionResult) -> Void = { _ in }) {
        Task {
            let r = await run(id, ActionArgs(.object(values)))
            await MainActor.run { done(r) }
        }
    }

    /// A user click: an outward action asks first, and a failure shows its reason.
    /// `started` runs after the confirm. `done` runs on the main thread.
    /// `asked`: the click came from a dialog already, so no confirm.
    func click(_ id: String, _ values: [String: JSONValue] = [:], in window: NSWindow?, confirm: String? = nil, asked: Bool = false,
               started: (() -> Void)? = nil, done: ((ActionResult) -> Void)? = nil) {
        guard let spec = byId[id] else { return }
        if let text = refusal(id) {
            MainActor.assumeIsolated { ClickToast.show(text, bad: true) }
            done?(.notAllowed(text))
            return
        }
        let go = {
            started?()
            let sent = self.forwards(id)
            self.run(id, values) { r in
                switch r {
                case .ok(let m, _): if sent { MainActor.assumeIsolated { ClickToast.show(m, bad: false) } }
                case .failed(let m), .notAllowed(let m):
                    if sent { MainActor.assumeIsolated { ClickToast.show(m, bad: true) } } else { AlertConfirm.tell("\(spec.title) did not work", info: m, in: window) }
                }
                done?(r)
            }
        }
        guard !asked, confirm != nil || spec.kind == .outward else { go(); return }
        AlertConfirm.ask(confirm ?? "\(spec.title)?", info: spec.help, button: spec.title, in: window, go)
    }

    func supported(_ d: AppData) -> [ActionSpec] { all.filter { $0.capability.map(d.has) ?? true } }

    /// The ⌘K entries of a route: the actions of its domain. Actions that need args the route does not give stay out.
    func palette(_ route: Route, data: AppData) -> [(ActionSpec, [String: JSONValue])] {
        let subject = route.actionSubject
        return supported(data).compactMap { s in
            guard s.kind != .read, subject.domains.contains(where: { s.id.hasPrefix($0 + ".") }) else { return nil }
            let required = Set(s.input["required"]?.array?.compactMap(\.string) ?? [])
            guard required.isSubset(of: subject.args.keys) else { return nil }
            return (s, subject.args.filter { s.input["properties"]?[$0.key] != nil })
        }
    }
}

extension ActionButton {
    /// Runs a catalog action on click. The button is busy until the action is done.
    convenience init(_ title: String, symbol: String? = nil, style: Style = .plain, action id: String, _ args: [String: JSONValue] = [:],
                     confirm: String? = nil, done: ((ActionResult) -> Void)? = nil) {
        self.init(title, symbol: symbol, style: style)
        follows(id)
        onClick = { [weak self] in
            guard let self, let catalog = (NSApp.delegate as? AppData)?.actions else { return }
            catalog.click(id, args, in: self.window, confirm: confirm, started: { [weak self] in self?.busy(catalog.sentText(id) ?? self?.title ?? "") }) { [weak self] r in
                self?.done()
                done?(r)
            }
        }
    }
}

/// Keeps a control off while a client cannot run an action. It looks again when the link changes.
private final class ActionGate {
    let id: String
    private weak var view: NSView?
    private var token: NSObjectProtocol?
    private var wasEnabled = true
    private var off = false

    init(_ view: NSView, _ id: String) {
        self.view = view
        self.id = id
        token = NotificationCenter.default.addObserver(forName: AppActionCatalog.availabilityChanged, object: nil, queue: .main) { [weak self] _ in self?.apply() }
        apply()
    }

    deinit { token.map(NotificationCenter.default.removeObserver) }

    func apply() {
        guard let view else { return }
        let text = (NSApp?.delegate as? AppData)?.actions.refusal(id)
        switch view {
        case let b as ActionButton: b.gate = text
        case let c as Chiplet: c.gate = text
        case let c as NSControl:
            if text != nil, !off { wasEnabled = c.isEnabled; off = true }
            c.isEnabled = text == nil ? (off ? wasEnabled : c.isEnabled) : false
            if text == nil { off = false }
            c.toolTip = text ?? c.toolTip
        default: break
        }
    }
}

private var gateKey = 0

extension NSView {
    /// Turns the control off while a client cannot run the action `id`. The tooltip tells why.
    @discardableResult
    func follows(_ id: String) -> Self {
        objc_setAssociatedObject(self, &gateKey, ActionGate(self, id), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return self
    }
}

extension Route {
    /// The action domains of the page, and the args that the page gives.
    var actionSubject: (domains: [String], args: [String: JSONValue]) {
        switch self {
        case .item(let key, _): return (["item", "session", "queue", "status", "runbook"], ["key": .string(key)])
        case .project(let key): return (["project", "item"], ["project": .string(key)])
        case .intake(let key): return (["intake"], key.map { ["project": .string($0)] } ?? [:])
        case .intakeItem(let key, let id): return (["intake"], ["project": .string(key), "id": .string(id)])
        case .run(let repo, let id): return (["run"], ["repo": .string(repo), "runId": .string(id)])
        case .epic(let p, let id, _): return (["epic", "conduct"], ["project": .string(p), "epic": .string(id)])
        case .conductRun(let id): return (["conduct"], ["run": .string(id)])
        case .work(.epics): return (["epic"], [:])
        case .work(.lanes): return (["queue", "plan"], [:])
        case .work: return (["worktree"], [:])
        case .settings(.machines, _, _): return (["machine"], [:])
        default: return ([], [:])
        }
    }
}

/// The way from an action to the app. It holds the app weakly.
final class ActionLink: @unchecked Sendable {
    weak var data: AppData?
    init(_ data: AppData) { self.data = data }

    /// Runs `body` on the main thread and waits for its answer. A second answer is dropped.
    func main<T>(_ closed: T, _ body: @escaping (AppData, @escaping (T) -> Void) -> Void) async -> T {
        await withCheckedContinuation { (c: CheckedContinuation<T, Never>) in
            DispatchQueue.main.async {
                guard let d = self.data else { c.resume(returning: closed); return }
                var done = false
                body(d) { v in
                    guard !done else { return }
                    done = true
                    c.resume(returning: v)
                }
            }
        }
    }

    func run(_ body: @escaping (AppData, @escaping (ActionResult) -> Void) -> Void) async -> ActionResult {
        await main(.failed("The app is closing."), body)
    }

    /// Runs `body` with the loaded item of the `key` arg.
    func item(_ a: ActionArgs, _ body: @escaping (AppData, (key: String, snap: ProjectSnapshot, item: Item), @escaping (ActionResult) -> Void) -> Void) async -> ActionResult {
        guard let key = a.string("key")?.uppercased(), !key.isEmpty else { return .notAllowed("Give the key of an item, for example OVERSIRE-12.") }
        return await run { d, done in
            guard let found = d.projectStore.item(key: key) else { done(.notAllowed("OverSire has no loaded item \(key).")); return }
            body(d, found, done)
        }
    }

    /// The refusal for a feature that the tracker of the project does not have, for example "Big Timer has no links."
    static func unsupported(_ snap: ProjectSnapshot, _ what: String) -> ActionResult {
        .notAllowed("\(ENV.trackerName(snap.summary.ref.account)) has no \(what).")
    }

    /// The result of a ProjectStore write.
    static func stored(_ d: AppData, _ ok: Bool, _ summary: String) -> ActionResult {
        ok ? .ok(summary: summary) : .failed(d.projectStore.lastError ?? "The tracker did not take the change.")
    }
}

extension ActionSpec {
    /// `args` with the arrays in `objects` holding objects in place of strings.
    static func args(_ properties: [String: (String, String)], required: [String] = [], objects: [String]) -> JSONValue {
        guard case .object(var schema) = args(properties, required: required), case .object(var props)? = schema["properties"] else { return .null }
        for k in objects {
            guard case .object(var o)? = props[k] else { continue }
            o["items"] = .object(["type": .string("object")])
            props[k] = .object(o)
        }
        schema["properties"] = .object(props)
        return .object(schema)
    }
}

extension ActionArgs {
    /// An array of strings, or one string with commas.
    func list(_ key: String) -> [String] {
        if let a = self[key]?.array { return a.compactMap(\.string) }
        return string(key)?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
    }
}

/// An option of a field, found by id or by name.
extension Array where Element == StatusOption {
    func find(_ s: String) -> StatusOption? {
        first { $0.id == s } ?? first { $0.name.caseInsensitiveCompare(s) == .orderedSame }
    }

    var names: String { map(\.name).joined(separator: ", ") }
}

extension ProjectSnapshot {
    /// A status by id, by name, or by category word: todo, progress, review, blocked or done.
    func status(named s: String) -> StatusOption? {
        if let o = statusOptions.find(s) { return o }
        switch s.lowercased() {
        case "todo": return firstState(group: "unstarted", else: .todo)
        case "progress": return firstState(group: "started", else: .progress)
        case "review": return statusOptions.first { $0.category == .review }
        case "blocked": return statusOptions.first { $0.category == .blocked }
        case "done": return firstState(group: "completed", else: .done)
        default: return nil
        }
    }
}
