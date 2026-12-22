import Foundation
import OverSireCore

// ┊ OVERSIRE-977 The filters of the Artifacts page ┊

/// The filters of the Artifacts page (OVERSIRE-977). Only the project is in the path: the ticket and the state stay
/// on the page. `orNil` makes `.artifacts(nil)` and `.artifacts(ArtifactsFilter())` give the same path.
struct ArtifactsFilter: Hashable {
    var project: String?
    var ticket: String?
    var state: ArtifactsStateFilter?

    /// Nil when the three fields are nil, so an empty filter is the plain page.
    var orNil: ArtifactsFilter? { project == nil && ticket == nil && state == nil ? nil : self }
}

/// The state filter of the popup of the Artifacts page. The State cell uses `ArtifactRowModel.state`, so the words of
/// the ticket panel and of the page are the same.
enum ArtifactsStateFilter: String, CaseIterable {
    case draftChanged, noVersion, waiting, published, notPublished

    var title: String {
        switch self {
        case .draftChanged: return "Draft changed"
        case .noVersion: return "No version yet"
        case .waiting: return "Waiting"
        case .published: return "Published"
        case .notPublished: return "Not published"
        }
    }

    func matches(_ row: ArtifactRow) -> Bool {
        switch self {
        case .draftChanged: return (row.draft?.at ?? .distantPast) > row.updatedAt
        case .noVersion: return row.copy == nil
        case .waiting: return row.copy?.state == .waiting
        // A static copy and a private copy are published.
        case .published: return row.copy?.state == .published
        case .notPublished:
            guard let state = row.copy?.state else { return false }
            return state == .refused || state == .failed
        }
    }
}

// One place in the window. The path is the deep link: oversire://<path>.
enum Route: Equatable {
    enum RunFilter: String, CaseIterable { case all, running, failed, linked, unlinked }
    // Lanes is the board of the queue lanes. It has no tab: the Up next group links to it.
    enum WorkTab: String, CaseIterable { case items, epics, review, worktrees, lanes }
    enum ItemTab: String, CaseIterable { case overview, plan, runbook, session, changes, subitems, usage, time, activity }
    enum EpicTab: String, CaseIterable { case overview, steps, items, changes, usage, time, timeline }
    enum InsightsTab: String, CaseIterable { case overview, ci, load, findings, usage }
    enum SettingsPage: String, CaseIterable {
        case general, accounts, projects, agents, runbooks, machines, ai, notifications, logs

