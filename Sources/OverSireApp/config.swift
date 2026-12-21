import Foundation
import AgentBinder
import OverSireCore
import OverSireAI
import OverSireAssistant
import OverSireSync
import AIEngineAgentBinder
import TrackerPlane
import CryptoKit
import os

// ─── Configuration ───────────────────────────────────────────────────────────

struct AppConfig: Codable {
    var repos: [String]
    var orgs: [String]?
    var pollInterval: TimeInterval?
    var pollActiveInterval: TimeInterval?
    var runsPerRepo: Int?
    var filterDefaultBranches: Bool?
    var sortByRecent: Bool?
    var oneRowPerWorkflow: Bool?
    var latestAcrossBranches: Bool?
    var repoColors: [String: Int]?
    var autoUpdate: Bool?
    var relay: RelayConfig?
    var notifications: NotificationSettings?
    var tabs: TabVisibility?
    var projects: ProjectsConfig?
    var ai: AIConfig?
    var general: GeneralConfig?
    var linking: LinkRules?
    var agents: AgentsConfig?
    var logs: LogConfig?
    var accounts: [AccountConfig]?   // one entry for each connected vendor account
    var machines: MachinesConfig?
    var email: String?               // your email in the event rows (OVERSIRE-382)
    var mode: AppMode?               // nil is Full. Local to this Mac, never sent home.
}

/// Full polls the providers itself. A client shows the data of the home Mac and loads no accounts.
enum AppMode: String, Codable {
    case full, client
}

enum ClientMode {
    /// True when this build has the client reader (OVERSIRE-527). Tests and shots turn it off.
    static var supported = true

    /// The gate of each automation. A client never acts, also when it has no group (owner is nil).
    static func mayAct(_ mode: AppMode, owner: Bool?) -> Bool { mode == .full && (owner ?? true) }
}

extension AppConfig {
    /// A client loads no accounts. The file keeps them.
    func accountsToLoad() -> [AccountConfig] {
        mode == .client ? [] : AppEnvironment.accounts(from: self)
    }
}

// How much the AI checks may do. Auto acts only on "looks done". "Looks stuck" always asks.
enum AIMode: String, Codable, CaseIterable {
    case off, ask, auto
    var label: String { self == .off ? "Off" : self == .ask ? "Ask me" : "Auto" }
}

// When a question of a session gets a macOS notification.
enum QuestionNotice: String, Codable, CaseIterable {
    case now, later, never
    var label: String { self == .now ? "At once" : self == .later ? "After 30 min" : "Never" }
    var delay: TimeInterval? { self == .now ? 0 : self == .later ? 1800 : nil }
}

// What an agent may do with CI. An agent can always rerun and start workflows.
struct AgentCIRights: Codable, Equatable {
    var cancel = true       // "Agents can cancel runs"
    var approve = false     // "Agents can approve deployments"

    init(cancel: Bool = true, approve: Bool = false) {
        self.cancel = cancel
        self.approve = approve
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cancel = try c.decodeIfPresent(Bool.self, forKey: .cancel) ?? true
        approve = try c.decodeIfPresent(Bool.self, forKey: .approve) ?? false
    }
}

// What an agent may do with pull requests.
struct AgentPRRights: Codable, Equatable {
    var comment = true
    var review = false          // approve and request changes
    var merge = false
    var close = false
    var deleteBranch = true

    init(comment: Bool = true, review: Bool = false, merge: Bool = false, close: Bool = false, deleteBranch: Bool = true) {
        self.comment = comment
        self.review = review
        self.merge = merge
        self.close = close
        self.deleteBranch = deleteBranch
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        comment = try c.decodeIfPresent(Bool.self, forKey: .comment) ?? true
        review = try c.decodeIfPresent(Bool.self, forKey: .review) ?? false
        merge = try c.decodeIfPresent(Bool.self, forKey: .merge) ?? false
        close = try c.decodeIfPresent(Bool.self, forKey: .close) ?? false
        deleteBranch = try c.decodeIfPresent(Bool.self, forKey: .deleteBranch) ?? true
    }
}

// The queue, the AI checks of agents, the intake agent and the write-back to Plane.
struct AgentsConfig: Codable, Equatable {
    var autoStart = true                // the queue starts the next item when its condition holds
    var slots: [String: Int] = [:]      // project ref key → agents at the same time
    var startLabel = "agent"            // a Plane label that adds the item to the queue
    var botUser = ""                    // a Plane assignee that adds the item to the queue
    var aiMode = AIMode.ask
    var quietMinutes = 10.0             // an agent with no output this long gets a check
    var questionNotice = QuestionNotice.later
    var intakePrompt = AgentsConfig.defaultIntakePrompt
    var intakeScratch = false           // Enhance works in a scratch worktree, not in main
    var enhanceVague = true             // start Enhance for a new intake item with a short note
    var groomPrompt = GroomPrompt.template
    var writeBack = WriteBackConfig()
    var cleanup = CleanupConfig()
    var ci = AgentCIRights()
    var pr = AgentPRRights()

    /// The user template of Contract/prompts/enhance.md.
    static var defaultIntakePrompt: String { EnhancePrompt.template }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? true
        slots = try c.decodeIfPresent([String: Int].self, forKey: .slots) ?? [:]
        startLabel = try c.decodeIfPresent(String.self, forKey: .startLabel) ?? "agent"
        botUser = try c.decodeIfPresent(String.self, forKey: .botUser) ?? ""
        aiMode = try c.decodeIfPresent(AIMode.self, forKey: .aiMode) ?? .ask
        quietMinutes = try c.decodeIfPresent(Double.self, forKey: .quietMinutes) ?? 10
        questionNotice = try c.decodeIfPresent(QuestionNotice.self, forKey: .questionNotice) ?? .later
        // A prompt of the old screen check has {KEY} fields. Enhance needs its own.
        intakePrompt = try c.decodeIfPresent(String.self, forKey: .intakePrompt).flatMap { $0.contains("{KEY}") ? nil : EnhancePrompt.migrate($0) }
            ?? AgentsConfig.defaultIntakePrompt
        intakeScratch = try c.decodeIfPresent(Bool.self, forKey: .intakeScratch) ?? false
        enhanceVague = try c.decodeIfPresent(Bool.self, forKey: .enhanceVague) ?? true
        groomPrompt = try c.decodeIfPresent(String.self, forKey: .groomPrompt) ?? GroomPrompt.template
        writeBack = try c.decodeIfPresent(WriteBackConfig.self, forKey: .writeBack) ?? WriteBackConfig()
        cleanup = try c.decodeIfPresent(CleanupConfig.self, forKey: .cleanup) ?? CleanupConfig()
        ci = try c.decodeIfPresent(AgentCIRights.self, forKey: .ci) ?? AgentCIRights()
        pr = try c.decodeIfPresent(AgentPRRights.self, forKey: .pr) ?? AgentPRRights()
    }

    func slots(_ projectKey: String) -> Int { max(1, slots[projectKey] ?? PlannerSettings.defaultSlots) }
}

// What OverSire may add to Plane. It never changes text of other people.
struct WriteBackConfig: Codable, Equatable {
    var enabled = true
    var links = true                    // add the ChangeRequest, run and worktree links once
    var labels = true                   // agent:working, agent:needs-input, agent:done
    var block = true                    // the OverSire block at the end of the body, between markers
    var sessionComment = true           // one comment with the summary when the session ends
    var moveToReview = false            // set In review when the PR opens

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        links = try c.decodeIfPresent(Bool.self, forKey: .links) ?? true
        labels = try c.decodeIfPresent(Bool.self, forKey: .labels) ?? true
        block = try c.decodeIfPresent(Bool.self, forKey: .block) ?? true
        sessionComment = try c.decodeIfPresent(Bool.self, forKey: .sessionComment) ?? true
        moveToReview = try c.decodeIfPresent(Bool.self, forKey: .moveToReview) ?? false
    }
}

enum Theme: String, Codable, CaseIterable { case system, dark, light }

// Where the app shows: the menu bar icon, the Dock icon, or both.
enum ShowIn: String, Codable, CaseIterable {
    case menu, dock, both
    var dock: Bool { self != .menu }
    var menuBar: Bool { self != .dock }
}

struct GeneralConfig: Codable, Equatable {
    var theme = Theme.dark
    var showIn = ShowIn.both
    var windowKey = KeyShortcut(keyCode: 8, modifiers: 0x1800)   // ⌃⌥C
    var openWindowAtLaunch = false
    var sidebarCollapsed = false
    var smallPopover = true
    var loginItemAsked = false   // the app registered the login item one time

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        theme = try c.decodeIfPresent(Theme.self, forKey: .theme) ?? .dark
        showIn = try c.decodeIfPresent(ShowIn.self, forKey: .showIn) ?? .both
        windowKey = try c.decodeIfPresent(KeyShortcut.self, forKey: .windowKey) ?? KeyShortcut(keyCode: 8, modifiers: 0x1800)
        openWindowAtLaunch = try c.decodeIfPresent(Bool.self, forKey: .openWindowAtLaunch) ?? false
        sidebarCollapsed = try c.decodeIfPresent(Bool.self, forKey: .sidebarCollapsed) ?? false
        smallPopover = try c.decodeIfPresent(Bool.self, forKey: .smallPopover) ?? true
        loginItemAsked = try c.decodeIfPresent(Bool.self, forKey: .loginItemAsked) ?? false
    }
}

// Which transition events create macOS notifications. Omitted legacy config
// fields keep the previous behavior: notify for every start and completion.
struct NotificationSettings: Codable {
    var started = true
    var succeeded = true
    var failed = true
    var cancelled = true
    var other = true
    var problems = false                // a notification when an OverSire problem opens

    init() {}

    // Hand-written config files may omit individual switches.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        problems = try c.decodeIfPresent(Bool.self, forKey: .problems) ?? false
        started = try c.decodeIfPresent(Bool.self, forKey: .started) ?? true
        succeeded = try c.decodeIfPresent(Bool.self, forKey: .succeeded) ?? true
        failed = try c.decodeIfPresent(Bool.self, forKey: .failed) ?? true
        cancelled = try c.decodeIfPresent(Bool.self, forKey: .cancelled) ?? true
        other = try c.decodeIfPresent(Bool.self, forKey: .other) ?? true
    }
}

