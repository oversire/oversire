import Cocoa

// The sections of the settings pages. A route anchor and the search scroll to them.
enum SettingsAnchor: String, CaseIterable {
    case appearance, menubar, runs, capture, startup, shortcuts
    case services, vendors, live
    case projects, refresh, repos, linking, writeback
    case sessions, agentsList = "agents", agentAccounts = "accounts", importAccounts = "import", queue, limits, worktrees, agentCI = "agent-ci", agentPR = "agent-pr", planner, runbooks, prices
    case approvals, alwaysAsk = "always-ask", keepGoing = "keep-going", afterLimit = "after-limit"
    case pacing, paceAccounts = "pace-accounts"
    case mode, thisMac = "this-mac", joinOnly = "join-only", found, machines, devices, verify, runtimes, hooks, daemon
    case engine, localCLI = "local-cli", apiKey = "api-key", use, assistant, cloudAI = "cloud-ai"
    case cloudAlerts = "cloud-alerts", alertChannels = "alert-channels", recentAlerts = "recent-alerts"
    case ci, tracker, mentions, oversire, overrides
    case problems, log, logSettings = "log-settings"

    var title: String {
        switch self {
        case .appearance: return "Appearance"
        case .menubar: return "Menu bar popover"
        case .runs: return "Runs and items"
        case .capture: return "Quick capture and snap"
        case .startup: return "Startup and updates"
        case .shortcuts: return "Keyboard shortcuts"
        case .services: return "Services"
        case .vendors: return "Vendor CLIs"
        case .live: return "Live updates"
        case .projects: return "Projects"
        case .refresh: return "Refresh"
        case .repos: return "Repos"
        case .linking: return "Link an item to code when"
        case .writeback: return "Write back to the tracker"
        case .sessions: return "New sessions"
        case .agentsList: return "Agents"
        case .agentAccounts: return "Accounts"
        case .importAccounts: return "Import accounts"
        case .queue: return "Queue"
        case .limits: return "Limit steps"
        case .worktrees: return "Worktrees"
        case .agentCI: return "CI"
        case .agentPR: return "Pull requests"
        case .planner: return "Intake and planner"
        case .runbooks: return "Runbooks"
        case .prices: return "Prices"
        case .approvals: return "Approvals"
        case .alwaysAsk: return "Always ask me"
        case .keepGoing: return "Keep going"
        case .afterLimit: return "Resume after a usage limit"
        case .pacing: return "Pacing"
        case .paceAccounts: return "Accounts"
        case .mode: return "Mode"
        case .thisMac: return "This Mac"
        case .joinOnly: return "Use other machines only"
        case .found: return "Found on your tailnet"
        case .machines: return "My machines"
        case .devices: return "Paired devices"
        case .verify: return "Verify"
        case .runtimes: return "Agent runtimes"
        case .hooks: return "Agent hooks on this Mac"
        case .daemon: return "Daemon"
        case .engine: return "Engine"
        case .localCLI: return "Local CLI"
        case .apiKey: return "API key"
        case .use: return "Use AI for"
        case .assistant: return "Assistant"
        case .cloudAI: return "Cloud AI"
        case .cloudAlerts: return "Cloud alerts"
        case .alertChannels: return "Channels"
        case .recentAlerts: return "Recent alerts"
        case .ci: return "CI runs"
        case .tracker: return "Tracker items"
        case .mentions: return "Agents and mentions"
        case .oversire: return "OverSire"
        case .overrides: return "Project overrides"
        case .problems: return "Problems"
        case .log: return "Log"
        case .logSettings: return "Log settings"
        }
    }

    var page: Route.SettingsPage {
        switch self {
        case .appearance, .menubar, .runs, .capture, .startup, .shortcuts: return .general
        case .services, .vendors, .live: return .accounts
        case .projects, .refresh, .repos, .linking, .writeback: return .projects
        case .sessions, .agentsList, .agentAccounts, .importAccounts, .queue, .limits, .worktrees, .agentCI, .agentPR, .planner, .prices, .approvals, .alwaysAsk, .keepGoing, .afterLimit,
             .pacing, .paceAccounts: return .agents
        case .runbooks: return .runbooks
        case .mode, .thisMac, .joinOnly, .found, .machines, .devices, .verify, .runtimes, .hooks, .daemon: return .machines
        case .engine, .localCLI, .apiKey, .use, .assistant, .cloudAI: return .ai
        case .cloudAlerts, .alertChannels, .recentAlerts, .ci, .tracker, .mentions, .oversire, .overrides: return .notifications
        case .problems, .log, .logSettings: return .logs
        }
    }