        var title: String {
            switch self {
            case .general: return "General"
            case .accounts: return "Accounts and sync"
            case .projects: return "Projects and repos"
            case .agents: return "Agents"
            case .runbooks: return "Runbooks"
            case .machines: return "Machines"
            case .ai: return "AI"
            case .notifications: return "Notifications"
            case .logs: return "Logs"
            }
        }

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .accounts: return "square.stack.3d.up"
            case .projects: return "folder"
            case .agents: return "terminal"
            case .runbooks: return "list.number"
            case .machines: return "desktopcomputer"
            case .ai: return "sparkles"
            case .notifications: return "bell"
            case .logs: return "list.bullet.rectangle"
            }
        }

        // The slugs of the old pages, mapped to their new home. "accounts" was once Projects. It now names its own page.
        static let redirects: [String: (SettingsPage, SettingsTab?, String?)] = [
            "providers": (.accounts, nil, nil), "live": (.accounts, nil, "live"),
            "vendors": (.accounts, nil, "vendors"),
            "repos": (.projects, .repos, nil),
            "linking": (.projects, .linking, nil), "writeback": (.projects, .linking, "writeback"),
            "runtime": (.agents, nil, nil), "orca": (.agents, nil, nil),
            "queue": (.agents, .queue, "queue"), "planner": (.agents, .queue, "planner"), "limits": (.agents, .accounts, "limits"),
            "menubar": (.general, nil, "menubar"), "shortcuts": (.general, nil, "shortcuts"),
        ]
    }
    // The tabs of the Projects and repos page and of the Agents page.
    enum SettingsTab: String, CaseIterable {
        case projects, repos, linking
        case approvals
        // The tabs of the Agents page. The Agents tab has no case: it is the nil tab.
        case accounts, prices, queue, pacing

        var title: String {
            switch self {
            case .projects: return "Projects"
            case .repos: return "Repos"
            case .linking: return "Linking and write-back"
            case .approvals: return "Approvals"
            case .accounts: return "Accounts"
            case .prices: return "Prices"
            case .queue: return "Queue"
            case .pacing: return "Pacing"
            }
        }

        var page: SettingsPage {
            switch self {
            case .approvals, .accounts, .prices, .queue, .pacing: return .agents
            case .projects, .repos, .linking: return .projects
            }
        }

        static func of(_ page: SettingsPage) -> [SettingsTab] { allCases.filter { $0.page == page } }
    }

    case home
    case intake(String?)            // project identifier, nil for all
    case intakeItem(String, String) // project identifier, intake id
    case activity
    case work(WorkTab)
    case runs(RunFilter)
    case run(repo: String, id: String)
    case verifyRun(String)          // Verify run id, for example vr_1b2c
    case conductRun(String)         // conductor run id, for example r-4a44bd
    case prs
    case insights(InsightsTab, focus: String? = nil) // focus: a repo org/name on CI, a finding id on Findings
    case settings(SettingsPage, tab: SettingsTab? = nil, anchor: String? = nil)
    case project(String)            // project identifier, for example FRITZ
    case projectSettings(String, ProjectSettingsSection)
    case item(String, ItemTab)      // item key, for example FRITZ-17
    case epic(String, String, EpicTab) // project identifier, epic id
    case artifacts(ArtifactsFilter?) // the filters of the Artifacts page; only the project is in the path

    var path: String {
        switch self {
        case .home: return "home"
        case .intake(let p): return p.map { "intake/\($0)" } ?? "intake"
        case .intakeItem(let p, let id): return "intake/\(p)/\(id)"
        case .activity: return "activity"
        case .work(let t): return t == .items ? "work" : "work/\(t.rawValue)"
        case .runs(let f): return f == .all ? "runs" : "runs/\(f.rawValue)"
        case .run(let repo, let id): return "run/\(repo)/\(id)"
        case .verifyRun(let id): return "run/verify/\(id)"
        case .conductRun(let id): return "run/conduct/\(id)"
        case .prs: return "prs"
        case .insights(let t, let f):
            return (["insights"] + (t == .overview ? [] : [t.rawValue]) + [f].compactMap { $0 }).joined(separator: "/")
        case .settings(let p, let t, let a):
            return (["settings", p.rawValue] + [t?.rawValue, a].compactMap { $0 }).joined(separator: "/")
        case .project(let k): return "project/\(k)"
        case .projectSettings(let k, let s): return "project/\(k)/settings/\(s.rawValue)"
        case .item(let k, let t): return t == .overview ? "item/\(k)" : "item/\(k)/\(t.rawValue)"
        case .epic(let p, let id, let t): return "epic/\(p)/\(id)/\(t.rawValue)"
        case .artifacts(let f): return f?.project.map { "artifacts/\($0)" } ?? "artifacts"
        }
    }

    var url: URL { URL(string: "oversire://" + path)! }

    // Accepts oversire://item/FRITZ-17, oversire:item/FRITZ-17 and oversire:///item/FRITZ-17.
    init?(url: URL) {
        // cateye is the scheme of the old app. Links to it stay in the tracker.
        guard ["oversire", "cateye"].contains(url.scheme?.lowercased()) else { return nil }
        var parts: [String] = []
        if let host = url.host, !host.isEmpty { parts.append(host) }
        parts += url.path.split(separator: "/").map(String.init)
        if parts.isEmpty, let rest = URLComponents(url: url, resolvingAgainstBaseURL: false)?.path {
            parts = rest.split(separator: "/").map(String.init)
        }
        // settings/agents#queue is the same as settings/agents/queue.
        if let f = url.fragment, !f.isEmpty { parts.append(f) }
        self.init(parts: parts.compactMap { $0.removingPercentEncoding })
    }

    init?(path: String) { self.init(parts: path.split(separator: "/").map(String.init)) }

    /// The route without the URL fragment.
    fileprivate init?(urlPath url: URL) {
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.fragment = nil
        guard let u = c?.url else { return nil }
        self.init(url: u)
    }

    private init?(parts: [String]) {
        guard let head = parts.first?.lowercased() else { return nil }
        let rest = Array(parts.dropFirst())
        switch head {
        case "home": self = .home
        // The Inbox is now Intake, Activity and the Needs you list of Home.
        case "inbox": self = rest.first?.lowercased() == "intake" ? .intake(nil) : .home
        case "intake":
            if rest.count > 1, !rest[1].isEmpty { self = .intakeItem(rest[0].uppercased(), rest[1]) } else { self = .intake(rest.first?.uppercased()) }
        case "activity": self = .activity
        case "work": self = .work(rest.first.flatMap { WorkTab(rawValue: $0.lowercased()) } ?? .items)
        // Old links: My items, Sessions and the Queue (and its Plan page) are tabs of Work now.
        case "mine": self = .work(.items)
        case "sessions", "agents": self = .work(.worktrees)
        case "queue", "plan": self = .work(.lanes)
        case "runs": self = .runs(rest.first.flatMap { RunFilter(rawValue: $0.lowercased()) } ?? .all)
        case "run":
            if rest.count == 2, rest[0].lowercased() == "verify", !rest[1].isEmpty { self = .verifyRun(rest[1]); return }
            if rest.count == 2, rest[0].lowercased() == "conduct", !rest[1].isEmpty { self = .conductRun(rest[1]); return }
            guard rest.count == 3, Int(rest[2]) != nil else { return nil }
            self = .run(repo: rest[0] + "/" + rest[1], id: rest[2])
        case "prs": self = .prs
        case "insights":
            let tab = rest.first.flatMap { InsightsTab(rawValue: $0.lowercased()) } ?? .overview
            let more = rest.dropFirst().filter { !$0.isEmpty }
            switch tab {
            case .ci where more.count >= 2: self = .insights(.ci, focus: more.prefix(2).joined(separator: "/"))
            case .findings where !more.isEmpty: self = .insights(.findings, focus: more.first)
            default: self = .insights(tab)
            }
        case "settings": self = Route.settings(Array(rest.map { $0.lowercased() }))
        case "project":
            guard let k = rest.first, !k.isEmpty else { return nil }
            if rest.count > 1, rest[1].lowercased() == "settings" {
                self = .projectSettings(k.uppercased(), rest.count > 2 ? ProjectSettingsSection(rawValue: rest[2].lowercased()) ?? .appearance : .appearance)
            } else {
                self = .project(k.uppercased())
            }
        case "item":
            guard let k = rest.first, k.contains("-") else { return nil }
            self = .item(k.uppercased(), rest.count > 1 ? ItemTab(rawValue: rest[1].lowercased()) ?? .overview : .overview)
        case "epic":
            guard rest.count > 1, !rest[0].isEmpty, !rest[1].isEmpty else { return nil }
            self = .epic(rest[0].uppercased(), rest[1], rest.count > 2 ? EpicTab(rawValue: rest[2].lowercased()) ?? .overview : .overview)
        case "artifacts":
            if let p = rest.first, !p.isEmpty { self = .artifacts(ArtifactsFilter(project: p.uppercased())) }
            else { self = .artifacts(nil) }
        default: return nil
        }
    }

    // settings/<page>[/<tab>][/<anchor>]. An old slug opens its new home. An unknown page opens General.
    private static func settings(_ rest: [String]) -> Route {
        guard let head = rest.first else { return .settings(.general) }
        var more = rest.dropFirst()
        if let (p, t, a) = SettingsPage.redirects[head] { return .settings(p, tab: t, anchor: more.first ?? a) }
        // The Runbooks page was a tab of Agents (OVERSIRE-1081). agents/runbooks[/anchor] opens the page.
        if head == SettingsPage.agents.rawValue, more.first == SettingsPage.runbooks.rawValue { return .settings(.runbooks, anchor: more.dropFirst().first) }
        guard let p = SettingsPage(rawValue: head) else { return .settings(.general) }
        var tab: SettingsTab?
        if let t = more.first.flatMap(SettingsTab.init(rawValue:)), t.page == p {
            tab = t
            more = more.dropFirst()
        }
        return .settings(p, tab: tab, anchor: more.first)
    }

    // The sidebar entry that shows as selected for this route.
    var sidebarKey: String {
        switch self {
        case .intake, .intakeItem: return "intake"
        case .work: return "work"
        case .runs(let f): return f == .failed ? "runs/failed" : f == .unlinked ? "runs/unlinked" : "runs"
        case .run, .verifyRun: return "runs"
        case .conductRun: return "work"
        case .settings: return "settings"
        case .item(let k, _): return "project/" + (k.split(separator: "-").first.map(String.init) ?? k)
        case .projectSettings(let k, _): return "project/" + k
        case .epic: return "work"
        case .artifacts: return "artifacts"
        case .insights: return "insights"
        default: return path
        }
    }

    // Same page, other tab or filter: the window updates the page in place.
    func samePage(_ other: Route) -> Bool {
        switch (self, other) {
        case (.intake, .intake), (.runs, .runs), (.settings, .settings), (.insights, .insights), (.artifacts, .artifacts): return true
        case (.item(let a, _), .item(let b, _)): return a == b
        case (.intakeItem(let a, _), .intakeItem(let b, _)): return a == b
        case (.run(let a, let x), .run(let b, let y)): return a == b && x == y
        case (.project(let a), .project(let b)): return a == b
        case (.projectSettings(let a, _), .projectSettings(let b, _)): return a == b
        case (.epic(let a, let x, _), .epic(let b, let y, _)): return a == b && x == y
        default: return self == other
        }
    }

    var title: String {
        switch self {
        case .home: return "Home"
        case .intake: return "Intake"
        case .intakeItem: return "Intake item"
        case .activity: return "Activity"
        case .work: return "Work"
        case .runs: return "Runs"
        case .run(_, let id): return "Run \(id)"
        case .verifyRun: return "Verify run"
        case .conductRun: return "Run"
        case .prs: return "Pull requests"
        case .insights: return "Insights"
        case .settings(let p, _, _): return p.title
        case .project(let k): return k
        case .projectSettings: return "Project settings"
        case .item(let k, _): return k
        case .epic: return "Epic"
        case .artifacts: return "Artifacts"
        }
    }

    /// The places above this one, for the title bar.
    var crumbs: [String] {
        switch self {
        case .run(let repo, _): return ["Runs", repo]
        case .verifyRun: return ["Runs"]
        case .conductRun: return ["Work"]
        case .settings: return ["Settings"]
        case .intakeItem(let p, _): return ["Intake", p]
        case .project: return ["Projects"]
        case .projectSettings(let k, _): return ["Projects", k]
        case .item(let k, _):
            guard let dash = k.lastIndex(of: "-") else { return ["Projects"] }
            return ["Projects", String(k[..<dash])]
        case .epic(let p, _, _): return [p, "Epics"]
        default: return []
        }
    }

    // Every route kind once, for the selftest and the palette.
    static let samples: [Route] = [
        .home, .intake(nil), .intake("SLING"), .intakeItem("FRITZ", "i1"), .activity, .work(.items), .work(.epics), .work(.review), .work(.worktrees), .work(.lanes), .runs(.all), .runs(.unlinked),
        .run(repo: "oversire/oversire", id: "123"), .verifyRun("v6"), .verifyRun("v7"), .prs, .artifacts(nil), .insights(.overview), .insights(.ci), .insights(.ci, focus: "oversire/cli"),
        .insights(.load), .insights(.findings), .insights(.usage), .insights(.findings, focus: UIShots.findingID), .settings(.ai), .settings(.general), .settings(.accounts), .settings(.agents),
        .settings(.projects, tab: .repos), .settings(.agents, tab: .queue), .settings(.runbooks),
        .project("FRITZ"), .projectSettings("FRITZ", .appearance), .projectSettings("OVERSIRE", .tests), .projectSettings("OVERSIRE", .sessions), .item("FRITZ-17", .overview), .item("FRITZ-17", .session),
        .item("FRITZ-17", .changes), .item("FRITZ-17", .usage), .item("OVERSIRE-349", .plan), .epic("OVERSIRE", UIShots.epicID.rawValue, .overview),
        .epic("OVERSIRE", UIShots.epicID.rawValue, .steps), .epic("OVERSIRE", UIShots.epicID.rawValue, .changes),
        .epic("OVERSIRE", UIShots.epicID.rawValue, .usage), .conductRun(UIShots.runID),
    ]
}