// One column of the project notification matrix. Omitted switches keep the defaults.
struct NotifyScope: Codable, Equatable {
    var any: Bool
    var mine: Bool
}

struct ProjectNotificationSettings: Codable, Equatable {
    var mention = true
    var comment = NotifyScope(any: false, mine: true)
    var status = NotifyScope(any: false, mine: true)
    var added = NotifyScope(any: true, mine: true)
    var assigned = true
    var closed = NotifyScope(any: false, mine: true)
    var otherFields = NotifyScope(any: false, mine: false)
    var intake = true
    var agentWaiting = true
    var agentDone = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mention = try c.decodeIfPresent(Bool.self, forKey: .mention) ?? true
        comment = try c.decodeIfPresent(NotifyScope.self, forKey: .comment) ?? NotifyScope(any: false, mine: true)
        status = try c.decodeIfPresent(NotifyScope.self, forKey: .status) ?? NotifyScope(any: false, mine: true)
        added = try c.decodeIfPresent(NotifyScope.self, forKey: .added) ?? NotifyScope(any: true, mine: true)
        assigned = try c.decodeIfPresent(Bool.self, forKey: .assigned) ?? true
        closed = try c.decodeIfPresent(NotifyScope.self, forKey: .closed) ?? NotifyScope(any: false, mine: true)
        otherFields = try c.decodeIfPresent(NotifyScope.self, forKey: .otherFields) ?? NotifyScope(any: false, mine: false)
        intake = try c.decodeIfPresent(Bool.self, forKey: .intake) ?? true
        agentWaiting = try c.decodeIfPresent(Bool.self, forKey: .agentWaiting) ?? true
        agentDone = try c.decodeIfPresent(Bool.self, forKey: .agentDone) ?? true
    }

    // The number of switches that differ from other.
    func changes(from other: Self) -> Int {
        let scopes: [KeyPath<Self, NotifyScope>] = [\.comment, \.status, \.added, \.closed, \.otherFields]
        let flags: [KeyPath<Self, Bool>] = [\.mention, \.assigned, \.intake, \.agentWaiting, \.agentDone]
        return scopes.reduce(0) { n, p in n + (self[keyPath: p].any != other[keyPath: p].any ? 1 : 0) + (self[keyPath: p].mine != other[keyPath: p].mine ? 1 : 0) }
            + flags.filter { self[keyPath: $0] != other[keyPath: $0] }.count
    }
}

// A project that does not use the app notification defaults.
struct NotificationOverride: Equatable {
    enum Kind: Equatable { case muted, custom(changes: Int) }
    let key: String
    let kind: Kind
}

enum ProjectView: String, Codable { case board, activity }

/// The fields of ProjectsConfig that the home Mac shares with its clients (OVERSIRE-529). The view fields stay on each Mac.
struct ProjectsShared: Codable, Equatable {
    var workspaces: [PlaneWorkspace]
    var picked: [String]
    var allOf: [String]
    var pollMinutes: Int
    var itemsPerProject: Int
    var hideDoneAfterDays: Int
    var showSubItems: Bool
    var reopenOpenParents: Bool
    var runtime: RuntimeConfig
    var orca: OrcaConfig
    var settings: [String: ProjectLocalSettings]
    var capture: CaptureConfig
}

struct ProjectsConfig: Codable {
    var workspaces: [PlaneWorkspace] = []   // tokens are in the Keychain
    var picked: [String] = []         // project keys "slug/uuid"
    var allOf: [String] = []          // workspace slugs
    var pollMinutes = 5
    var itemsPerProject = 10          // 0 = all
    var hideDoneAfterDays = 1         // 0 = never hide, -1 = always hide
    var showSubItems = false          // also list sub-items as rows. An open item always shows its sub-items
    var reopenOpenParents = true      // ParentGuard: a Done parent with open sub-items goes back to an open state
    var defaultView = ProjectView.board
    var menuDot = true
    var showTab = true
    var notifications = ProjectNotificationSettings()
    var order: [String] = []          // project keys, top to bottom
    var folded: [String] = []         // project keys that show only the header
    var workFolded: Set<String> = ["done"]   // Work › Items section ids that show only the header
    var capture = CaptureConfig()
    var runtime = RuntimeConfig()
    var orca = OrcaConfig()
    var settings: [String: ProjectLocalSettings] = [:]   // by project key ("OVERSIRE")

    init() {}

    /// Drops the picks and the all-of flags of accounts that are not tracker accounts.
    mutating func dropStale(trackers: Set<String>) {
        picked.removeAll { !trackers.contains($0.split(separator: "/").first.map(String.init) ?? "") }
        allOf.removeAll { !trackers.contains($0) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workspaces = try c.decodeIfPresent([PlaneWorkspace].self, forKey: .workspaces) ?? []
        // Keys of GitHub projects ("owner/3") are stale. dropStale removes picks of removed accounts.
        picked = (try c.decodeIfPresent([String].self, forKey: .picked) ?? []).filter { k in
            let parts = k.split(separator: "/")
            return parts.count == 2 && parts[1].count == 36
        }
        allOf = try c.decodeIfPresent([String].self, forKey: .allOf) ?? []
        pollMinutes = min(30, max(2, try c.decodeIfPresent(Int.self, forKey: .pollMinutes) ?? 5))
        itemsPerProject = try c.decodeIfPresent(Int.self, forKey: .itemsPerProject) ?? 10
        hideDoneAfterDays = try c.decodeIfPresent(Int.self, forKey: .hideDoneAfterDays) ?? 1
        showSubItems = try c.decodeIfPresent(Bool.self, forKey: .showSubItems) ?? false
        reopenOpenParents = try c.decodeIfPresent(Bool.self, forKey: .reopenOpenParents) ?? true
        defaultView = try c.decodeIfPresent(ProjectView.self, forKey: .defaultView) ?? .board
        menuDot = try c.decodeIfPresent(Bool.self, forKey: .menuDot) ?? true
        showTab = try c.decodeIfPresent(Bool.self, forKey: .showTab) ?? true
        notifications = try c.decodeIfPresent(ProjectNotificationSettings.self, forKey: .notifications) ?? ProjectNotificationSettings()
        order = try c.decodeIfPresent([String].self, forKey: .order) ?? []
        folded = try c.decodeIfPresent([String].self, forKey: .folded) ?? []
        workFolded = try c.decodeIfPresent(Set<String>.self, forKey: .workFolded) ?? ["done"]
        capture = try c.decodeIfPresent(CaptureConfig.self, forKey: .capture) ?? CaptureConfig()
        orca = try c.decodeIfPresent(OrcaConfig.self, forKey: .orca) ?? OrcaConfig()
        if let r = try c.decodeIfPresent(RuntimeConfig.self, forKey: .runtime) {
            runtime = r
        } else if let old = try? c.decodeIfPresent(RuntimeConfig.self, forKey: .orca) {
            runtime = old   // before Settings › Runtime, orca held agent and prompt
        }
        settings = try c.decodeIfPresent([String: ProjectLocalSettings].self, forKey: .settings) ?? [:]
    }

    var shared: ProjectsShared {
        get {
            ProjectsShared(workspaces: workspaces, picked: picked, allOf: allOf, pollMinutes: pollMinutes, itemsPerProject: itemsPerProject,
                           hideDoneAfterDays: hideDoneAfterDays, showSubItems: showSubItems, reopenOpenParents: reopenOpenParents,
                           runtime: runtime, orca: orca, settings: settings, capture: capture)
        }
        set {
            workspaces = newValue.workspaces
            picked = newValue.picked
            allOf = newValue.allOf
            pollMinutes = newValue.pollMinutes
            itemsPerProject = newValue.itemsPerProject
            hideDoneAfterDays = newValue.hideDoneAfterDays
            showSubItems = newValue.showSubItems
            reopenOpenParents = newValue.reopenOpenParents
            runtime = newValue.runtime
            orca = newValue.orca
            settings = newValue.settings
            capture = newValue.capture
        }
    }

    func local(_ key: String) -> ProjectLocalSettings { settings[key.uppercased()] ?? ProjectLocalSettings() }

    /// The runbook of a project for a role. `.ship`: "Ship with", then Ship, then the first runbook.
    /// `.plan`: "Plan with", then Plan. A removed runbook gives nil; Plan does not fall back to Ship.
    func runbook(for key: String, use: RunbookRole = .ship) -> Runbook? {
        switch use {
        case .ship: return local(key).runbook.flatMap(runtime.runbook) ?? runtime.runbook(Runbook.shipID) ?? runtime.runbooks.first
        case .plan: return local(key).planRunbook.flatMap(runtime.runbook) ?? runtime.runbook(Runbook.planID)
        }
    }

    /// What happens to an item of the project that has no spec. No value: plan it first.
    func noSpec(for key: String) -> NoSpecRule { local(key).noSpec ?? .planFirst }

    /// The read model of project.runbooks: the Plan and Ship runbooks of a project as ids, and the rule for an item with no spec.
    func runbooks(of p: ProjectSummary) -> ProjectRunbooks {
        ProjectRunbooks(project: p.identifier, plan: runbook(for: p.identifier, use: .plan)?.id, ship: runbook(for: p.identifier)?.id,
                        noSpec: noSpec(for: p.identifier).rawValue, agent: local(p.identifier).agent.flatMap { $0.isEmpty ? nil : $0 })
    }

    mutating func setLocal(_ key: String, _ s: ProjectLocalSettings) { settings[key.uppercased()] = s }

    /// Where the sessions of a project open (OVERSIRE-1073). Tab is the default.
    func sessionPlace(_ key: String) -> SessionPlace { local(key).sessionsIn }

    /// The folder where the agent of an item starts in a tab: the bound group of the item, else `.wt/<key>` under the root.
    func workDir(root: String, binding: WorktreeBinding?, key: String) -> String {
        guard let binding else { return (root as NSString).appendingPathComponent(WorktreeBinding.defaultGroup(key)) }
        return binding.group.hasPrefix("/") ? binding.dir : (root as NSString).appendingPathComponent(binding.group)
    }

    // The notification settings of a project. Nil when the project is muted.
    func notifications(for key: String) -> ProjectNotificationSettings? {
        let l = local(key)
        return l.muted ? nil : (l.notifications ?? notifications)
    }

    // The projects that do not use the app notification defaults, by key.
    var notificationOverrides: [NotificationOverride] {
        settings.keys.sorted().compactMap { key in
            let l = settings[key]!
            if l.muted { return NotificationOverride(key: key, kind: .muted) }
            guard let n = l.notifications else { return nil }
            return NotificationOverride(key: key, kind: .custom(changes: n.changes(from: notifications)))
        }
    }

    // The agent, the prompt and the resolved start command for an item. The project settings come first, then the app defaults.
    /// `agent` starts this one time with another agent. The default does not change.
    /// `group` is the bound group folder of the item; nil uses `.wt/<key>`.
    func launch(for item: Item, agent: String? = nil, group: String? = nil) -> (agent: AgentLaunch, prompt: String) {
        let project = item.key.split(separator: "-").dropLast().joined(separator: "-")
        let l = local(project)
        var r = runtime
        if let p = l.prompt, !p.isEmpty { r.prompt = p }
        let a = agent ?? defaultAgent(item.key)
        var start = r.launch(a, name: item.key, key: item.key, title: item.title).withArtifactAccount(artifactTarget(project)?.raw)
        if let m = projectModel(project, agent: a) { start.model = m }
        return (start, SessionPrompt.withSubItemsRule(r.prompt(for: item, group: group)))
    }

    /// The model of the project for its agent (OVERSIRE-1077): nil when the project has none, or when the start names another agent.
    func projectModel(_ key: String, agent: String) -> String? {
        guard agent == defaultAgent(key), let m = local(key).agentModel, !m.isEmpty else { return nil }
        return m
    }

    /// The agent of the project of a key ("ENG-4" or "ENG"), else the default agent.
    func defaultAgent(_ key: String) -> String {
        let project = key.contains("-") ? key.split(separator: "-").dropLast().joined(separator: "-") : key
        return local(project).agent.flatMap { $0.isEmpty ? nil : $0 } ?? runtime.agent
    }

    // The Orca root of a project. `orca.roots` (by "slug/uuid") stays a mirror, because older code reads it.
    func orcaRoot(_ p: ProjectSummary) -> String? {
        orca.roots[p.ref.storeKey].flatMap { $0.isEmpty ? nil : $0 } ?? local(p.identifier).orcaRoot
    }

    mutating func setOrcaRoot(_ p: ProjectSummary, _ path: String?) {
        var l = local(p.identifier)
        l.orcaRoot = path
        setLocal(p.identifier, l)
        orca.roots[p.ref.storeKey] = path
    }

    // Copies each `orca.roots` entry into the settings of its project.
    mutating func migrateRoots(_ projects: [ProjectSummary]) {
        for p in projects {
            guard let root = orca.roots[p.ref.storeKey], !root.isEmpty, local(p.identifier).orcaRoot == nil else { continue }
            var l = local(p.identifier)
            l.orcaRoot = root
            setLocal(p.identifier, l)
        }
    }

    // A local category wins over the category of the tracker status.
    func category(_ o: StatusOption, project key: String) -> StatusCategory {
        settings[key.uppercased()]?.categories[o.id] ?? o.autoCategory
    }

    // Keys in `order` come first. Projects not in it follow by workspace, then title.
    func sorted(_ projects: [ProjectSummary]) -> [ProjectSummary] {
        var rank: [String: Int] = [:]
        for (i, k) in order.enumerated() where rank[k.lowercased()] == nil { rank[k.lowercased()] = i }
        return projects.sorted { a, b in
            let ra = rank[a.ref.storeKey.lowercased()] ?? .max, rb = rank[b.ref.storeKey.lowercased()] ?? .max
            if ra != rb { return ra < rb }
            if a.ref.workspace != b.ref.workspace { return a.ref.workspace < b.ref.workspace }
            return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
        }
    }

    func isFolded(_ key: String) -> Bool { folded.contains { $0.caseInsensitiveCompare(key) == .orderedSame } }

    mutating func setFolded(_ key: String, _ on: Bool) {
        folded.removeAll { $0.caseInsensitiveCompare(key) == .orderedSame }
        if on { folded.append(key) }
    }
}

// Where the icon of a project comes from. Auto takes the first source that exists: tracker, repo, org, letter.
enum IconChoice: Codable, Hashable {
    case auto, upload, tracker, repo(String), org(String), letter