    var tab: Route.SettingsTab? {
        switch self {
        case .projects, .refresh: return .projects
        case .repos: return .repos
        case .linking, .writeback: return .linking
        case .prices: return .prices
        case .queue, .worktrees, .agentCI, .agentPR, .planner: return .queue
        case .limits, .agentAccounts, .importAccounts: return .accounts
        case .approvals, .alwaysAsk, .keepGoing, .afterLimit: return .approvals
        case .pacing, .paceAccounts: return .pacing
        default: return nil
        }
    }

    var route: Route { .settings(page, tab: tab, anchor: rawValue) }
    var id: NSUserInterfaceItemIdentifier { NSUserInterfaceItemIdentifier("anchor-" + rawValue) }
    // "Page › Tab › Section", without the section when it has the tab name or the page name.
    var path: String { ([page.title, tab?.title].compactMap { $0 } + (tab?.title == title || page.title == title ? [] : [title])).joined(separator: " › ") }
}

// One row on the settings pages, for the search.
struct SettingsIndex {
    struct Entry: Equatable {
        let title: String
        let anchor: SettingsAnchor
        let keywords: [String]
        init(_ title: String, _ anchor: SettingsAnchor, _ keywords: String = "") {
            self.title = title
            self.anchor = anchor
            self.keywords = keywords.split(separator: " ").map(String.init)
        }
    }