// Back and forward history of the window, like a browser.
final class Router {
    private(set) var current: Route = .home
    private(set) var backStack: [Route] = []
    private(set) var forwardStack: [Route] = []
    var onChange: ((Route) -> Void)?
    /// Asks before a move to another page. True: it holds the move, and calls `proceed` after a yes.
    var holdLeave: ((Route, _ proceed: @escaping () -> Void) -> Bool)?
    private var leaving = false

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    private func holds(_ r: Route, _ then: @escaping () -> Void) -> Bool {
        guard !leaving, !r.samePage(current), let hold = holdLeave else { return false }
        return hold(r) { [weak self] in
            self?.leaving = true
            then()
            self?.leaving = false
        }
    }

    func go(_ r: Route) {
        guard r != current else { onChange?(r); return }
        if holds(r, { [weak self] in self?.go(r) }) { return }
        // A tab change on the same page replaces the entry, so Back leaves the page.
        if r.samePage(current) { current = r; onChange?(r); return }
        backStack.append(current)
        if backStack.count > 100 { backStack.removeFirst() }
        forwardStack = []
        current = r
        onChange?(r)
    }

    func back() {
        guard let last = backStack.last else { return }
        if holds(last, { [weak self] in self?.back() }) { return }
        let r = backStack.removeLast()
        forwardStack.append(current)
        current = r
        onChange?(r)
    }