    var raw: String {
        switch self {
        case .auto: return "auto"
        case .upload: return "upload"
        case .tracker: return "tracker"
        case .repo(let r): return "repo:" + r
        case .org(let o): return "org:" + o
        case .letter: return "letter"
        }
    }

    init(raw: String) {
        if raw.hasPrefix("repo:") { self = .repo(String(raw.dropFirst(5))); return }
        if raw.hasPrefix("org:") { self = .org(String(raw.dropFirst(4))); return }
        switch raw {
        case "upload": self = .upload
        case "tracker": self = .tracker
        case "letter": self = .letter
        default: self = .auto
        }
    }

    init(from decoder: Decoder) throws { self.init(raw: try decoder.singleValueContainer().decode(String.self)) }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(raw)
    }
}

typealias ReviewModeChoice = ProjectReview.Choice

/// The review setting of a project (OVERSIRE-615). Old config files have none: they decode to the defaults.
struct ProjectReviewSettings: Codable, Equatable {
    var mode = ReviewModeChoice.auto
    /// The base branch of each repo, by repo folder name. A missing key or an empty value: the GitHub default.
    var bases: [String: String] = [:]
    var merge = MergeMethod.squash
    /// An agent may merge the pull request when CI passes.
    var shipMerges = true
    /// Remove the worktree group after the merge.
    var cleanup = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(ReviewModeChoice.self, forKey: .mode) ?? .auto
        bases = try c.decodeIfPresent([String: String].self, forKey: .bases) ?? [:]
        merge = try c.decodeIfPresent(MergeMethod.self, forKey: .merge) ?? .squash
        let old = try decoder.container(keyedBy: LegacyKeys.self)
        shipMerges = try c.decodeIfPresent(Bool.self, forKey: .shipMerges) ?? old.decodeIfPresent(Bool.self, forKey: .landMerges) ?? true
        cleanup = try c.decodeIfPresent(Bool.self, forKey: .cleanup) ?? true
    }

    /// The key before OVERSIRE-789. It is read, never written.
    private enum LegacyKeys: String, CodingKey { case landMerges }
}

/// What Auto sees in the workspace folder of a project.
enum ReviewModeDetect {
    static let noRoot = "Set the workspace folder in Project settings › Links, or run: oversire project links --root DIR."

    /// A git folder gives `pr`, a folder with many repos gives `local`, no folder gives nil. `exists` takes a path.
    static func detect(root: String?, exists: (String) -> Bool) -> (mode: ReviewMode?, reason: String) {
        guard let root, !root.isEmpty else { return (nil, noRoot) }
        let path = (root as NSString).expandingTildeInPath
        guard exists(path) else { return (.local, "The workspace folder is not on this Mac.") }
        if exists((path as NSString).appendingPathComponent(".git")) { return (.pr, "The workspace folder is one git repo.") }
        return (.local, "The workspace folder holds many repos.")
    }
}

extension ProjectsConfig {
    /// The artifact target of a project (OVERSIRE-700): mac or claude:<name>. Nil: This Mac, the default.
    func artifactTarget(_ project: String) -> ArtifactTargetKind? { local(project).artifacts.flatMap(ArtifactTargetKind.init) }

    /// The account name of the Claude target of the project of a key ("ACME-142" or "ACME"), else nil.
    func claudeAccount(of key: String) -> String? {
        let project = key.contains("-") ? key.split(separator: "-").dropLast().joined(separator: "-") : key
        guard case .claude(let name)? = artifactTarget(project) else { return nil }
        return name
    }

    /// The project targets that the app pushes to each daemon (OVERSIRE-700). Each project with a target names its raw target.
    var artifactTargets: ArtifactTargets {
        var projects: [String: String] = [:]
        for (key, s) in settings {
            if let t = s.artifacts, let kind = ArtifactTargetKind(t) { projects[key] = kind.raw }
        }
        return ArtifactTargets(projects: projects)
    }

    /// The review mode that applies to a project. An explicit choice wins. Nil: Auto cannot tell.
    func effectiveReview(_ p: ProjectSummary, exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> ReviewMode? {
        switch local(p.identifier).review.mode {
        case .local: return .local
        case .pr: return .pr
        case .auto: return ReviewModeDetect.detect(root: orcaRoot(p), exists: exists).mode
        }
    }
}

/// The role of a runbook of a project (OVERSIRE-1079): the runbook that plans an item, or the runbook that ships it.
enum RunbookRole: String, Codable, CaseIterable {
    case plan, ship
}

/// What happens to an item of a project that has no spec: plan it first, or hold it.
enum NoSpecRule: String, Codable, CaseIterable {
    case planFirst = "plan"
    case hold
}

/// The queue rules of a project (OVERSIRE-1092). The start rule applies to the whole lane and wins over the condition of each entry.
struct ProjectQueueSettings: Codable, Equatable {
    /// What happens to a plan that passes its review: it goes on to Ship, or it stops for the user.
    enum AfterPlan: String, Codable, CaseIterable { case ship, stop }

    var startWhen: QueueEntry.Condition = .slot
    var afterPlan: AfterPlan = .ship