    // A section entry for each anchor, then the rows. Add an entry when you add a row.
    static let entries: [Entry] = SettingsAnchor.allCases.map { Entry($0.title, $0) } + [
        Entry("Theme", .appearance, "dark light system color"),
        Entry("Show OverSire in", .appearance, "dock menu bar icon"),
        Entry("Small popover", .menubar, "compact size"),
        Entry("Tabs", .menubar, "runs pull requests projects insights limits"),
        Entry("Blue dot on the menu bar icon", .menubar, "badge unread"),
        Entry("One row per workflow", .runs, "actions group"),
        Entry("Menu bar view", .runs, "by project activity board panel"),
        Entry("Items per project", .runs, "limit count"),
        Entry("Hide Done items", .runs, "closed completed"),
        Entry("List sub-items as rows", .runs, "children"),
        Entry("New item from any app", .capture, "quick capture hotkey"),
        Entry("New item shortcut", .capture, "hotkey key"),
        Entry("Put the clipboard text in the description", .capture, "paste"),
        Entry("Write the title with AI at once", .capture, "ai"),
        Entry("Snap shortcuts", .capture, "screenshot hotkey"),
        Entry("Take a snap", .capture, "screenshot"),
        Entry("Show the basket", .capture, "screenshot"),
        Entry("Speak notes", .capture, "voice dictation"),
        Entry("Send the basket with", .capture, "screenshot agent"),
        Entry("Keep history", .capture, "screenshot days"),
        Entry("New session from any app", .capture, "agent terminal orca hotkey prompt"),
        Entry("New session shortcut", .capture, "hotkey key agent"),
        Entry("Create intake item by default", .capture, "new session"),
        Entry("File limit without intake", .capture, "new session size upload"),
        Entry("Open OverSire at login", .startup, "login item launch boot restart start"),
        Entry("Open OverSire for agent calls", .startup, "daemon agent cli auto open closed"),
        Entry("Open the window at launch", .startup, "login start"),
        Entry("Download updates automatically", .startup, "update install release version"),
        Entry("Open the window", .shortcuts, "hotkey global"),
        Entry("New item (quick capture)", .shortcuts, "hotkey"),
        Entry("New session", .shortcuts, "hotkey agent"),
        Entry("Add a service", .services, "account tracker plane github orca token login"),
        Entry("GitHub login", .services, "gh auth"),
        Entry("Install a vendor CLI", .vendors, "plane-cli big-timer-cli gh install update remove version path"),
        Entry("Check vendor CLI updates", .vendors, "update newer release"),
        Entry("Cloud URL", .live, "server worker"),
        Entry("Pairing code", .live, "connect device"),
        Entry("Poll every", .live, "polling interval refresh"),
        Entry("Poll a run in progress every", .live, "polling interval"),
        Entry("Plane webhooks", .live, "webhook hooks"),
        Entry("GitHub webhooks", .repos, "webhook hooks fix problems"),
        Entry("Keep events for", .live, "log retention"),
        Entry("Reconcile poll while live", .live, "polling webhook"),
        Entry("Track a project", .projects, "workspace add pick"),
        Entry("Check trackers every", .refresh, "poll polling interval"),
        Entry("Track a repo", .repos, "add owner org filter"),
        Entry("Test a name", .linking, "branch worktree folder"),
        Entry("Branch starts with the key", .linking, "prefix"),
        Entry("PR names the key", .linking, "pull request"),
        Entry("Commit title names the key", .linking, "trailer"),
        Entry("Write back", .writeback, "plane read only labels links block comment review"),
        Entry("Default agent", .sessions, "claude codex harness"),
        Entry("Prompt", .sessions, "template"),
        Entry("Remove finished worktrees automatically", .worktrees, "cleanup clean delete auto done branch"),
        Entry("Wait after the item is finished", .worktrees, "cleanup delay"),
        Entry("Only worktrees that OverSire started", .worktrees, "cleanup orca"),
        Entry("Run the repo archive hooks", .worktrees, "cleanup orca run-hooks"),
        Entry("Agents can cancel runs", .agentCI, "ci cancel agent workflow"),
        Entry("Agents can approve deployments", .agentCI, "ci approve deployment environment agent"),
        Entry("Agents can comment on pull requests", .agentPR, "pr comment agent"),
        Entry("Agents can approve and request changes", .agentPR, "pr approve review request changes agent"),
        Entry("Agents can merge pull requests", .agentPR, "pr merge ship agent"),
        Entry("Agents can close pull requests", .agentPR, "pr close agent"),
        Entry("Agents can delete branches", .agentPR, "pr delete branch agent"),
        Entry("Agents", .agentsList, "agent command model effort mode account duplicate command line start test rename"),
        Entry("Accounts", .agentAccounts, "account harness login provider claude codex"),
        Entry("Import accounts", .importAccounts, "wrapper script claude-btd claudez token key"),
        Entry("Base URL", .agentAccounts, "account provider z.ai openrouter proxy"),
        Entry("Model map", .agentAccounts, "account opus sonnet haiku alias"),
        Entry("API key", .agentAccounts, "account secret home login"),
        Entry("OAuth token", .agentAccounts, "account secret home login claude"),
        Entry("Rate cards", .prices, "price model token input output cache write read per million"),
        Entry("Model prices", .prices, "rate card row date valid from usd"),
        Entry("Subscription fee", .prices, "price account month year renew factor list value"),
        Entry("Discount", .prices, "price card account percent"),
        Entry("Snap basket prompt", .sessions, "template screenshot"),
        Entry("New session prompt", .sessions, "template intake files paths"),
        Entry("Autopilot", .queue, "project switch, pause all"),
        Entry("Project queues", .queue, "slots start rule plan queue"),
        Entry("Limit steps", .limits, "levels limit limits warn high percent plan quota agent account"),
        Entry("Pace automatic work", .pacing, "pace pacing reserve keep quota window slow hold park"),
        Entry("Keep for you", .pacing, "reserve 5 hour week month"),
        Entry("Pace accounts", .paceAccounts, "account follow off override reserve"),
        Entry("Intake agent", .planner, "intake triage agent harness account"),
        Entry("Approve tool calls by rule", .approvals, "approve allow auto prompt permission yes bash edit worktree"),
        Entry("Push and release", .alwaysAsk, "always ask push release publish tag git gh npm"),
        Entry("Deploy", .alwaysAsk, "always ask wrangler terraform"),
        Entry("Merge", .alwaysAsk, "always ask pull request pr review"),
        Entry("Delete or reset work", .alwaysAsk, "always ask rm reset clean"),
        Entry("Change the system", .alwaysAsk, "always ask sudo brew launchctl"),
        Entry("Read secrets", .alwaysAsk, "always ask env keychain bitwarden infisical password"),
        Entry("Answer go on questions for me", .keepGoing, "keep going continue go on yes question answer delay reply stop"),
        Entry("Resume after a usage limit", .afterLimit, "limit quota usage resume continue wait message stop"),
        Entry("Wait after the reset", .afterLimit, "limit reset wait delay usage resume"),
        Entry("Message", .afterLimit, "limit message text continue usage resume"),
        Entry("Stop after", .afterLimit, "limit cap tries resumes stop usage"),
        Entry("Runbook steps", .runbooks, "runbook step review gate pause fix rounds prompt plan implement model effort agent"),
        Entry("Plan and Ship runbooks of a project", .projects, "runbook plan ship project"),
        Entry("AI checks on quiet sessions", .queue, "done stuck"),
        Entry("Quiet after", .queue, "idle minutes"),
        Entry("Add to the queue by", .queue, "label bot"),
        Entry("Enhance vague items", .planner, "triage intake auto"),
        Entry("Enhance in a scratch worktree", .planner, "triage intake prompt"),
        Entry("Planner", .planner, "order mode project"),
        Entry("OverSire problems", .oversire, "notify error log"),
        Entry("Keep logs for", .logSettings, "days retention"),
        Entry("Keep AI input and output", .logSettings, "prompt reply privacy"),
        Entry("Detail", .logSettings, "debug verbose poll"),
        Entry("Problem mark in the menu bar", .logSettings, "triangle badge icon"),
        Entry("Feature areas", .planner, "areas code"),
        Entry("Format", .apiKey, "openai anthropic"),
        Entry("Endpoint", .apiKey, "url base"),
        Entry("Model", .apiKey, "gpt claude"),
        Entry("API key", .apiKey, "token secret keychain"),
        Entry("Reasoning effort", .apiKey, "openai"),
        Entry("Max tokens", .apiKey, "anthropic"),
        Entry("Test", .apiKey, "verify"),
        Entry("Local CLI", .localCLI, "agentbinder claude codex opencode subscription free"),
        Entry("CLI model", .localCLI, "model"),
        Entry("Plan limits", .localCLI, "limit pause usage"),
        Entry("If it fails", .localCLI, "fallback wait skip"),
        Entry("Detect again", .localCLI, "detection login"),
        Entry("Use AI", .engine, "off on"),
        Entry("Extra context", .engine, "prompt"),
        Entry("Done and stuck checks", .use, "sessions quiet"),
        Entry("Intake agent", .use, "triage"),
        Entry("Session summary", .use, "summarize"),
        Entry("Explain failures", .use, "ci cause"),
        Entry("Flaky workflows", .use, "rerun re-run"),
        Entry("Morning digest", .use, "daily summary"),
        Entry("Digest time", .use, "hour"),
        Entry("Title and fields", .use, "new item size priority"),
        Entry("Tidy the text", .use, "rewrite description"),
        Entry("Pick the project", .use, "new item"),
        Entry("Assistant source", .assistant, "chat engine ask"),
        Entry("Read tools", .assistant, "chat permissions allow"),
        Entry("Change tools", .assistant, "chat permissions approve"),
        Entry("Follow along", .assistant, "chat navigate pages"),
        Entry("Assistant shortcut", .assistant, "chat hotkey ⌘J"),
        Entry("Keep chats", .assistant, "chat retention history delete"),
        Entry("Credits", .cloudAI, "usage cloud"),
        Entry("Send cloud alerts", .cloudAlerts, "phone discord paid plan alert waiting session"),
        Entry("Alert after", .cloudAlerts, "alert after delay minutes wait"),
        Entry("Alert for", .cloudAlerts, "approvals questions plan permission"),
        Entry("Put the request text in the alert", .cloudAlerts, "privacy question command text"),
        Entry("Add channel", .alertChannels, "discord webhook url slack"),
        Entry("Send test", .alertChannels, "discord webhook test"),
        Entry("Alert history", .recentAlerts, "recent sent not sent discord 7 days"),
        Entry("Started", .ci, "run alert"),
        Entry("Passed", .ci, "run success alert"),
        Entry("Failed", .ci, "run failure alert flaky"),
        Entry("Cancelled", .ci, "run alert"),
        Entry("Other endings", .ci, "run alert"),
        Entry("New comment", .tracker, "alert"),
        Entry("Status changes", .tracker, "alert state"),
        Entry("Item is added", .tracker, "alert new"),
        Entry("Item is closed or Done", .tracker, "alert"),
        Entry("Other fields change", .tracker, "alert"),
        Entry("Someone mentions me", .mentions, "alert mention"),
        Entry("Assigned to me", .mentions, "alert assignee"),
        Entry("New intake item", .mentions, "alert"),
        Entry("Session needs input", .mentions, "alert waiting agent"),
        Entry("Session is done", .mentions, "alert agent"),
        Entry("Install the daemon", .thisMac, "oversire runner live session state"),
        Entry("Join with code", .joinOnly, "group member pair tailnet"),
        Entry("Join a found machine", .found, "tailnet group request approve"),
        Entry("Add machine", .machines, "invite code group pair"),
        Entry("Make home", .machines, "home state group"),
        Entry("Orca account for a machine", .machines, "runtime environment"),
        Entry("Mute sessions", .machines, "silence machine"),
        Entry("Remove a machine", .machines, "group member delete"),
        Entry("Revoke a device", .devices, "paired app cli credential access"),
        Entry("Mode", .mode, "client full mirror home accounts"),
        Entry("Automations", .machines, "owner lease home worker autopilot, pause all enhance cleanup write-back digest paused"),
        Entry("Orca live terminal", .runtimes, "runtime stream text only pairing retry"),
        Entry("Install hooks", .hooks, "claude codex opencode live status"),
        Entry("Remove hooks", .hooks, "claude codex opencode"),
        Entry("Send CI polls to OverSire", .hooks, "gh run watch glab ci pr checks redirect refuse quota github agents"),
        Entry("Send tests to Verify", .hooks, "go test swift test xcodebuild npm test redirect refuse queue share results agents"),
        Entry("Test slots", .verify, "verify tests run at the same time take runs other machines"),
        Entry("Send runs to other machines", .verify, "verify heavy all none runs other machines overload"),
        Entry("Machine order", .verify, "verify order first mini mbp next run"),
        Entry("Runner", .daemon, "work orders cloud hub"),
        Entry("Mute a project", .overrides, "unmute muted silence"),
    ]