    func forward() {
        guard let next = forwardStack.last else { return }
        if holds(next, { [weak self] in self?.forward() }) { return }
        let r = forwardStack.removeLast()
        backStack.append(current)
        current = r
        onChange?(r)
    }
}

/// A route plus a row to show: oversire://work/lanes#OVERSIRE-12.
/// On a settings page the fragment is the section anchor, as before.
struct Target: Equatable {
    var route: Route
    var focus: String?

    init(_ route: Route, focus: String? = nil) {
        self.route = route
        self.focus = focus.flatMap { $0.isEmpty ? nil : $0 }
    }

    var path: String { focus.map { route.path + "#" + $0 } ?? route.path }

    var url: URL { URL(string: "oversire://" + route.path + (focus.map { "#" + ($0.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? $0) } ?? ""))! }

    init?(path: String) {
        let p = path.split(separator: "#", maxSplits: 1).map(String.init)
        guard let r = p.first.flatMap(Route.init(path:)) else { return nil }
        if case .settings = r, p.count == 2 { guard let s = Route(path: p[0] + "/" + p[1]) else { return nil }; self.init(s); return }
        self.init(r, focus: p.count == 2 ? p[1] : nil)
    }

    init?(url: URL) {
        guard let r = Route(urlPath: url) else { return nil }
        if case .settings = r { guard let s = Route(url: url) else { return nil }; self.init(s); return }
        self.init(r, focus: url.fragment?.removingPercentEncoding)
    }
}