    init(startWhen: QueueEntry.Condition = .slot, afterPlan: AfterPlan = .ship) {
        self.startWhen = startWhen
        self.afterPlan = afterPlan
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        startWhen = (try? c.decodeIfPresent(QueueEntry.Condition.self, forKey: .startWhen)) ?? .slot
        afterPlan = (try? c.decodeIfPresent(AfterPlan.self, forKey: .afterPlan)) ?? .ship
    }
}

// Project settings that stay on this Mac. They work the same for each tracker.
struct ProjectLocalSettings: Codable, Equatable {
    var icon = IconChoice.auto
    var color: String?
    var github: [String] = []         // "org" or "owner/repo"
    var orcaRoot: String?
    var branchTemplate: String?       // {key}, {KEY}, {slug}, {title}
    /// The agent of one session of the project. Nil: the default agent of the app.
    var agent: String?
    /// The model of that agent (OVERSIRE-1077), for example a model of an Orca agent. Nil: the model of the agent.
    var agentModel: String?
    var prompt: String?
    /// "Ship with": the runbook that ships an item. Nil: the runbook Ship, then the first runbook.
    var runbook: String?
    /// "Plan with": the runbook that plans an item. Nil: the runbook Plan.
    var planRunbook: String?
    /// What happens to an item with no spec. Nil: plan it first.
    var noSpec: NoSpecRule?
    /// Where the sessions of the project open (OVERSIRE-1073): a pane of a tab in the main workspace, or an own Orca workspace.
    var sessionsIn = SessionPlace.tab
    var notifications: ProjectNotificationSettings?   // nil uses the app default
    var categories: [String: StatusCategory] = [:]   // status id → category
    var hidden = false
    var muted = false
    /// Work › Review shows the code of the sub-items in the row of the parent (OVERSIRE-591).
    var foldSubitems = true
    /// Close an epic when all its items are done (Epic auto-close).
    var closeDoneEpics = true
    /// Where the code of the project is reviewed (OVERSIRE-615).
    var review = ProjectReviewSettings()
    /// Where the new artifacts of the project go (OVERSIRE-700): mac or claude:<name>. Nil: This Mac.
    var artifacts: String?
    /// The queue rules of the project (OVERSIRE-1092). Nil: the defaults.
    var queue: ProjectQueueSettings?

    static let defaultBranch = "{key}/{slug}"

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        icon = try c.decodeIfPresent(IconChoice.self, forKey: .icon) ?? .auto
        color = try c.decodeIfPresent(String.self, forKey: .color)
        github = try c.decodeIfPresent([String].self, forKey: .github) ?? []
        orcaRoot = try c.decodeIfPresent(String.self, forKey: .orcaRoot)
        branchTemplate = try c.decodeIfPresent(String.self, forKey: .branchTemplate)
        agent = try c.decodeIfPresent(String.self, forKey: .agent)
        agentModel = try c.decodeIfPresent(String.self, forKey: .agentModel)
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt)
        runbook = try c.decodeIfPresent(String.self, forKey: .runbook)
        planRunbook = try c.decodeIfPresent(String.self, forKey: .planRunbook)
        noSpec = try c.decodeIfPresent(NoSpecRule.self, forKey: .noSpec)
        sessionsIn = (try? c.decodeIfPresent(SessionPlace.self, forKey: .sessionsIn)) ?? .tab
        // Before OVERSIRE-1079 a project had one default. A user who set Plan (or Plan only) gets Plan to plan and Ship to ship.
        if planRunbook == nil, let old = runbook, ["plan", "plan-only"].contains(old) {
            planRunbook = old
            runbook = nil
        }
        notifications = try c.decodeIfPresent(ProjectNotificationSettings.self, forKey: .notifications)
        categories = try c.decodeIfPresent([String: StatusCategory].self, forKey: .categories) ?? [:]
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        muted = try c.decodeIfPresent(Bool.self, forKey: .muted) ?? false
        foldSubitems = try c.decodeIfPresent(Bool.self, forKey: .foldSubitems) ?? true
        closeDoneEpics = try c.decodeIfPresent(Bool.self, forKey: .closeDoneEpics) ?? true
        review = try c.decodeIfPresent(ProjectReviewSettings.self, forKey: .review) ?? ProjectReviewSettings()
        artifacts = try c.decodeIfPresent(String.self, forKey: .artifacts)
        queue = try? c.decodeIfPresent(ProjectQueueSettings.self, forKey: .queue)
    }

    // The branch name of an item: {key} lowercase, {KEY}, {slug} from the title, {title}.
    func branch(for item: Item) -> String { branch(key: item.key, title: item.title) }

    func branch(key: String, title: String) -> String {
        let slug = title.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }
            .split(separator: "-", omittingEmptySubsequences: true).prefix(6).joined(separator: "-")
        return (branchTemplate?.isEmpty == false ? branchTemplate! : ProjectLocalSettings.defaultBranch)
            .replacingOccurrences(of: "{KEY}", with: key)
            .replacingOccurrences(of: "{key}", with: key.lowercased())
            .replacingOccurrences(of: "{slug}", with: String(slug))
            .replacingOccurrences(of: "{title}", with: title)
    }
}

// Global shortcut that opens the New item sheet. Carbon key code and modifier flags.
struct CaptureConfig: Codable, Equatable {
    var enabled = true
    var keyCode: UInt32 = 45            // N
    var modifiers: UInt32 = 0x1800      // control + option
    var pasteClipboard = true
    var aiTitle = true
    var snap = SnapConfig()
    var session = SessionConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        keyCode = try c.decodeIfPresent(UInt32.self, forKey: .keyCode) ?? 45
        modifiers = try c.decodeIfPresent(UInt32.self, forKey: .modifiers) ?? 0x1800
        pasteClipboard = try c.decodeIfPresent(Bool.self, forKey: .pasteClipboard) ?? true
        aiTitle = try c.decodeIfPresent(Bool.self, forKey: .aiTitle) ?? true
        snap = try c.decodeIfPresent(SnapConfig.self, forKey: .snap) ?? SnapConfig()
        session = try c.decodeIfPresent(SessionConfig.self, forKey: .session) ?? SessionConfig()
    }
}

// The New panel (session, intake or item). The shortcut defaults to ⌃⌥⌘N.
struct SessionConfig: Codable, Equatable {
    var enabled = true
    var keyCode: UInt32 = 45            // N
    var modifiers: UInt32 = 0x1900      // control + option + command
    var intake = true                   // the last value of the check box
    var mode = NewSessionModel.Mode.session  // the last mode of the panel
    var lastProject: String?            // ProjectRef.storeKey
    var maxBytes = 10 * 1024 * 1024     // the total file size of the direct route

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        keyCode = try c.decodeIfPresent(UInt32.self, forKey: .keyCode) ?? 45
        modifiers = try c.decodeIfPresent(UInt32.self, forKey: .modifiers) ?? 0x1900
        intake = try c.decodeIfPresent(Bool.self, forKey: .intake) ?? true
        mode = (try? c.decodeIfPresent(NewSessionModel.Mode.self, forKey: .mode)) ?? .session
        lastProject = try c.decodeIfPresent(String.self, forKey: .lastProject)
        maxBytes = max(1024 * 1024, try c.decodeIfPresent(Int.self, forKey: .maxBytes) ?? 10 * 1024 * 1024)
    }
}

// Snap Basket. The shortcuts default to ⌃⌥⌘S (snap) and ⌃⌥⌘B (basket panel).
struct SnapConfig: Codable, Equatable {
    enum SendMode: String, Codable, CaseIterable {
        case agent, plane, markdown

        var label: String {
            switch self {
            case .agent: return "Draft ticket with agent"
            case .plane: return "Create item in Plane"
            case .markdown: return "Copy as Markdown"
            }
        }
    }

    var enabled = true
    var keyCode: UInt32 = 1             // S
    var modifiers: UInt32 = 0x1900      // control + option + command
    var basketKeyCode: UInt32 = 11      // B
    var basketModifiers: UInt32 = 0x1900
    var voice = true
    var keepDays = 30
    var sendMode = SendMode.agent
    var lastProject: String?
    var panelOrigins: [String: CGPoint] = [:]   // the basket panel place, for each screen

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        keyCode = try c.decodeIfPresent(UInt32.self, forKey: .keyCode) ?? 1
        modifiers = try c.decodeIfPresent(UInt32.self, forKey: .modifiers) ?? 0x1900
        basketKeyCode = try c.decodeIfPresent(UInt32.self, forKey: .basketKeyCode) ?? 11
        basketModifiers = try c.decodeIfPresent(UInt32.self, forKey: .basketModifiers) ?? 0x1900
        voice = try c.decodeIfPresent(Bool.self, forKey: .voice) ?? true
        keepDays = max(1, try c.decodeIfPresent(Int.self, forKey: .keepDays) ?? 30)
        sendMode = (try? c.decodeIfPresent(SendMode.self, forKey: .sendMode)) ?? .agent
        lastProject = try c.decodeIfPresent(String.self, forKey: .lastProject)
        panelOrigins = try c.decodeIfPresent([String: CGPoint].self, forKey: .panelOrigins) ?? [:]
    }
}

// The agent settings of each runtime. `commands` holds only the changed start commands:
// key "intake" for the intake agent, else an agent name.
/// One agent: a base CLI with a model and an effort. The key in `RuntimeConfig.profiles` is the agent name.
struct AgentProfile: Codable, Equatable {
    var cli: String?        // a Harness raw value; nil: terminal only
    var model = ""          // empty: Auto, the default of the CLI
    var effort = ""         // empty: Auto

    static let efforts = ["", "low", "medium", "high", "xhigh", "max"]
    /// The CLIs with no effort flag.
    static let noEffort: Set<String> = ["opencode", "opencode2", "gemini", "cursor"]

    var hasEffort: Bool { cli.map { !Self.noEffort.contains($0) } ?? false }

    static func effortName(_ e: String) -> String { e.isEmpty ? "Auto" : e.prefix(1).uppercased() + e.dropFirst() }

    static let modelFlags = ["--model", "-m"]
    static let effortFlags = ["--effort", "--thinking", "--reasoning-effort", "model_reasoning_effort"]

    /// The words of a template that set the model or the effort. The command wins over the fields.
    static func sets(_ flags: [String], in template: String) -> Bool {
        template.split(whereSeparator: \.isWhitespace).contains { w in
            let bare = w.trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
            return flags.contains { w == $0 || w.hasPrefix($0 + "=") || bare.hasPrefix($0 + "=") }
        }
    }

    /// The flags that the daemon adds to the command in a terminal. The same rules as agent-wire ModelArgs.
    func flags(for c: LaunchCommand) -> [String] {
        guard let cli else { return [] }
        var out: [String] = []
        if !model.isEmpty, !Self.sets(Self.modelFlags, in: c.template) {
            switch cli {
            case "claude", "pi", "copilot", "gemini", "cursor": out += ["--model", model]
            case "codex": out += ["-m", model]
            default: break
            }
        }
        if hasEffort, !effort.isEmpty, !Self.sets(Self.effortFlags, in: c.template) {
            switch cli {
            case "claude", "pi", "copilot": out += ["--effort", effort]
            case "codex": out += ["-c", "model_reasoning_effort=" + (effort == "max" ? "xhigh" : effort)]
            default: break
            }
        }
        return out
    }
}