    static let limit = 12

    // Title prefix first, then a word prefix, then any match. Case and accents do not count.
    static func search(_ query: String, in entries: [Entry] = entries) -> [Entry] {
        let q = fold(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return [] }
        let ranked: [(Int, Int, Entry)] = entries.enumerated().compactMap { i, e in
            let title = fold(e.title)
            let words = (title + " " + fold(e.anchor.title)).split(separator: " ") + e.keywords.map { Substring(fold($0)) }
            let rank: Int
            if title.hasPrefix(q) { rank = 0 }
            else if words.contains(where: { $0.hasPrefix(q) }) { rank = 1 }
            else if title.contains(q) || words.contains(where: { $0.contains(q) }) { rank = 2 }
            else { return nil }
            return (rank, i, e)
        }
        return ranked.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.prefix(limit).map(\.2)
    }

    static func fold(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).lowercased() }
}

// The search field at the top of the settings list. Arrow keys move, Return opens, Esc clears.
final class SettingsSearchField: NSSearchField, NSSearchFieldDelegate {
    var onChange: ((String) -> Void)?
    var onMove: ((Int) -> Void)?
    var onOpen: (() -> Void)?

    init(_ text: String) {
        super.init(frame: .zero)
        stringValue = text
        placeholderString = "Search settings  ⌘F"
        setAccessibilityLabel("Search settings")
        sendsSearchStringImmediately = true
        delegate = self
    }
    required init?(coder: NSCoder) { fatalError() }

    func controlTextDidChange(_ n: Notification) { onChange?(stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(moveDown(_:)): onMove?(1)
        case #selector(moveUp(_:)): onMove?(-1)
        case #selector(insertNewline(_:)): onOpen?()
        case #selector(cancelOperation(_:)):
            stringValue = ""
            onChange?("")
        default: return false
        }
        return true
    }
}

