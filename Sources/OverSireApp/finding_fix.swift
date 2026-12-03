import AppKit
import OverSireCore

enum FindingFixError: LocalizedError, Equatable {
    /// No project links the repo. The UI asks for a project.
    case noProject(String)
    case noFixRunbook
    /// The home daemon refused or does not answer.
    case home(String)

    var errorDescription: String? {
        switch self {
        case .noProject(let repo): return "No project links \(repo). Choose a project."
        case .noFixRunbook: return "There is no Fix runbook. Add it again in Settings › Runbooks › Restore defaults."
        case .home(let why): return why
        }
    }
}

/// The fix flow of a finding: make an item, start the Fix runbook, ignore, copy the prompt.
/// Each state change goes through the home daemon, so it gives a `verify.finding.changed` event.
@MainActor
final class FindingFixer {
    static let label = "ci-waste"

    let data: AppData
    let client: () async -> DaemonClient?
    var starter: RunbookStarter
    let resolver: (String) -> String?
    /// The finding after a state change. The default updates VERIFY.
    var apply: (VerifyFinding) -> Void = { VERIFY.apply($0) }
    var pasteboard: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    var review: (ProjectSummary) -> ProjectReview? = { PROJECTS_CFG.review(of: $0) }
    var runbook: () -> Runbook? = { PROJECTS_CFG.runtime.runbook(Runbook.fixID) }
    var clock: () -> Date = Date.init
    /// `agent` when the assistant asks.
    var by: VerifyChangedBy = .human
    /// The actor of the item create.
    var actor: EventActor = .user

    init(data: AppData, client: @escaping () async -> DaemonClient? = { await VERIFY.client() }, starter: RunbookStarter = RunbookStarter(),
         resolver: @escaping (String) -> String? = { ProjectResolver(PROJECTS_CFG).project(forRepo: $0) }) {
        self.data = data
        self.client = client
        self.starter = starter
        self.resolver = resolver
    }

    /// The loaded project of the finding: `project`, else the project that links the repo.
    func snapshot(_ f: VerifyFinding, project: String?) throws -> ProjectSnapshot {
        guard let key = project ?? resolver(f.repo), let snap = data.projectStore.snapshot(key) else { throw FindingFixError.noProject(f.repo) }
        return snap
    }

    /// Makes the item with the finding in its body. The finding stays Open, with the item link.
    func makeItem(_ f: VerifyFinding, project: String?) async throws -> Item {
        let item = try await createItem(f, try snapshot(f, project: project))
        try await set(f, VerifyFindingPatch(state: .open, item: item.key))
        return item
    }

    /// Makes the item, starts the Fix runbook on it, and sets the finding In progress with the item and the run.
    func fixInSession(_ f: VerifyFinding, project: String?) async throws -> RunbookRun {
        guard let book = runbook() else { throw FindingFixError.noFixRunbook }
        let snap = try snapshot(f, project: project)
        let item = try await createItem(f, snap)
        let run = try await starter.start(book, item: item, in: snap.summary)
        try await set(f, VerifyFindingPatch(state: .inProgress, item: item.key, run: run.id.rawValue))
        return run
    }

    /// `days`: nil is always.
    func ignore(_ f: VerifyFinding, reason: String, days: Int?) async throws {
        let until = days.map { clock().addingTimeInterval(Double($0) * 86_400) }
        try await set(f, VerifyFindingPatch(state: .ignored, reason: reason, until: until))
    }

    func copyPrompt(_ f: VerifyFinding) {
        let review = (try? snapshot(f, project: nil)).flatMap { self.review($0.summary) }
        pasteboard(FindingPrompt.text(f, item: f.item, review: review))
    }

    private func set(_ f: VerifyFinding, _ patch: VerifyFindingPatch) async throws {
        guard let c = await client() else { throw FindingFixError.home("The home daemon is not online.") }
        do {
            apply(try await c.setFindingState(f.id, patch, by: by))
        } catch {
            throw FindingFixError.home(DaemonClient.reason(error))
        }
    }

    private func createItem(_ f: VerifyFinding, _ snap: ProjectSnapshot) async throws -> Item {
        let store = data.projectStore
        let key = snap.summary.ref.storeKey
        var labels: (ids: [String], names: [String]) = ([], [])
        if store.has(.labels, in: snap) {
            let all: [StatusOption] = await withCheckedContinuation { c in store.labels(projectKey: key) { c.resume(returning: (try? $0.get()) ?? []) } }
            if let l = all.find(Self.label) { labels = ([l.id], [l.name]) }
        }
        let new = NewItem(projectKey: key, title: FindingText.itemTitle(f), body: FindingText.itemBody(f, review: review(snap.summary)),
                          fieldOptions: [:], labels: labels.ids, parent: nil, labelNames: labels.names)
        let made: Result<MadeItem, ProviderError> = await withCheckedContinuation { c in store.create(new, by: actor) { c.resume(returning: $0) } }
        switch made {
        case .failure(let e): throw e
        case .success(let m):
            guard let item = store.item(key: m.ref.key)?.item else { throw FindingFixError.home("\(m.ref.key) is made, but it is not loaded yet.") }
            return item
        }
    }
}

extension AppWindow {
    /// Opens a new chat with the finding attached and the cursor in the composer. It sends nothing.
    func ask(about f: VerifyFinding) {
        showAssistant()
        guard let p = assistantPanel else { return }
        p.newChat()
        p.composer.add(AssistantAttachment(kind: .finding(f)))
        p.focusComposer()
    }
}