/// What one start sends: the agent, its base CLI, the model, the effort, the resolved command and the env.
struct AgentLaunch: Equatable {
    var profile: String     // the agent name
    var cli: String         // the base CLI, or the program of a terminal-only agent
    var model: String?
    var effort: String?
    var command: String?
    var env: [String: String] = [:]
    var envSecrets: [String: AgentSecretRef] = [:]
    var runsOn: [String]?   // nil: any machine
    var definedAccount: String?   // the AgentAccountDef id; home adds its env at the start
    var mode: String?
    /// An agent kind of the runtime (OVERSIRE-1077), for example opencode in Orca. The runtime starts the kind itself, so the
    /// launch has no command, no env and no account. `cli` holds the same id.
    var runtimeAgent: String?

    /// Only the terminal runtime can start an agent with no base CLI.
    var terminalOnly: Bool { RuntimeConfig.baseCLI(cli) == nil }

    var hasEnv: Bool { !env.isEmpty || !envSecrets.isEmpty }

    /// The same start with no env, after the user said yes to an old daemon.
    var withoutEnv: AgentLaunch {
        var l = self
        l.env = [:]
        l.envSecrets = [:]
        return l
    }

    /// The runbook form of the start. `command` is the resolved command of the step.
    func spec(command: String?) -> AgentLaunchSpec {
        AgentLaunchSpec(cli: cli, command: command, model: model, effort: effort, profile: profile,
                        definedAccount: definedAccount, mode: mode, env: env.isEmpty ? nil : env, envSecrets: envSecrets.isEmpty ? nil : envSecrets,
                        runtimeAgent: runtimeAgent)
    }

    /// The same start with the Claude account of the artifact target of the project (OVERSIRE-701).
    /// Only a Claude agent with no account of its own takes it. The env stays as it is: home adds the account env at the start.
    func withArtifactAccount(_ target: String?) -> AgentLaunch {
        guard cli == "claude", definedAccount == nil, case .claude(let name)? = target.flatMap(ArtifactTargetKind.init) else { return self }
        var l = self
        l.definedAccount = "claude:" + name
        return l
    }

    /// nil: the agent can run on the machine. Else the reason, for the start menu and the error.
    func refusal(on machine: String) -> String? {
        guard let runsOn, !runsOn.contains(machine) else { return nil }
        return "\(profile) runs only on \(runsOn.joined(separator: ", ")). Run sessions on is \(machine)."
    }
}

extension LaunchRequest {
    mutating func apply(_ l: AgentLaunch) {
        agent = AgentName(rawValue: l.cli)
        model = l.model
        effort = l.effort
        profile = l.profile
        runtimeAgent = l.runtimeAgent
        if let c = l.command { command = c }
        applyEnv(l)
    }

    /// Only the env of the agent: a start with its own command and CLI, as Enhance and Groom.
    mutating func applyEnv(_ l: AgentLaunch) {
        env = l.env.isEmpty ? nil : l.env
        envSecrets = l.envSecrets.isEmpty ? nil : l.envSecrets
        definedAccount = l.definedAccount
        mode = l.mode
    }
}

/// The shared agents of the home store, as the catalog read them last. The id `*` gives the env for all agents.
struct SharedAgents: Equatable {
    var defs: [String: AgentDef] = [:]
    var allEnv: [EnvVar] = []
    var all: AgentDef?

    init(_ records: [AgentDef] = []) {
        for r in records {
            if r.name == AgentDef.allAgents { all = r; allEnv = r.env } else { defs[r.name] = r }
        }
    }
}

struct RuntimeConfig: Codable, Equatable {
    static let defaultPrompt = "work on {url} in worktree group {group}"
    static let intakeKey = "intake"
    static let knownAgents = ["claude", "codex", "opencode"]
    /// The CLIs that an agent can have as its base, in menu order.
    static let baseCLIs = Harness.allBuiltIn.filter { ![.opencode2, .fake, .native].contains($0) }.map(\.rawValue)

    var agent = "claude"
    var prompt = RuntimeConfig.defaultPrompt
    var commands: [String: String] = [:]
    var profiles: [String: AgentProfile] = [:]
    /// The env and the machines of the agents of this Mac only (OVERSIRE-399). Shared agents are in the home store.
    var env: [String: [EnvVar]] = [:]
    var runsOn: [String: [String]] = [:]
    /// The user closed the banner that offers to share the local agents.
    var shareOfferClosed = false
    var snapPrompt = SnapTicket.defaultPrompt   // the prompt of a sent snap basket
    var sessionIntakePrompt = SessionPrompt.intakeDefault
    var sessionFilesPrompt = SessionPrompt.filesDefault
    var refinePrompt = SessionPrompt.refineDefault
    var runbooks: [Runbook] = []
    /// The note of the Plan and Ship split (OVERSIRE-373). Settings › Runbooks shows it until the user closes it.
    var runbookNote: String?
    /// The Fix runbook went into the saved runbooks one time (OVERSIRE-640).
    var fixRunbookAdded = true
    /// The agent that Intake starts. Its command is the Intake command.
    var intakeAgent = RuntimeConfig.intakeKey
    /// The local agents moved to the home store one time (OVERSIRE-887).
    var agentsMigrated = false
    /// The store identities whose agents and accounts went to the home daemon (OVERSIRE-937).
    var homeDefsMoved: [String] = []

    init() { runbooks = defaultRunbooks }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        agent = try c.decodeIfPresent(String.self, forKey: .agent) ?? "claude"
        prompt = try c.decodeIfPresent(String.self, forKey: .prompt) ?? RuntimeConfig.defaultPrompt
        commands = try c.decodeIfPresent([String: String].self, forKey: .commands) ?? [:]
        profiles = try c.decodeIfPresent([String: AgentProfile].self, forKey: .profiles) ?? [:]
        env = try c.decodeIfPresent([String: [EnvVar]].self, forKey: .env) ?? [:]
        runsOn = try c.decodeIfPresent([String: [String]].self, forKey: .runsOn) ?? [:]
        shareOfferClosed = try c.decodeIfPresent(Bool.self, forKey: .shareOfferClosed) ?? false
        snapPrompt = SnapTicket.migrate(try c.decodeIfPresent(String.self, forKey: .snapPrompt) ?? SnapTicket.defaultPrompt)
        sessionIntakePrompt = SessionPrompt.migrate(intake: try c.decodeIfPresent(String.self, forKey: .sessionIntakePrompt) ?? SessionPrompt.intakeDefault)
        sessionFilesPrompt = try c.decodeIfPresent(String.self, forKey: .sessionFilesPrompt) ?? SessionPrompt.filesDefault
        refinePrompt = SessionPrompt.migrate(refine: try c.decodeIfPresent(String.self, forKey: .refinePrompt) ?? SessionPrompt.refineDefault)
        runbookNote = try c.decodeIfPresent(String.self, forKey: .runbookNote)
        intakeAgent = try c.decodeIfPresent(String.self, forKey: .intakeAgent) ?? Self.intakeKey
        agentsMigrated = try c.decodeIfPresent(Bool.self, forKey: .agentsMigrated) ?? false
        homeDefsMoved = try c.decodeIfPresent([String].self, forKey: .homeDefsMoved) ?? []
        if let saved = try c.decodeIfPresent([Runbook].self, forKey: .runbooks) {
            let m = Self.migrate(saved, defaults: defaultRunbooks)
            if let n = m.note { runbookNote = n }
            let f = Self.addFix(m.books, defaults: defaultRunbooks, added: try c.decodeIfPresent(Bool.self, forKey: .fixRunbookAdded) ?? false)
            runbooks = f.books
            fixRunbookAdded = f.added
        } else {
            runbooks = defaultRunbooks
        }
    }

    /// The Harness name of a CLI name or a program path, else nil.
    static func baseCLI(_ program: String) -> String? {
        let p = (program as NSString).lastPathComponent
        let name = p == Harness.cursor.binaryName ? Harness.cursor.rawValue : p
        return baseCLIs.contains(name) ? name : nil
    }

    /// A built-in CLI is its own agent with Auto values. An agent from before OVERSIRE-317 has no profile:
    /// the first word of its command gives the base CLI. The first edit saves the profile.
    /// A local entry wins over a shared agent of the same name.
    /// An agent kind of Orca (`orca:<id>`, OVERSIRE-1077) has the kind as its base CLI.
    func profile(_ agent: String) -> AgentProfile {
        if let p = profiles[agent] { return p }
        if let id = OrcaAgentName.id(agent) { return AgentProfile(cli: id) }
        if let d = sharedDef(agent) { return AgentProfile(cli: d.cli, model: d.model ?? "", effort: d.effort ?? "") }
        return AgentProfile(cli: Self.baseCLI(agent) ?? Self.baseCLI(command(for: agent).program))
    }

    // MARK: Shared agents (OVERSIRE-399)

    /// The catalog sets it from the `agents` collection of the store.
    static var shared = SharedAgents()

    /// The agent has an entry on this Mac. It then hides a shared agent of the same name.
    func isLocal(_ agent: String) -> Bool {
        commands[agent] != nil || profiles[agent] != nil || env[agent] != nil || runsOn[agent] != nil
    }

    /// The shared record of the name, when no local entry hides it.
    func sharedDef(_ agent: String) -> AgentDef? { isLocal(agent) ? nil : Self.shared.defs[agent] }

    /// nil: the agent can run on the machine. Else the reason, for the start menu.
    func refusal(_ agent: String, on machine: String) -> String? {
        AgentLaunch(profile: agent, cli: agent, runsOn: sharedDef(agent)?.runsOn ?? runsOn[agent]).refusal(on: machine)
    }

    /// The local entry as a record. nil: no local entry.
    func localDef(_ agent: String) -> AgentDef? {
        guard isLocal(agent) else { return nil }
        let p = profiles[agent] ?? AgentProfile(cli: Self.baseCLI(agent) ?? commands[agent].flatMap { Self.baseCLI(LaunchCommand($0).program) })
        return AgentDef(name: agent, cli: p.cli, command: commands[agent], model: p.model.isEmpty ? nil : p.model,
                        effort: p.effort.isEmpty ? nil : p.effort, runsOn: runsOn[agent], env: env[agent] ?? [], updatedAt: .distantPast)
    }

    /// Writes a record as the local entry of its name.
    mutating func setLocal(_ d: AgentDef) {
        profiles[d.name] = AgentProfile(cli: d.cli, model: d.model ?? "", effort: d.effort ?? "")
        commands[d.name] = d.command
        env[d.name] = d.env.isEmpty ? nil : d.env
        runsOn[d.name] = d.runsOn
    }

    /// A built-in CLI at Auto values removes the entry. An added agent keeps its entry.
    mutating func setProfile(_ agent: String, _ p: AgentProfile) {
        profiles[agent] = Self.baseCLI(agent) == agent && p == AgentProfile(cli: agent) ? nil : p
    }

    /// Duplicate: the new agent gets the command, the model and the effort of `source`.
    mutating func duplicate(_ source: String, as name: String) {
        commands[name] = command(for: source).template
        profiles[name] = profile(source)
    }

    /// Add: the new agent starts with the default command of its CLI. A nil CLI gives a terminal-only agent.
    mutating func add(_ name: String, cli: String?) {
        commands[name] = cli.map { LaunchCommand.defaultFor(AgentName(rawValue: $0)).template } ?? name
        profiles[name] = AgentProfile(cli: cli)
    }

    mutating func remove(_ name: String) {
        commands[name] = nil
        profiles[name] = nil
        env[name] = nil
        runsOn[name] = nil
    }

    /// The agent with its resolved command and env. A bad template gives a nil command, as before.
    /// `device` is the secret scope of an agent of this Mac only.
    func launch(_ agent: String, name: String, key: String, title: String, device: String = AppEnvironment.appDevice) -> AgentLaunch {
        if let id = OrcaAgentName.id(agent) { return Self.orcaLaunch(id, model: profile(agent).model) }
        let p = profile(agent)
        let c = command(for: agent)
        let shared = sharedDef(agent)
        let own = shared?.env ?? env[agent] ?? []
        let ref = AgentSecretRef(agent: agent, scope: shared == nil ? device : AgentSecretRef.shared)
        let e = AgentEnv.merged(shared: Self.shared.allEnv, agent: own, agentRef: ref, name: name, key: key, title: title)
        return AgentLaunch(profile: agent, cli: p.cli ?? c.program, model: p.cli == nil || p.model.isEmpty ? nil : p.model,
                           effort: p.hasEffort && !p.effort.isEmpty ? p.effort : nil,
                           command: try? c.resolve(name: name, key: key, title: title),
                           env: e.env, envSecrets: e.secrets, runsOn: shared?.runsOn ?? runsOn[agent],
                           definedAccount: shared?.account, mode: shared?.mode?.rawValue)
    }

    /// The start of an agent kind of Orca (OVERSIRE-1077): Orca starts the kind itself with the model, so the launch has no
    /// command, no env and no account.
    static func orcaLaunch(_ id: String, model: String) -> AgentLaunch {
        AgentLaunch(profile: OrcaAgentName.name(id), cli: id, model: model.isEmpty ? nil : model, runtimeAgent: id)
    }

    func command(for agent: String) -> LaunchCommand {
        if let s = saved(agent) { return s }
        if let d = sharedDef(agent), let c = Self.valid(AgentCommand.derived(d).template, agent) { return c }
        return defaultCommand(agent)
    }

    var intakeCommand: LaunchCommand { command(for: intakeAgent) }

    func defaultCommand(_ key: String) -> LaunchCommand {
        key == Self.intakeKey ? .intakeDefault : .defaultFor(AgentName(rawValue: profiles[key]?.cli ?? sharedDef(key)?.cli ?? key))
    }

    // Saves a template. A template at its default removes the entry, except for an added agent: its entry is the agent.
    mutating func setCommand(_ key: String, _ template: String) {
        let t = template.trimmingCharacters(in: .whitespacesAndNewlines)
        let added = !Self.knownAgents.contains(key) && key != Self.intakeKey
        commands[key] = t == defaultCommand(key).template && !added ? nil : t
    }

    /// The agents of the Start and New menus: the CLIs of AgentBinder, then the added agents.
    var startAgents: [String] {
        var out = Self.baseCLIs
        for a in agents where !out.contains(a) { out.append(a) }
        return out
    }

    /// The start menu groups: one for each CLI with more agents, and for claude and codex. The other agents go last, under nil.
    var agentGroups: [(cli: String?, agents: [String])] {
        let all = startAgents
        var groups: [(cli: String?, agents: [String])] = []
        var rest: [String] = []
        for cli in Self.baseCLIs {
            let list = all.filter { profile($0).cli == cli }
            if list.count > 1 || ["claude", "codex"].contains(cli) { groups.append((cli, list)) } else { rest += list }
        }
        rest += all.filter { profile($0).cli == nil }
        return rest.isEmpty ? groups : groups + [(nil, rest)]
    }

    // The known agents, then the added agents and the default agent.
    var agents: [String] {
        var out = Self.knownAgents
        let names = Array(commands.keys) + Array(profiles.keys) + Array(Self.shared.defs.keys) + [agent]
        for k in names.sorted() where k != Self.intakeKey && !out.contains(k) { out.append(k) }
        return out
    }

    /// The agents that the user added or that home shares (OVERSIRE-1077): the agents with no built-in CLI of the same name.
    var addedAgents: Set<String> { Set(agents).subtracting(Self.baseCLIs) }

    /// True when an agent of OverSire starts the name with a model (OVERSIRE-1077): an agent that the user added, or a built-in CLI
    /// with a model flag. The agent kind of Orca with the same name adds nothing, so the pickers do not list it under "From Orca".
    /// opencode stays there: its CLI has no model flag, so only Orca gives it a model.
    static func startsWithModel(_ name: String, added: Set<String>) -> Bool {
        if added.contains(name) { return true }
        return baseCLIs.contains(name) && AgentProfile(cli: name, model: "m").flags(for: LaunchCommand(name)).contains { AgentProfile.modelFlags.contains($0) }
    }

    // A hand-edited bad template falls back to the default.
    private func saved(_ key: String) -> LaunchCommand? { commands[key].flatMap { Self.valid($0, key) } }

    static func valid(_ t: String, _ key: String) -> LaunchCommand? {
        let c = LaunchCommand(t)
        do { try c.validate() } catch {
            log.error("The command of agent \(key, privacy: .public) is not valid (\(String(describing: error), privacy: .public)). OverSire uses the default.")
            return nil
        }
        return c
    }

    /// The read hint for an item whose URL is not http(s). Nil for a web URL.
    static func readHint(for item: Item) -> String? {
        let scheme = URL(string: item.url)?.scheme?.lowercased()
        if scheme == "http" || scheme == "https" { return nil }
        var hint = "Read the item with `oversire item show \(item.key)`."
        if scheme == "bigtimer" {
            hint += " `big-timer-cli issue get \(item.key)` and `big-timer-cli comment list \(item.key)` work too."
        }
        return hint
    }

    // {url}, {group}, {key} (lowercase), {KEY} and {title}. A URL that is not a web page gives the key, and a read hint follows.
    /// `group` is the bound group folder; nil gives `.wt/<key>`.
    func prompt(for item: Item, group: String? = nil) -> String {
        let hint = RuntimeConfig.readHint(for: item)
        let text = (prompt.isEmpty ? RuntimeConfig.defaultPrompt : prompt)
            .replacingOccurrences(of: "{url}", with: hint == nil ? item.url : item.key)
            .replacingOccurrences(of: "{group}", with: group ?? WorktreeBinding.defaultGroup(item.key))
            .replacingOccurrences(of: "{KEY}", with: item.key)
            .replacingOccurrences(of: "{key}", with: item.key.lowercased())
            .replacingOccurrences(of: "{title}", with: item.title)
        guard let hint, !text.contains("oversire item show") else { return text }
        return text + "\n\n" + hint
    }
}

// ▶ starts a Plane item in an Orca terminal. `roots` maps a project key ("slug/uuid")
// to the Orca workspace folder. The environment is per Mac: nil runs on this Mac.
struct OrcaConfig: Codable, Equatable {
    var roots: [String: String] = [:]
    /// The old "Run sessions on" Orca environment. The migration reads it; the config does not save it.
    private(set) var legacyEnvironment: String?

    private enum CodingKeys: String, CodingKey { case roots, environment }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        roots = try c.decodeIfPresent([String: String].self, forKey: .roots) ?? [:]
        legacyEnvironment = try c.decodeIfPresent(String.self, forKey: .environment)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(roots, forKey: .roots)
    }

    // The Orca workspace whose name matches the project: "towertail-workspace" for TOWERTAIL.
    static func guess(_ p: ProjectSummary, _ repos: [RuntimeRepo]) -> String? {
        let names = [p.identifier, p.title].map { $0.lowercased() }.flatMap { [$0 + "-workspace", $0] }
        for n in names { if let r = repos.first(where: { $0.name.lowercased() == n }) { return r.path } }
        return nil
    }
}

enum AIEngineChoice: String, Codable { case apiKey, localCLI }

// What a job does when the local CLI fails. Each fallback goes to the log.
enum AIFallback: String, Codable { case apiKey, wait, skip }

// The API key is in the Keychain, not here.
struct AIConfig: Codable, Equatable {
    var engine = AIEngineChoice.apiKey
    // The local CLI engine (AgentBinder). Empty model or effort uses the default of the CLI.
    var cliHarness = ""
    var cliModel = ""
    var cliEffort = ""
    var cliLimitPause = 90              // jobs pause above this use of a plan window, in percent
    var fallback = AIFallback.apiKey
    var cliVerified = ""                // fingerprint of the last passed test of the CLI
    var format = AIFormat.openai
    var baseURL = ""
    var model = ""
    var effort = "low"                  // OpenAI only. "none" leaves out the field.
    var maxTokens = 1024                // Anthropic only
    var extraContext = ""
    var enabled = false
    var verified = ""                   // fingerprint of the last passed test
    var titleAndFields = true
    var tidy = true
    var pickProject = true
    // Features for agents and CI. Each is a switch in Settings › AI.
    var agentChecks = true              // "looks done" and "looks stuck"
    var intakeAgent = true
    var sessionSummary = true
    var ciExplain = true                // a short cause of a failed run that no agent watches
    var flaky = true                    // mark a run that failed, then passed on the same commit
    var digest = false                  // morning digest on Home
    var digestHour = 8
    var assistant = AssistantConfig()

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        engine = try c.decodeIfPresent(AIEngineChoice.self, forKey: .engine) ?? .apiKey
        cliHarness = try c.decodeIfPresent(String.self, forKey: .cliHarness) ?? ""
        cliModel = try c.decodeIfPresent(String.self, forKey: .cliModel) ?? ""
        cliEffort = try c.decodeIfPresent(String.self, forKey: .cliEffort) ?? ""
        cliLimitPause = try c.decodeIfPresent(Int.self, forKey: .cliLimitPause) ?? 90
        fallback = try c.decodeIfPresent(AIFallback.self, forKey: .fallback) ?? .apiKey
        cliVerified = try c.decodeIfPresent(String.self, forKey: .cliVerified) ?? ""
        format = try c.decodeIfPresent(AIFormat.self, forKey: .format) ?? .openai
        baseURL = try c.decodeIfPresent(String.self, forKey: .baseURL) ?? ""
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? ""
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? "low"
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 1024
        extraContext = try c.decodeIfPresent(String.self, forKey: .extraContext) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        verified = try c.decodeIfPresent(String.self, forKey: .verified) ?? ""
        titleAndFields = try c.decodeIfPresent(Bool.self, forKey: .titleAndFields) ?? true
        tidy = try c.decodeIfPresent(Bool.self, forKey: .tidy) ?? true
        pickProject = try c.decodeIfPresent(Bool.self, forKey: .pickProject) ?? true
        agentChecks = try c.decodeIfPresent(Bool.self, forKey: .agentChecks) ?? true
        // The old "queueOrder" key has no setting now: the map gives the order (OVERSIRE-1095). The decoder ignores the key.
        intakeAgent = try c.decodeIfPresent(Bool.self, forKey: .intakeAgent) ?? true
        sessionSummary = try c.decodeIfPresent(Bool.self, forKey: .sessionSummary) ?? true
        ciExplain = try c.decodeIfPresent(Bool.self, forKey: .ciExplain) ?? true
        flaky = try c.decodeIfPresent(Bool.self, forKey: .flaky) ?? true
        digest = try c.decodeIfPresent(Bool.self, forKey: .digest) ?? false
        digestHour = try c.decodeIfPresent(Int.self, forKey: .digestHour) ?? 8
        assistant = try c.decodeIfPresent(AssistantConfig.self, forKey: .assistant) ?? AssistantConfig()
    }

    var apiKey: APIKeyConfig { APIKeyConfig(format: format, baseURL: baseURL, model: model, effort: effort, maxTokens: maxTokens) }

    var localCLI: LocalCLIConfig {
        LocalCLIConfig(harness: cliHarness, model: cliModel, effort: cliEffort, limitPause: Double(cliLimitPause))
    }

    func fingerprint(key: String) -> String { Self.hash("\(format.rawValue)|\(baseURL)|\(model)|\(key)") }

    var cliFingerprint: String { Self.hash("\(EngineID.localCLI)|\(cliHarness)") }

    private static func hash(_ raw: String) -> String {
        SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // True when Test passed for the current key settings.
    func keyVerified(_ key: String?) -> Bool {
        guard let key, !key.isEmpty, !verified.isEmpty else { return false }
        return verified == fingerprint(key: key)
    }

    var cliVerifiedNow: Bool { !cliHarness.isEmpty && cliVerified == cliFingerprint }

    // True when Test passed for the chosen engine.
    func engineVerified(key: String?) -> Bool { engine == .localCLI ? cliVerifiedNow : keyVerified(key) }

    func isOn(key: String?) -> Bool { enabled && engineVerified(key: key) }
}

// Settings › AI › Assistant. The chat panel uses the same engines as the AI jobs.
struct AssistantConfig: Codable, Equatable {
    enum Source: String, Codable, CaseIterable { case jobs, localCLI = "local-cli", apiKey = "api-key" }

    var source = Source.jobs
    /// outward always asks and settings never runs (decision D).
    var permissions = AssistantPermissions()
    /// A new chat moves the window to the pages that it talks about.
    var follow = true
    /// Opens the panel from any app. No modifiers: no shortcut.
    var hotkey = KeyShortcut(keyCode: 38, modifiers: 0)
    /// Chats with no change for this time go away. Pinned chats stay.
    var retention = ChatRetention.days30

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        source = try c.decodeIfPresent(Source.self, forKey: .source) ?? .jobs
        permissions = try c.decodeIfPresent(AssistantPermissions.self, forKey: .permissions) ?? AssistantPermissions()
        follow = try c.decodeIfPresent(Bool.self, forKey: .follow) ?? true
        hotkey = try c.decodeIfPresent(KeyShortcut.self, forKey: .hotkey) ?? KeyShortcut(keyCode: 38, modifiers: 0)
        retention = try c.decodeIfPresent(ChatRetention.self, forKey: .retention) ?? .days30
    }

    /// The engine that a new chat tries first.
    func engine(jobs: AIEngineChoice) -> EngineID {
        switch source {
        case .jobs: return jobs == .localCLI ? .localCLI : .apiKey
        case .localCLI: return .localCLI
        case .apiKey: return .apiKey
        }
    }
}

// Settings › Logs.
struct LogConfig: Codable, Equatable {
    var keepDays = 7
    var keepAIText = true               // the input and the output of AI jobs
    var debug = false                   // also each poll and each screen read
    var menuMark = true                 // a ▲ on the menu bar light while a problem is open

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keepDays = try c.decodeIfPresent(Int.self, forKey: .keepDays) ?? 7
        keepAIText = try c.decodeIfPresent(Bool.self, forKey: .keepAIText) ?? true
        debug = try c.decodeIfPresent(Bool.self, forKey: .debug) ?? false
        menuMark = try c.decodeIfPresent(Bool.self, forKey: .menuMark) ?? true
    }
}

// Which main tabs are shown. Projects uses ProjectsConfig.showTab.
struct TabVisibility: Codable {
    var actions = true
    var prs = true
    var insights = true
    /// Nil follows the pairing: the Limits tab shows when the Mac is paired with a daemon.
    var limits: Bool?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        actions = try c.decodeIfPresent(Bool.self, forKey: .actions) ?? true
        prs = try c.decodeIfPresent(Bool.self, forKey: .prs) ?? true
        insights = try c.decodeIfPresent(Bool.self, forKey: .insights) ?? true
        limits = try c.decodeIfPresent(Bool.self, forKey: .limits)
    }

    func showsLimits(paired: Bool) -> Bool { limits ?? paired }
}

let CONFIG_DIR  = NSString(string: "~/.config/oversire").expandingTildeInPath
let CONFIG_PATH = (CONFIG_DIR as NSString).appendingPathComponent("config.json")
let REPO_CACHE_PATH = (CONFIG_DIR as NSString).appendingPathComponent("repo-cache.json")
let PROJECT_CACHE_PATH = (CONFIG_DIR as NSString).appendingPathComponent("plane-cache.json")
let PROJECT_STATE_PATH = (CONFIG_DIR as NSString).appendingPathComponent("plane-state.json")
/// The last answer of the home daemon for the agents and the accounts (OVERSIRE-937).
let HOME_DEFS_PATH = (CONFIG_DIR as NSString).appendingPathComponent("home-defs.json")
let QUEUE_PATH = (CONFIG_DIR as NSString).appendingPathComponent("queue.json")
let WRITEBACK_PATH = (CONFIG_DIR as NSString).appendingPathComponent("writeback.json")
let PARENT_GUARD_PATH = (CONFIG_DIR as NSString).appendingPathComponent("parent-guard.json")
let EPIC_AUTOCLOSE_PATH = (CONFIG_DIR as NSString).appendingPathComponent("epic-autoclose.json")
let STATUS_PATH = (CONFIG_DIR as NSString).appendingPathComponent("session-status.json")
let SESSIONS_PATH = (CONFIG_DIR as NSString).appendingPathComponent("sessions.json")
let CI_ASSIST_PATH = (CONFIG_DIR as NSString).appendingPathComponent("ci-assist.json")
let WORK_STATS_PATH = (CONFIG_DIR as NSString).appendingPathComponent("work-stats.json")
let LOGS_DIR = (CONFIG_DIR as NSString).appendingPathComponent("logs")
let PROBLEMS_PATH = (CONFIG_DIR as NSString).appendingPathComponent("problems.json")
let PROJECT_ACTIVITY_PATH = (CONFIG_DIR as NSString).appendingPathComponent("plane-activity.jsonl")
let MIRROR_DIR = (CONFIG_DIR as NSString).appendingPathComponent("mirror")

// REPOS is what the app tracks: PICKED_REPOS plus every repo of PICKED_ORGS.
var REPOS: [String] = []
var PICKED_REPOS: [String] = []
var PICKED_ORGS: [String] = []
var POLL_NORMAL: TimeInterval = 30
var POLL_ACTIVE: TimeInterval = 10
var RUNS_PER_REPO: Int = 10
var FILTER_DEFAULT_BRANCHES: Bool = false
var SORT_BY_RECENT: Bool = true
var ONE_ROW_PER_WORKFLOW: Bool = true
// With ONE_ROW_PER_WORKFLOW, keep only the latest run of each workflow over all branches.
var LATEST_ACROSS_BRANCHES: Bool = false
var REPO_COLORS: [String: Int] = [:]
var AUTO_UPDATE: Bool = true
var NOTIFICATIONS = NotificationSettings()
var TABS = TabVisibility()
var PROJECTS_CFG = ProjectsConfig()
var AI_CFG = AIConfig()
var GENERAL = GeneralConfig()
var LINKING = LinkRules()
var AGENTS = AgentsConfig()
var LOGS_CFG = LogConfig()
var MACHINES = MachinesConfig()
var MY_EMAIL: String?
var ACCOUNTS: [AccountConfig] = []
var MODE: AppMode = .full
/// On a client: the accounts of the file, unchanged. saveConfig writes them back.
var KEPT_ACCOUNTS: [AccountConfig] = []
let DEFAULT_BRANCHES: Set<String> = ["main", "develop"]

let repoPattern = try! NSRegularExpression(pattern: "^[a-zA-Z0-9._-]+/[a-zA-Z0-9._-]+$")

let log = Logger(subsystem: "com.oversire.app", category: "app")

func isValidRepo(_ s: String) -> Bool {
    repoPattern.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
}

/// The two conditions of a save. `read`: loadConfig read the file or found none.
/// `saves`: no load asked for `save: false`. A process that did not read the config (a test)
/// or could not decode it must not overwrite it.
struct ConfigGate: Equatable {
    private(set) var read = false
    private(set) var saves = true
    var canSave: Bool { read && saves }

    mutating func load(save: Bool, usable: Bool) {
        saves = saves && save
        read = read || usable
    }
}

/// Only `loadConfig` changes it.
private(set) var CONFIG_GATE = ConfigGate()
var CONFIG_READ: Bool { CONFIG_GATE.read }

/// `save: false` (`--uishots`): no `saveConfig` call of this process writes the file.
func loadConfig(save: Bool = true) {
    guard let data = FileManager.default.contents(atPath: CONFIG_PATH) else {
        CONFIG_GATE.load(save: save, usable: true)
        return
    }
    guard let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else {
        CONFIG_GATE.load(save: save, usable: false)
        log.error("Cannot decode \(CONFIG_PATH, privacy: .public). OverSire does not save the config.")
        ConfigFile.shared.markBroken("Cannot decode config.json.")
        return
    }
    CONFIG_GATE.load(save: save, usable: true)
    ConfigFile.shared.noteRead(data)
    ConfigFile.shared.markBroken(nil)
    var c = decoded
    if c.mode == .client { ClientSettings.shared.overlay(&c) }
    if adoptAll(c) && save { saveConfig() }
}

/// Sets all globals from a config, at start. Gives true when a migration changed the accounts.
@discardableResult
func adoptAll(_ c: AppConfig) -> Bool {
    PICKED_REPOS = c.repos.filter { isValidRepo($0) }
    PICKED_ORGS = c.orgs ?? []
    REPOS = PICKED_REPOS
    POLL_NORMAL = max(5, c.pollInterval ?? 30)
    POLL_ACTIVE = max(5, c.pollActiveInterval ?? 10)
    RUNS_PER_REPO = min(max(1, c.runsPerRepo ?? 10), 100)
    FILTER_DEFAULT_BRANCHES = c.filterDefaultBranches ?? false
    SORT_BY_RECENT = c.sortByRecent ?? true
    ONE_ROW_PER_WORKFLOW = c.oneRowPerWorkflow ?? true
    LATEST_ACROSS_BRANCHES = c.latestAcrossBranches ?? false
    REPO_COLORS = c.repoColors ?? [:]
    AUTO_UPDATE = c.autoUpdate ?? true
    if let n = c.notifications { NOTIFICATIONS = n }
    if let r = c.relay { RELAY = r }
    if let t = c.tabs { TABS = t }
    if let p = c.projects { PROJECTS_CFG = p }
    if let a = c.ai { AI_CFG = a }
    if let g = c.general { GENERAL = g }
    if let l = c.linking { LINKING = l }
    if let a = c.agents { AGENTS = a }
    if let l = c.logs { LOGS_CFG = l }
    if let m = c.machines { MACHINES = m }
    MY_EMAIL = c.email
    MODE = c.mode ?? .full
    ACCOUNTS = c.accountsToLoad()
    KEPT_ACCOUNTS = MODE == .client ? c.accounts ?? [] : []
    var moved = false
    if MODE == .full {
        PROJECTS_CFG.dropStale(trackers: Set(ACCOUNTS.filter { ENV.registry.descriptor($0.account.provider)?.layer == .tracker }.map(\.account.id)))
        moved = LegacyMigration.moveOrca(&ACCOUNTS, machines: &MACHINES, environment: PROJECTS_CFG.orca.legacyEnvironment)
        AppEnvironment.applyLegacyFields(ACCOUNTS, to: &PROJECTS_CFG)
    }
    ENV.load(ACCOUNTS)
    if moved {
        log.notice("Removed the Orca runtime account. The daemon runs Orca now. Sessions run on \(MACHINES.sessions ?? "this Mac", privacy: .public).")
    }
    return moved
}

/// Sets the globals that a running app takes from a changed file. `mode` is the running mode.
/// Gives the parts that need a restart: the mode, the relay and the machine switch.
func adoptLive(_ new: AppConfig, mode: AppMode) -> Set<ConfigPart> {
    var c = new
    if mode == .client { ClientSettings.shared.overlay(&c) }
    var restart: Set<ConfigPart> = []
    if (c.mode ?? .full) != mode { restart.insert(.mode) }
    if let r = c.relay, !sameJSON(r, RELAY) { restart.insert(.relay) }
    if let m = c.machines, m.enabled != MACHINES.enabled { restart.insert(.machines) }
    adoptShared(c)
    REPOS = PICKED_REPOS
    POLL_NORMAL = max(5, c.pollInterval ?? 30)
    POLL_ACTIVE = max(5, c.pollActiveInterval ?? 10)
    AUTO_UPDATE = c.autoUpdate ?? true
    if let n = c.notifications { NOTIFICATIONS = n }
    if let t = c.tabs { TABS = t }
    if let p = c.projects { PROJECTS_CFG = p }
    if let a = c.ai { AI_CFG = a }
    if let g = c.general { GENERAL = g }
    if let l = c.logs { LOGS_CFG = l }
    if let m = c.machines {
        MACHINES.muted = m.muted
        MACHINES.hooksConsent = m.hooksConsent
    }
    MY_EMAIL = c.email
    if mode == .full {
        let accounts = c.accountsToLoad()
        if accounts != ACCOUNTS {
            ACCOUNTS = accounts
            AppEnvironment.applyLegacyFields(ACCOUNTS, to: &PROJECTS_CFG)
            ENV.load(ACCOUNTS)
            NotificationCenter.default.post(name: AppEnvironment.changed, object: nil)
        }
    } else {
        KEPT_ACCOUNTS = c.accounts ?? []
    }
    return restart
}

func sameJSON<T: Encodable>(_ a: T, _ b: T) -> Bool {
    let e = JSONEncoder()
    e.outputFormatting = .sortedKeys
    return (try? e.encode(a)) == (try? e.encode(b))
}

/// The config of the globals, as saveConfig writes it. On a client, the accounts are the kept ones.
func currentConfig() -> AppConfig {
    var c = AppConfig(repos: PICKED_REPOS.filter { isValidRepo($0) },
                      orgs: PICKED_ORGS.isEmpty ? nil : PICKED_ORGS, pollInterval: POLL_NORMAL,
                      pollActiveInterval: POLL_ACTIVE, runsPerRepo: RUNS_PER_REPO,
                      filterDefaultBranches: FILTER_DEFAULT_BRANCHES, sortByRecent: SORT_BY_RECENT,
                      oneRowPerWorkflow: ONE_ROW_PER_WORKFLOW, latestAcrossBranches: LATEST_ACROSS_BRANCHES,
                      repoColors: REPO_COLORS.isEmpty ? nil : REPO_COLORS, autoUpdate: AUTO_UPDATE,
                      relay: RELAY, notifications: NOTIFICATIONS, tabs: TABS, projects: PROJECTS_CFG, ai: AI_CFG, general: GENERAL, linking: LINKING, agents: AGENTS, logs: LOGS_CFG)
    c.accounts = MODE == .client ? KEPT_ACCOUNTS : ACCOUNTS
    c.mode = MODE == .client ? .client : nil
    c.machines = MACHINES == MachinesConfig() ? nil : MACHINES
    c.email = MY_EMAIL
    return c
}

/// Sets the globals that the home settings cover from a config. The picked repos and orgs are the picks, not REPOS.
func adoptShared(_ c: AppConfig) {
    PICKED_REPOS = c.repos.filter { isValidRepo($0) }
    PICKED_ORGS = c.orgs ?? []
    RUNS_PER_REPO = min(max(1, c.runsPerRepo ?? 10), 100)
    FILTER_DEFAULT_BRANCHES = c.filterDefaultBranches ?? false
    SORT_BY_RECENT = c.sortByRecent ?? true
    ONE_ROW_PER_WORKFLOW = c.oneRowPerWorkflow ?? true
    LATEST_ACROSS_BRANCHES = c.latestAcrossBranches ?? false
    REPO_COLORS = c.repoColors ?? [:]
    if let p = c.projects { PROJECTS_CFG.shared = p.shared }
    if let l = c.linking { LINKING = l }
    if let a = c.agents { AGENTS = a }
    if let a = c.ai { AIJobs(a).apply(to: &AI_CFG) }
    MACHINES.sessions = c.machines?.sessions
}

/// Called after each save. The source app sends the settings doc to the mirror then.
nonisolated(unsafe) var onConfigSaved: () -> Void = {}

/// Called when a save took keys of another process from the file. It adopts them in the running app.
nonisolated(unsafe) var onConfigMerged: (AppConfig) -> Void = { _ = adoptLive($0, mode: MODE) }

func saveConfig() {
    guard CONFIG_GATE.canSave else { return }
    try? FileManager.default.createDirectory(atPath: CONFIG_DIR, withIntermediateDirectories: true)
    if MODE == .full {
        ACCOUNTS = ACCOUNTS.filter { !AppEnvironment.repoProviders.contains($0.account.provider) }
            + AppEnvironment.repoAccounts(repos: PICKED_REPOS.filter(isValidRepo), orgs: PICKED_ORGS)
        AppEnvironment.applyLegacyFields(ACCOUNTS, to: &PROJECTS_CFG)
        ENV.load(ACCOUNTS)
    }
    var c = currentConfig()
    if MODE == .client {
        // The shared sections go to home. This Mac keeps its own sections and the other keys of the file.
        let file = FileManager.default.contents(atPath: CONFIG_PATH).flatMap { try? JSONDecoder().decode(AppConfig.self, from: $0) }
        c = c.clientMerge(file: file ?? c)
        ClientSettings.shared.sync()
    }
    if let data = try? JSONEncoder().encode(c),
       let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
       let pretty = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
        // A client has merged the file already.
        if let saved = ConfigFile.shared.save(pretty, merge: MODE == .full) {
            if !saved.took.isEmpty, let merged = try? JSONDecoder().decode(AppConfig.self, from: saved.data) {
                log.notice("Took the changes of another process: \(saved.took.joined(separator: ", "), privacy: .public).")
                onConfigMerged(merged)
            }
        } else {
            log.error("OverSire did not save config.json. The file has an error or cannot be written.")
        }
    }
    if MODE == .full { onConfigSaved() }
}
