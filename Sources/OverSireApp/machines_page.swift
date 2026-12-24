import Cocoa
import OverSireCore
import OverSireSync

// ─── Settings › Machines ─────────────────────────────────────────────────────
// The daemon on this Mac, the machines of the group, the members found on the tailnet, and the agent hooks.

/// What the page reads from the daemons.
struct MachinesSnapshot: Equatable {
    /// The oversire CLI is at `path`.
    var installed = false
    var path = "~/.local/bin/oversire"
    /// The login shell finds an `oversire` command.
    var onPath = true
    /// The path of an old real copy in /usr/local/bin, while the install is in ~/.local/bin. nil: none.
    var staleCopy: String?
    /// The version of the latest CLI release. nil: not known.
    var latest: String?
    /// The local daemon. nil: no daemon answers on loopback.
    var info: DaemonInfo?
    var group: Group?
    var peers: [DaemonInfo] = []
    var hooks: [HarnessHooks] = []
    /// The hook switches of this Mac. nil: an old daemon.
    var hookSettings: HookSettings?
    /// machine → its Verify settings. A machine without an entry gave no answer (an old daemon).
    var verify: [String: VerifyMachineSettings] = [:]
    /// machine → its slots and queue. A machine without an entry gave no answer.
    var loads: [String: VerifyLoad] = [:]
    /// The Verify placement of the group. nil: the home has no `verify-placement` feature, or did not answer.
    var placement: VerifyPlacement?
    /// The home that gave the placement.
    var placementHome: String?
    /// machine → its sessions. A machine without an entry has no count.
    var sessions: [String: [DaemonSession]] = [:]
    var health: [String: SourceHealth] = [:]
    /// machine → its agent runtimes. A machine without an entry gave no answer.
    var runtimes: [String: [DaemonRuntime]] = [:]
    /// The role of this app for the automations. nil: no automation owner.
    var automations: AutomationRole?
    /// machine → the features of its daemon. A machine without an entry gave no answer.
    var features: [String: [String]] = [:]
    /// machine → the Arbor hub of its daemon. Absent: no answer, or an old daemon.
    var arbor: [String: ArborInfo] = [:]
    /// machine → the hook states from its daemon. A machine without an entry gave no answer.
    var harnesses: [String: [HarnessHooks]] = [:]
    /// The Macs that read the mirror of the home. Empty when the home has no mirror.
    var readers: [MirrorPeer] = []
    /// machine → its last update check, from its daemon. This Mac uses `info.update`.
    var updates: [String: DaemonUpdate] = [:]
}

/// The rows of the page. It has no AppKit types, so tests compare it.
struct MachinesModel: Equatable {
    enum State: Equatable { case noDaemon, solo, group }

    struct Machine: Equatable {
        var name: String
        var host: String
        var isThis: Bool
        /// The home of the group (HOME).
        var home: Bool
        /// A member that is not the home (WORKER).
        var worker: Bool
        var runner: Bool
        var online: Bool
        /// "Online", or "Offline · 2 h ago".
        var status: String
        var sessions: Int
        var waiting: Int
        var limited: Int
        /// The machine runs the agent sessions of Work and Intake.
        var runsSessions: Bool
        var muted: Bool
        /// The CLI version. nil: not known, a CLI before 0.2.2.
        var version: String?
        /// The machine runs an older CLI than the newest in the group or on GitHub.
        var behind: Bool
        /// The features of its daemon. nil: not read.
        var features: [String]? = nil
        /// The app on the machine is in Client mode: the home saw it read its mirror in the last 10 min.
        var client = false
        /// The Arbor hub of the machine. Nil: an old daemon, or no answer.
        var arbor: ArborInfo? = nil
        /// Why its last update failed. nil: no failure, or it is not behind.
        var updateError: String? = nil
        var fix: Fix? = nil

        /// retry: try the update again. move: move the install to ~/.local/bin. elsewhere: only that Mac can fix it.
        enum Fix: Equatable { case move, retry, elsewhere }

        var fixTitle: String? {
            switch fix {
            case .move?: return "Move to ~/.local/bin"
            case .retry?: return "Try again"
            case .elsewhere?, nil: return nil
            }
        }

        /// Update all and the Update button apply: it is behind, reachable and has no failure.
        var canUpdate: Bool { behind && (isThis || online) && updateError == nil }

        var hostText: String { "\(host) · oversire \(version ?? "before 0.2.2")" }

        var sessionsText: String {
            let n = sessions == 0 ? "No sessions" : sessions == 1 ? "1 session" : "\(sessions) sessions"
            var parts = [n]
            if waiting > 0 { parts.append("\(waiting) waiting") }
            if limited > 0 { parts.append("\(limited) limited") }
            return parts.joined(separator: " · ")
        }

        /// The label of the row, for VoiceOver.
        var label: String {
            "\(name), \(status), \(sessionsText), oversire \(version ?? "before 0.2.2")\(behind ? ", older version" : "")"
                + "\(home ? ", home" : "")\(worker ? ", worker" : "")\(client ? ", client mode" : "")\(runsSessions ? ", runs the sessions" : "")"
                + "\(updateError.map { ", update failed: \($0)" } ?? "")\(arbor.map { ", Arbor \($0.state.rawValue)" } ?? "")"
        }
    }

    /// A paired app or CLI of the group. A daemon shows as a machine.
    struct Device: Equatable {
        var id: String
        var name: String
        var kind: DeviceKind
        var machine: String
        /// "Paired Dec 12".
        var pairedText: String
        /// "Last seen 3 min ago", or "Never seen".
        var seenText: String
        var isThisMac: Bool
        /// The machine of the device has no member daemon (CLIENT). The device gets its data from the home.
        var client = false

        init(_ d: GroupDevice, thisMac: String?, now: Date) {
            id = d.deviceId
            name = d.name
            kind = d.kind
            machine = d.machine.rawValue
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = Calendar.current.isDate(d.issuedAt, equalTo: now, toGranularity: .year) ? "MMM d" : "MMM d, yyyy"
            pairedText = "Paired \(f.string(from: d.issuedAt))"
            if let seen = d.lastSeen {
                let s = max(0, now.timeIntervalSince(seen))
                seenText = "Last seen " + (s < 60 ? "\(Int(s)) s ago" : MachinesModel.ago(seen, now: now))
            } else {
                seenText = "Never seen"
            }
            isThisMac = thisMac == machine
        }

        var kindText: String { kind == .cli ? "CLI" : kind == .app ? "App" : kind.rawValue }
        var symbol: String { kind == .cli ? "terminal" : "macwindow" }
        var detail: String { "\(machine)\(isThisMac ? " (this Mac)" : "") · \(pairedText) · \(seenText)" }
        var label: String { "\(name), \(kindText), on \(machine), \(pairedText), \(seenText)\(client ? ", client" : "")" }
        var confirmTitle: String { "Revoke \(name)?" }
        var confirmInfo: String {
            "\(name) on \(machine) loses access to the daemons of the group. Its next call fails. To use it again, pair it again."
        }
    }

    struct Found: Equatable {
        var info: DaemonInfo
        var name: String { info.machine.rawValue }
        var detail: String { "\(info.listen.tailscale ?? name) · oversire \(info.version)" }
    }

    struct Hook: Equatable {
        enum Action: Equatable { case install, remove, none }
        var name: String
        var title: String
        var note: String
        var state: HarnessHooks.State
        var action: Action
        var problem: HarnessHooks.Problem? = nil

        var status: String {
            if problem == .exeMissing { return "Binary missing" }
            if problem == .stale { return "No hook calls" }
            switch state {
            case .installed: return "Installed"
            case .untrusted: return "Needs approval in \(title)"
            case .missing: return "Not installed"
            case .outdated: return "Old version"
            case .unsupported: return "No hooks"
            }
        }
    }

    /// One agent runtime of one machine, with the state of its live session view.
    struct Runtime: Equatable {
        enum State: Equatable { case live, textOnly, connecting, running, down, missing }
        var machine: String
        var id: String
        var name: String
        var version: String?
        var state: State
        /// Why the runtime has this state. nil: no reason.
        var note: String?
        /// The runtime takes a pairing link for its live view.
        var pairable = false
        var paired = false

        init(machine: String, _ r: DaemonRuntime) {
            self.machine = machine
            id = r.id
            name = r.name
            version = r.version
            if !r.installed {
                state = .missing
                note = "The daemon found no \(r.name) on \(machine)."
            } else if !r.reachable {
                state = .down
                note = r.error
            } else {
                switch r.stream?.state {
                case .live?: state = .live
                case .textOnly?: state = .textOnly
                case .pairing?: state = .connecting
                case nil: state = .running
                }
                note = r.stream?.reason
                pairable = r.stream?.pairable == true
                paired = r.stream?.paired == true
            }
        }

        var key: String { "\(machine)/\(id)" }
        var title: String { "\(name) on \(machine)" }
        var detail: String { [version.map { "\(name) \($0)" }, note].compactMap { $0 }.joined(separator: " · ") }

        var status: String {
            switch state {
            case .live: return "Live"
            case .textOnly: return "Text only"
            case .connecting: return "Connecting"
            case .running: return "Running"
            case .down: return "Not running"
            case .missing: return "Not installed"
            }
        }

        /// Retry connects the live view again, or probes a runtime that did not answer. A runtime with no pairing needs Pair first.
        var canRetry: Bool { state == .down || state == .textOnly && (!pairable || paired) }
        var canPair: Bool { pairable && state == .textOnly }
        var canUnpair: Bool { paired && state == .live }
    }

    /// The Automations row: which Mac runs the automatic actions (OVERSIRE-328). Only the app on the home Mac runs them.
    struct Automations: Equatable {
        enum State: Equatable { case here, away(home: String, holder: String?), paused(home: String) }
        var state: State
        /// The home of the group. A pause before the first read names it.
        var home = ""
        /// The line that names the recovery command (OVERSIRE-1024). It shows on a WORKER when the home is offline for
        /// `recoverAfter` or more. nil: no line.
        var recover: String? = nil

        static let note = "Autopilot, Enhance, cleanup, tracker write-back and AI digests run on one Mac only. The other Macs show the results."
        /// The home must be offline this long before a WORKER can recover it.
        static let recoverAfter: TimeInterval = 15 * 60

        /// worker: this Mac is a member that is not the home. homeSeen: the last time that this Mac saw the home.
        init(_ r: AutomationRole, home: String, worker: Bool = false, homeSeen: Date? = nil, now: Date = Date()) {
            self.home = home
            switch r {
            case .solo, .owner: state = .here
            case .away(let m, let h): state = .away(home: m.isEmpty ? home : m, holder: h.flatMap { $0.isEmpty ? nil : $0 })
            case .paused(let m):
                let h = m.isEmpty ? home : m
                state = .paused(home: h)
                if worker, let seen = homeSeen, now.timeIntervalSince(seen) >= Self.recoverAfter {
                    recover = "\(h) has been offline since \(RunsFormat.clock(seen, now: now)). "
                        + "If it is lost, run `oversire group recover-home --from \(h)` on this Mac."
                }
            }
        }

        var detail: String {
            let text: String
            switch state {
            case .paused(let h): text = "Paused, so that two Macs do not do the same work. They start again when \(h), the home, is online."
            case .away(let h, nil): text = "Open OverSire on \(h). To move the automations, make another Mac the home."
            case .here, .away: text = Self.note
            }
            return recover.map { text + "\n" + $0 } ?? text
        }

        var status: String {
            switch state {
            case .here: return "Run on this Mac"
            case .away(_, .some(let m)): return "Run on \(m), the home"
            case .away(let h, nil): return "Paused · OverSire is closed on \(h)"
            case .paused: return "Paused · home offline"
            }
        }

        /// "Retry" when the home is offline. nil: no button.
        var action: String? {
            if case .paused = state { return "Retry" }
            return nil
        }
    }

    /// The Mode row: Full or Client (OVERSIRE-524).
    struct Mode: Equatable {
        var mode: AppMode
        /// The home machine of the group. nil: no group.
        var home: String?
        /// The control works. A client can always go back to Full.
        var enabled: Bool
        /// Why the control is off. nil: it is on.
        var reason: String?
        /// The Mac that holds the automations lease. nil: none, or this Mac is the home.
        var holder: String?
        var keptAccounts: Int
        /// The link of a client to its home. nil in Full mode.
        var link: ClientLink?
        /// The count of items and repos that the client holds.
        var items = 0
        var repos = 0
        var now = Date()

        var dataTitle: String { "Data from \(link?.homeName ?? home ?? "home")" }

        var dataTone: Tone {
            switch link {
            case .live?: return Tone(symbol: "circle.fill", color: Palette.ok, word: "Live")
            case .needsUpdate?: return Tone(symbol: "exclamationmark.triangle", color: Palette.warn, word: "Update")
            case .homeOffline(_, let since, _)?:
                return Tone(symbol: "circle", color: Palette.dim, word: MachinesModel.offline(since, now: now))
            case .appClosed?: return Tone(symbol: "exclamationmark.triangle", color: Palette.warn, word: "App closed")
            case .noSource?: return Tone(symbol: "exclamationmark.triangle", color: Palette.warn, word: "No source")
            case .moving?: return Tone(symbol: "clock", color: Palette.dim, word: "Moving")
            default: return Tone(symbol: "clock", color: Palette.dim, word: "Waiting")
            }
        }

        var dataNote: String { (link ?? .waiting).note(link?.homeName ?? home ?? "home", items: items, repos: repos) }

        static let fullNote = "Full: this Mac uses its own accounts and polls Plane, GitHub and CI."

        var note: String {
            if let reason { return reason }
            guard mode == .client else { return Self.fullNote }
            return "Client: this Mac shows the data of \(home ?? "home"). It needs no accounts. Clicks run on \(home ?? "home")."
        }

        var accountsNote: String {
            keptAccounts == 1 ? "1 account and its token stay in the Keychain. Client mode does not use them."
                : "\(keptAccounts) accounts and their tokens stay in the Keychain. Client mode does not use them."
        }

        /// The title of the confirm for a switch to `to`.
        func confirmTitle(to: AppMode) -> String {
            to == .client ? "Use this Mac as a client of \(home ?? "home")?" : "Use this Mac in Full mode?"
        }

        /// The text of the confirm for a switch to `to`.
        func confirmInfo(to: AppMode) -> String {
            guard to == .client else { return "OverSire restarts. This Mac uses its own accounts again and polls Plane, GitHub and CI." }
            let h = home ?? "home"
            var s = "OverSire restarts. This Mac stops polling and shows the data of \(h). Your accounts and tokens on this Mac stay, but OverSire does not use them. Clicks run on \(h)."
            // The home Mac cannot be a client, so the automations never run on this Mac here.
            if let holder { s += " The automations run on \(holder), the home." } else { s += " OverSire is closed on \(h). A client shows new data when it is open there." }
            return s
        }

        func confirmButton(to: AppMode) -> String { to == .client ? "Use as client" : "Use Full mode" }
    }

    var state: State
    var groupName: String
    var machines: [Machine]
    /// The paired apps and CLIs of the group.
    var devices: [Device]
    /// Why Revoke is off: no local daemon. nil: on.
    var revokeTip: String?
    var found: [Found]
    var hooks: [Hook]
    /// The switch "Send CI polls to OverSire". nil: an old daemon.
    var ciRedirect: Bool?
    /// The switch "Send tests to Verify". nil: an old daemon.
    var verifyRedirect: Bool?
    /// The Verify card. nil: no machine gave its Verify settings.
    var verify: VerifySection?
    var daemon: DaemonInfo?
    var installed: Bool
    var path: String
    var onPath: Bool
    /// An old real copy in /usr/local/bin. The Terminal command row then offers a link.
    var staleCopy: String?
    /// A newer CLI release than the local daemon.
    var update: String?
    /// The last self-update check of the local daemon.
    var updateStatus: DaemonUpdate?
    /// The machines run different CLI versions. nil: one version.
    var mismatch: String?
    /// The machines that can run the sessions, this Mac first.
    var sessionChoices: [String]
    /// The machine that runs the sessions. nil: none of the list (no daemon on this Mac, or a removed machine).
    var sessionsMachine: String?
    /// The runtimes of each machine that answered, in the order of the machines.
    var runtimes: [Runtime]
    /// nil: one Mac uses the group (one member and one app), or the app has no automation owner.
    var automations: Automations?
    var mode: Mode

    var title: String {
        switch state {
        case .noDaemon, .group: return "\(groupName) · \(machines.count)"
        case .solo: return "\(groupName) · this Mac only"
        }
    }

    /// The setup title of a Mac with no daemon. An app-only Mac names the machine of its sessions (OVERSIRE-431).
    var setupTitle: String {
        guard state == .noDaemon, let m = sessionsMachine else { return "Run the OverSire daemon on this Mac" }
        return "No daemon on this Mac. Sessions run on \(m)."
    }

    /// The note of the Terminal command row for an old copy. nil: no old copy.
    var staleNote: String? {
        staleCopy.map { "\($0) is an old copy. Link it to \(path). This can ask for your password." }
    }

    /// Hooks that the consent installs.
    var missingHooks: [String] { hooks.filter { ($0.state == .missing || $0.state == .outdated) && $0.problem != .removed }.map(\.name) }

    init(_ s: MachinesSnapshot, config: MachinesConfig, now: Date = Date(), mode current: AppMode = MODE,
         keptAccounts: Int = KEPT_ACCOUNTS.count, clientReader: Bool = ClientMode.supported, link: ClientLink? = nil,
         counts: (items: Int, repos: Int) = (0, 0)) {
        daemon = s.info
        installed = s.installed
        path = s.path
        onPath = s.onPath
        staleCopy = s.staleCopy
        if let l = s.latest, let v = s.info?.version, Updater.isNewer(l, than: v) { update = l } else { update = nil }
        updateStatus = s.info?.update
        let me = s.info?.machine.rawValue
        let members = s.group?.members ?? []
        if s.info == nil { state = .noDaemon } else { state = members.count > 1 ? .group : .solo }
        groupName = s.group?.name ?? "My machines"
        var list = members
        if list.isEmpty, let i = s.info {
            list = [GroupMember(machine: i.machine, host: i.machine.rawValue, addrs: i.listen.tailscale.map { [$0] } ?? [], port: 7690,
                                roles: i.roles, joinedAt: now)]
        }
        machines = list.map { m in
            let name = m.machine.rawValue
            let isThis = name == me
            let online: Bool
            switch s.health[name] {
            case .live?: online = true
            case nil: online = isThis || (m.lastSeen.map { now.timeIntervalSince($0) < 300 } ?? false)
            default: online = isThis && s.info != nil
            }
            let active = (s.sessions[name] ?? []).filter { [.starting, .working, .waiting, .limited].contains($0.state) }
            let runs = config.sessions.map { $0 == name } ?? isThis
            let addr = m.addrs.first ?? m.host
            let version = isThis ? s.info?.version ?? m.version : m.version
            // The role of the machine: HOME, or WORKER when it is another member.
            let home = s.group?.home == m.machine || (s.group == nil && isThis)
            return Machine(name: name, host: m.port == 7690 || addr.contains(":") ? addr : "\(addr):\(m.port)", isThis: isThis,
                           home: home, worker: !home, runner: m.roles.contains("runner"), online: online,
                           status: online ? "Online" : Self.offline(m.lastSeen, now: now), sessions: active.count,
                           waiting: active.filter { $0.state == .waiting }.count, limited: active.filter { $0.state == .limited }.count,
                           runsSessions: runs, muted: config.muted.contains(name),
                           version: version, behind: false, features: isThis ? s.info.map { $0.features ?? [] } : s.features[name],
                           client: s.readers.contains { $0.machine == name && now.timeIntervalSince($0.seenAt) < Self.clientWindow },
                           arbor: isThis ? s.info?.arbor : s.arbor[name])
        }
        let newest = ([s.latest] + machines.map(\.version)).compactMap { $0 }.max { Updater.isNewer($1, than: $0) }
        if let newest {
            for i in machines.indices { machines[i].behind = machines[i].version.map { Updater.isNewer(newest, than: $0) } ?? true }
        }
        for i in machines.indices {
            let x = machines[i]
            guard let u = x.isThis ? s.info?.update : s.updates[x.name], let e = u.error, x.behind || u.fix == .move else { continue }
            machines[i].updateError = e
            machines[i].fix = u.fix == .move ? (x.isThis ? .move : .elsewhere) : .retry
        }
        if machines.count > 1, Set(machines.map { $0.version ?? "" }).count > 1 {
            let list = machines.map { "\($0.name) \($0.version ?? "before 0.2.2")" }.joined(separator: ", ")
            mismatch = "Your machines run different oversire versions: \(list). Update the older ones, so that all machines speak the same API."
        } else {
            mismatch = nil
        }
        let known = Set(members.map(\.machine))
        let paired = (s.group?.devices ?? []).filter { $0.kind != .daemon }.sorted { ($0.machine.rawValue, $0.name) < ($1.machine.rawValue, $1.name) }
        // The role CLIENT: a machine with an app or a CLI and no member. A machine with a member is never a client.
        let clients = Set(paired.filter { [DeviceKind.app, .cli].contains($0.kind) }.map(\.machine)).subtracting(known)
        devices = paired.map { d in
            var row = Device(d, thisMac: me, now: now)
            row.client = clients.contains(d.machine)
            return row
        }
        revokeTip = s.info == nil ? "Revoke it on \(s.group?.home.rawValue ?? "the home")." : nil
        found = state == .solo
            ? s.peers.filter { $0.machine.rawValue != me && !known.contains($0.machine) }.map(Found.init)
            : []
        hooks = s.info == nil ? [] : s.hooks.map(Self.hook)
        ciRedirect = s.info == nil ? nil : s.hookSettings?.ciRedirect
        verifyRedirect = s.info == nil ? nil : s.hookSettings?.verifyRedirect
        sessionChoices = machines.filter(\.isThis).map(\.name) + machines.filter { !$0.isThis }.map(\.name)
        sessionsMachine = machines.first(where: \.runsSessions)?.name
        verify = VerifySection(s, machines: machines)
        runtimes = machines.flatMap { m in (s.runtimes[m.name] ?? []).map { Runtime(machine: m.name, $0) } }
        // A Mac with no daemon joins as an app, so two apps can share one member.
        let apps = s.group?.devices.filter { $0.kind == .app }.count ?? 0
        let inGroup = s.group != nil && (members.count > 1 || apps > 1)
        // A WORKER (this Mac is a member that is not the home) names the recovery command when the home is offline.
        let worker = machines.contains { $0.isThis && $0.worker }
        let homeSeen = members.first { $0.machine == s.group?.home }?.lastSeen
        automations = inGroup
            ? s.automations.map { Automations($0, home: s.group?.home.rawValue ?? "", worker: worker, homeSeen: homeSeen, now: now) } : nil
        let home = s.group?.home.rawValue
        let here = machines.contains { $0.isThis && $0.home }
        var reason: String?
        if current == .full {
            if !inGroup || home == nil {
                reason = "Join a group to use client mode."
            } else if here {
                // Only the app on the home Mac asks for the lease, so the home cannot be a client.
                reason = Self.homeReason
            } else if let h = home {
                let m = machines.first { $0.name == h }
                if m?.online != true || m?.features == nil {
                    reason = "\(h) is offline. Try again when it is back."
                } else if ![DaemonInfo.mirror, DaemonInfo.memberCalls].allSatisfy({ m?.features?.contains($0) == true }) {
                    reason = "Update oversire on \(h) to use client mode."
                } else if !clientReader {
                    reason = "Update oversire on this Mac to use client mode."
                }
            }
        }
        var holder: String?
        if case .away(_, let h)? = s.automations { holder = h.flatMap { $0.isEmpty ? nil : $0 } }
        mode = Mode(mode: current, home: home, enabled: reason == nil, reason: reason, holder: holder, keptAccounts: keptAccounts, link: link,
                    items: counts.items, repos: counts.repos, now: now)
    }

    static let homeReason = "This Mac is the home. The home runs in Full mode."

    /// This Mac is the home of the group: its row has the HOME chip. Only the app on the home Mac asks for the automations
    /// and can make another machine the home.
    var here: Bool { machines.contains { $0.isThis && $0.home } }

    /// The confirm of "Make home" for a machine.
    static func homeConfirm(_ machine: String) -> (title: String, info: String) {
        ("Make \(machine) the home?", "The store and the automations move to \(machine). The command is `oversire group home \(machine)`.")
    }

    /// A reader that the home saw in this time shows as CLIENT.
    static let clientWindow: TimeInterval = 600

    static func offline(_ seen: Date?, now: Date) -> String {
        guard let seen else { return "Offline" }
        return "Offline · \(ago(seen, now: now))"
    }

    static func ago(_ d: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(d))
        return s < 3600 ? "\(max(1, Int(s / 60))) min ago" : s < 172_800 ? "\(Int(s / 3600)) h ago" : "\(Int(s / 86400)) d ago"
    }

    /// The machines for "Agents on each machine" (OVERSIRE-399).
    var agentPlaces: AgentPlaces {
        let home = machines.first(where: \.home)
        return AgentPlaces(this: machines.first(where: \.isThis)?.name ?? "", home: daemon == nil ? nil : home?.name, homeOnline: home?.online ?? false,
                           machines: machines.map { AgentPlace(name: $0.name, home: $0.home, sessions: $0.runsSessions, online: $0.online, features: $0.features) })
    }

    /// The banner for machines that cannot update. nil: none fails.
    var updateProblem: (title: String, body: String)? {
        let failing = machines.filter { $0.updateError != nil }
        guard let first = failing.first else { return nil }
        let title = failing.count == 1 ? "oversire cannot update on \(first.name)" : "oversire cannot update on \(failing.count) machines"
        let lines = failing.flatMap { x -> [String] in
            ["\(x.name): \(x.updateError ?? "")"] + (x.fix == .elsewhere ? ["Open OverSire on \(x.name) to fix it."] : [])
        }
        return (title, lines.joined(separator: "\n"))
    }

    /// The note of the Updates row.
    func updateNote(now: Date = Date()) -> String {
        let home = machines.first(where: \.home)
        let checks = home.map { !$0.isThis } ?? false
            ? "The daemon checks GitHub each 6 hours, and updates when the home \(home?.name ?? "") runs a newer version."
            : "The home checks GitHub each 30 min."
        guard let u = updateStatus else { return "\(checks) No check yet." }
        if let e = u.error {
            let fix = u.fix == .move ? (e.hasSuffix(".") ? " " : ". ") + "Move the install to ~/.local/bin to fix it." : ""
            return "The last update failed \(Self.ago(u.checkedAt, now: now)): \(e)\(fix)"
        }
        return "\(checks) Last check \(Self.ago(u.checkedAt, now: now)): latest \(u.latest ?? "not known")."
    }

    static func hook(_ h: HarnessHooks) -> Hook {
        let titles = ["claude": "Claude Code", "codex": "Codex", "opencode": "OpenCode", "pi": "pi", "copilot": "Copilot",
                      "cursor": "Cursor", "gemini": "Gemini", "omp": "omp"]
        let files = ["claude": "~/.claude/settings.json", "codex": "~/.codex/hooks.json",
                     "opencode": "~/.config/opencode/plugins/oversire-hook.js", "omp": "~/.omp/agent/extensions/oversire-hook.ts"]
        let title = titles[h.name] ?? h.name.prefix(1).uppercased() + h.name.dropFirst()
        if h.problem == .exeMissing {
            return Hook(name: h.name, title: title, note: "The hooks call \(h.exe ?? "a binary"), which is missing. The Verify gate does not run. Install again.",
                        state: h.hooks, action: .install, problem: .exeMissing)
        }
        if h.problem == .stale {
            return Hook(name: h.name, title: title, note: "No hook call for 15 min while \(title) sessions ran. The Verify gate does not run.",
                        state: h.hooks, action: .remove, problem: .stale)
        }
        if h.problem == .removed {
            return Hook(name: h.name, title: title, note: "You removed these hooks. OverSire does not add them again.",
                        state: h.hooks, action: .install, problem: .removed)
        }
        switch h.hooks {
        case .installed: return Hook(name: h.name, title: title, note: files[h.name] ?? "Hooks installed", state: .installed, action: .remove)
        case .untrusted:
            return Hook(name: h.name, title: title, note: "\(title) asks you to trust new hooks. Open \(title) and approve them once.",
                        state: .untrusted, action: .remove)
        case .missing: return Hook(name: h.name, title: title, note: "No hooks. Orca state only, about each 20 s.", state: .missing, action: .install)
        case .outdated: return Hook(name: h.name, title: title, note: "Install again to get the new hook entries.", state: .outdated, action: .install)
        case .unsupported: return Hook(name: h.name, title: title, note: "\(title) has no hooks. Orca state only.", state: .unsupported, action: .none)
        }
    }
}

/// Reads the daemons for the page and runs its actions. Main thread only.
final class MachinesController {
    static let shared = MachinesController()

    weak var hub: MachineHub?
    var local = DaemonClient(base: DaemonClient.loopback, token: nil, http: DaemonTransport.shared)
    var installed: () -> Bool = { DaemonSetup.shared.installer.isInstalled }
    var path: () -> String = {
        let i = DaemonSetup.shared.installer
        return ((i.installed ?? i.exe).path as NSString).abbreviatingWithTildeInPath
    }
    /// The old real copy in /usr/local/bin, while the install is in ~/.local/bin.
    var staleCopy: () -> String? = {
        let l = DaemonSetup.shared.installer.layout()
        return l.user ? l.oldFile.map { ($0.path as NSString).abbreviatingWithTildeInPath } : nil
    }
    /// One HEAD request to github.com. The page asks at most once in one hour.
    var latest: () async -> String? = { try? await DaemonSetup.shared.installer.latest().version }
    private var latestAt: Date?
    private var latestVersion: String?
    var onPath: () async -> Bool = {
        let i = DaemonSetup.shared.installer
        if i.onPath { return true }
        let l = i.layout()
        if l.oldFile != nil, l.user { return false }
        return await i.shellFinds()
    }
    var config: () -> MachinesConfig = { MACHINES }
    /// The automation owner of the app. nil: no group sync.
    var owner: () -> AutomationOwner? = { (NSApp?.delegate as? GHActionsBar)?.automations }
    /// The link of a client to its home. nil in Full mode.
    var link: () -> ClientLink? = { (NSApp?.delegate as? GHActionsBar)?.clientLink }
    var changed: () -> Void = { ChangeBus.shared.post(DataChange(.connection, origin: .user)) }
    var desk: () -> EventDesk = { EVENTS }

    static let loadingChanged = Notification.Name("MachinesLoading")

    private(set) var snapshot = MachinesSnapshot()
    /// The page is open. Loads refresh only then. The page sets it.
    var pageOpen: () -> Bool = { false }
    var now: () -> Date = Date.init
    /// Runs `work` after some seconds.
    var after: (TimeInterval, @escaping () -> Void) -> Void = { s, work in DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: work) }
    /// The least time between two reads of the loads.
    static let loadsEvery: TimeInterval = 2
    private var loadsAt: Date?
    private var loadsLater = false
    private var loadsObserver: Any?
    private(set) var loadedAt: Date?
    private(set) var loading = false { didSet { NotificationCenter.default.post(name: Self.loadingChanged, object: self) } }
    /// True until the first read ends. The page shows rows that load, not "no daemon".
    var reading: Bool { loadedAt == nil }
    /// The last error of an action. The page shows it once.
    var notice: String?
    /// The machines that run POST /v1/update now.
    private(set) var updating: Set<String> = []
    /// The runtimes with a retry, pair or unpair call now: Runtime.key → the verb.
    private(set) var runtimeCalls: [String: String] = [:]
    /// The verb of the Automations call now: "Retry".
    private(set) var automationCall: String?
    /// The daemon of a machine: loopback for this Mac, else the link of the hub. nil: no link.
    lazy var daemon: (String) -> DaemonClient? = { [unowned self] name in
        if name == self.snapshot.info?.machine.rawValue { return self.local }
        guard let hub = self.hub, let l = hub.links.first(where: { $0.machine == name && !$0.local }) else { return nil }
        return l.client(http: hub.http)
    }
    /// The wait for the restart of a daemon after an install.
    var restartWait: UInt64 = 3_000_000_000
    /// `--uishots` and tests: a fixed snapshot. load() does nothing.
    var frozen = false
    private var setupObserver: Any?
    /// The banner of a `group.home_recovered` row (OVERSIRE-1024): the id of the row and its text. nil: no banner.
    private(set) var recovery: (id: String, text: String)?
    /// The `group.home_recovered` rows that the app saw. Each row shows its banner one time.
    private var recoveries: Set<String> = []
    private var deskObserver: Any?

    init() {
        // Each event frame of the daemons reaches the desk. A `group.home_recovered` row shows its banner one time.
        deskObserver = NotificationCenter.default.addObserver(forName: EventDesk.received, object: nil, queue: .main) { [weak self] n in
            (n.object as? Event).map { self?.received($0) }
        }
    }

    /// A `group.home_recovered` row shows the banner of the recovery on the page, one time for each row.
    func received(_ e: Event) {
        guard e.kind == .groupHomeRecovered, !recoveries.contains(e.id) else { return }
        recoveries.insert(e.id)
        recovery = (e.id, Self.recoveryText(e))
        changed()
    }

    func dismissRecovery() { recovery = nil }

    /// "<to> is the home now. <from> was offline for <d>." from the payload of the row.
    static func recoveryText(_ e: Event) -> String {
        let p = e.payload ?? [:]
        let to = p["to"]?.string ?? "The new home"
        let from = p["from"]?.string ?? "the old home"
        return "\(to) is the home now. \(from) was offline for \(offlineFor(p["silentSeconds"]?.int ?? 0))."
    }

    /// A time in seconds as "3 h 4 min", "12 min", "45 s".
    static func offlineFor(_ seconds: Int) -> String {
        let s = max(0, seconds)
        if s >= 3600 { return "\(s / 3600) h \((s % 3600) / 60) min" }
        if s >= 60 { return "\(s / 60) min" }
        return "\(s) s"
    }

    /// The role of the automations is live, not part of the last read.
    var model: MachinesModel {
        var s = snapshot
        if let o = owner() { s.automations = o.role }
        let c = (NSApp?.delegate as? AppData)?.clientCounts ?? (0, 0)
        return MachinesModel(s, config: config(), link: link(), counts: c)
    }
    var busy: Bool { DaemonSetup.shared.busy }

    /// Reads again when the data is older than 20 s.
    func loadIfStale() {
        guard !frozen, !loading, loadedAt.map({ Date().timeIntervalSince($0) > 20 }) ?? true else { return }
        Task { @MainActor in await self.load() }
    }

    @MainActor func load() async {
        guard !frozen else { return }
        observeLoads()
        observeSetup()
        loading = true
        defer { loading = false }
        var s = MachinesSnapshot()
        s.installed = installed()
        s.path = path()
        if s.installed {
            s.onPath = await onPath()
            s.staleCopy = staleCopy()
        }
        if latestAt.map({ Date().timeIntervalSince($0) > 3600 }) ?? true, let v = await latest() {
            latestVersion = v
            latestAt = Date()
        }
        s.latest = latestVersion
        s.info = try? await local.whoami()
        if s.info != nil, hub?.localAbsent == true { hub?.refresh(probe: true) }
        if s.info != nil { s.group = try? await local.group() } else if let hub { s.group = await hub.machines.group }
        if let me = s.info {
            if (s.group?.members.count ?? 0) <= 1 { s.peers = (try? await local.peers()) ?? [] }
            s.hooks = (try? await local.hookState()) ?? me.harnesses
            s.harnesses[me.machine.rawValue] = s.hooks
            s.hookSettings = try? await local.hookSettings()
            if me.has(DaemonInfo.verify) {
                if let v = try? await local.verifyMachineSettings() { s.verify[me.machine.rawValue] = v }
                if let l = try? await local.verifyLoad() { s.loads[me.machine.rawValue] = l }
            }
            if let list = try? await local.sessions() { s.sessions[me.machine.rawValue] = list.sessions }
            if let page = try? await local.runtimes() { s.runtimes[me.machine.rawValue] = page.runtimes }
            await hub?.approvals.sync()
        }
        if let hub {
            s.health = hub.health
            for l in hub.links where !l.local && hub.isLive(l.machine) {
                let client = l.client(http: hub.http)
                if let list = try? await client.sessions() { s.sessions[l.machine] = list.sessions }
                if let page = try? await client.runtimes() { s.runtimes[l.machine] = page.runtimes }
                if let i = try? await client.whoami() {
                    s.features[l.machine] = i.features ?? []
                    s.updates[l.machine] = i.update
                    s.harnesses[l.machine] = i.harnesses
                    s.arbor[l.machine] = i.arbor
                    if i.has(DaemonInfo.verify) {
                        if let v = try? await client.verifyMachineSettings() { s.verify[l.machine] = v }
                        if let x = try? await client.verifyLoad() { s.loads[l.machine] = x }
                    }
                }
            }
        }
        await loadReaders(&s)
        await loadPlacement(&s)
        snapshot = s
        loadedAt = Date()
        changed()
    }

    /// The readers of the mirror, from the home daemon. A peek records no reader.
    @MainActor private func loadReaders(_ s: inout MachinesSnapshot) async {
        guard let home = s.group?.home.rawValue else { return }
        let features = home == s.info?.machine.rawValue ? s.info?.features : s.features[home]
        guard features?.contains(DaemonInfo.mirror) == true, let client = daemon(home) else { return }
        s.readers = (try? await client.mirrorPeek())?.readers ?? []
    }

    /// The placement, from the home daemon. A home with no `verify-placement` feature gives none.
    @MainActor private func loadPlacement(_ s: inout MachinesSnapshot) async {
        // A client Mac has no daemon: it reads the placement from the home link.
        let me = s.info?.machine.rawValue
        guard let home = s.group?.home.rawValue ?? me else { return }
        let has = home == me ? s.info?.has(DaemonInfo.verifyPlacement) == true : s.features[home]?.contains(DaemonInfo.verifyPlacement) == true
        guard has, let client = home == me ? local : daemon(home), let p = try? await client.verifyPlacement() else { return }
        s.placement = p
        s.placementHome = home
    }

    private func observeLoads() {
        guard loadsObserver == nil else { return }
        loadsObserver = NotificationCenter.default.addObserver(forName: VerifyBook.changed, object: nil, queue: .main) { [weak self] _ in
            self?.loadsChanged()
        }
    }

    /// A Verify run changed. Reads the loads at most once each 2 s. A change inside that time reads once at its end.
    func loadsChanged() {
        guard !frozen, pageOpen(), !snapshot.verify.isEmpty else { return }
        let t = now()
        if let at = loadsAt, t.timeIntervalSince(at) < Self.loadsEvery {
            guard !loadsLater else { return }
            loadsLater = true
            after(Self.loadsEvery - t.timeIntervalSince(at)) { [weak self] in
                self?.loadsLater = false
                self?.loadsChanged()
            }
            return
        }
        loadsAt = t
        Task { @MainActor in await self.refreshLoads() }
    }

    /// Reads the slots and the queue of each online machine that gave its Verify settings.
    @MainActor func refreshLoads() async {
        for m in model.machines where m.online && snapshot.verify[m.name] != nil {
            guard let client = daemon(m.name), let l = try? await client.verifyLoad() else { continue }
            snapshot.loads[m.name] = l
        }
        changed()
    }

    /// The home sent a new placement.
    func placementChanged(_ p: VerifyPlacement) {
        snapshot.placement = p
        changed()
    }

    /// For tests and `--uishots`. loaded false: the first read did not end.
    func use(_ s: MachinesSnapshot, loaded: Bool = true) {
        snapshot = s
        loadedAt = loaded ? Date() : nil
    }

    /// op can give a warning for the page.
    private func run(_ what: String, _ op: @escaping () async throws -> String?) {
        Task { @MainActor in await self.call(what) { _ in try await op() } }
    }

    /// Runs one daemon call, shows its warning or error on the page and reloads. Gives the error text.
    @MainActor @discardableResult
    func call(_ what: String, _ op: @escaping (DaemonClient) async throws -> String?) async -> String? {
        var failed: String?
        do { if let w = try await op(local) { notice = w } } catch {
            failed = "\(what): \(DaemonClient.reason(error))"
            notice = failed
            log.error("Machines: \(failed ?? "", privacy: .public)")
        }
        hub?.refresh(probe: true)
        await load()
        return failed
    }

    // MARK: Actions

    /// Shows the error of the daemon setup as the notice. The launch move and link use it too.
    private func observeSetup() {
        guard setupObserver == nil else { return }
        setupObserver = NotificationCenter.default.addObserver(forName: DaemonSetup.changed, object: nil, queue: .main) { [weak self] _ in
            let setup = DaemonSetup.shared
            if setup.busy || setup.error != nil { self?.notice = setup.error }
            self?.changed()
            if !setup.busy { Task { @MainActor in await self?.load(); self?.hub?.refresh(probe: true) } }
        }
        notice = notice ?? DaemonSetup.shared.error
    }

    func install() {
        observeSetup()
        DaemonSetup.shared.install(keepAwake: false, pair: false)
        changed()
    }

    func invite(done: @escaping (GroupInvite) -> Void) {
        let local = local
        Task { @MainActor in
            do { done(try await local.invite()) } catch {
                self.notice = "Add machine: \(DaemonClient.reason(error))"
                self.changed()
            }
        }
    }

    /// The daemon of machine checks GitHub and installs a newer CLI now. A CLI before 0.2.2 has no route:
    /// on this Mac the app installs the CLI, on another machine the page tells what to do.
    func update(_ machine: String) {
        guard !updating.contains(machine) else { return }
        let isThis = machine == snapshot.info?.machine.rawValue
        guard let client = daemon(machine) else {
            notice = "Update \(machine): OverSire has no link to \(machine). Check that it is online."
            changed()
            return
        }
        updating.insert(machine)
        changed()
        Task { @MainActor in
            var installed = false
            do {
                let s = try await client.update()
                if let e = s.error { self.notice = "Update \(machine): \(e)" }
                installed = s.installed != nil
            } catch ProviderError.notFound {
                if isThis {
                    self.updating.remove(machine)
                    self.install()
                    return
                }
                self.notice = "Update \(machine): it runs a CLI before 0.2.2, which cannot update from here. "
                    + "Open OverSire on \(machine) and use Update in Settings › Machines."
            } catch {
                self.notice = "Update \(machine): \(DaemonClient.reason(error))"
            }
            if installed { try? await Task.sleep(nanoseconds: self.restartWait) }
            self.updating.remove(machine)
            self.hub?.refresh(probe: true)
            await self.load()
        }
    }

    /// The daemon of machine connects the live view of the runtime again and gives its new state. done runs after a success.
    func retry(_ machine: String, runtime id: String, done: (() -> Void)? = nil) {
        runtimeCall("Retry", machine, id, done: done) { try await $0.retryRuntime(id) }
    }

    /// The link holds a device token. It goes only in the body of the request.
    func pair(_ machine: String, runtime id: String, link: String) {
        runtimeCall("Pair", machine, id) { try await $0.pairRuntime(id, link: link) }
    }

    func unpair(_ machine: String, runtime id: String) {
        runtimeCall("Unpair", machine, id) { try await $0.unpairRuntime(id) }
    }

    private func runtimeCall(_ verb: String, _ machine: String, _ id: String, done: (() -> Void)? = nil,
                             _ call: @escaping (DaemonClient) async throws -> DaemonRuntime) {
        let key = "\(machine)/\(id)"
        guard runtimeCalls[key] == nil else { return }
        guard let client = daemon(machine) else {
            notice = "\(verb) \(id) on \(machine): OverSire has no link to \(machine). Check that it is online."
            changed()
            return
        }
        runtimeCalls[key] = verb
        changed()
        Task { @MainActor in
            do {
                let d = try await call(client)
                if let i = self.snapshot.runtimes[machine]?.firstIndex(where: { $0.id == id }) { self.snapshot.runtimes[machine]?[i] = d }
                done?()
            } catch {
                self.notice = "\(verb) \(id) on \(machine): \(DaemonClient.reason(error))"
            }
            self.runtimeCalls[key] = nil
            self.changed()
        }
    }

    /// Asks the local daemon to check for an update after the app updates itself. The note stays as it is.
    func hintLocalUpdate() {
        let local = local
        Task { try? await local.hintUpdate() }
    }

    /// Asks the home daemon again after a pause.
    func retryAutomations() { automationCall("Retry") { await $0.refresh() } }

    private func automationCall(_ verb: String, _ op: @escaping (AutomationOwner) async -> Void) {
        guard automationCall == nil, let o = owner() else { return }
        automationCall = verb
        changed()
        Task { @MainActor in
            await op(o)
            self.automationCall = nil
            self.changed()
        }
    }

    /// Updates each machine that runs an older CLI and that the page can reach.
    func updateAll() {
        for m in model.machines where m.canUpdate { update(m.name) }
    }

    /// Does the fix of a failed update. move: this Mac moves its install. retry: the update runs again. elsewhere: nothing.
    func fixUpdate(_ machine: String) {
        switch model.machines.first(where: { $0.name == machine })?.fix {
        case .move?:
            Task { @MainActor in await DaemonSetup.shared.move(); await self.load() }
        case .retry?:
            update(machine)
        case .elsewhere?, nil:
            break
        }
    }

    /// Asks for the admin password when root owns /usr/local/bin.
    func linkOnPath() { run("Add to PATH") { try await DaemonSetup.shared.installer.linkOnPath(); return nil } }

    func setHome(_ machine: String) { let l = local; run("Make home") { try await l.setHome(machine).warning } }
    func remove(_ machine: String) { let l = local; run("Remove \(machine)") { try await l.remove(machine); return nil } }

    /// Revokes the credential of a paired app or CLI, then reloads.
    @MainActor
    func revoke(_ d: MachinesModel.Device) async {
        await call("Revoke \(d.name)") { try await $0.removeDevice(d.id); return nil }
    }
    func installHooks(_ names: [String]) { let l = local; run("Install hooks") { _ = try await l.hooks(install: names); return nil } }
    func removeHooks(_ names: [String]) { let l = local; run("Remove hooks") { _ = try await l.removeHooks(names); return nil } }

    /// Turns the refusal of gh and glab CI polls on or off for this Mac, and writes the settings.changed row.
    func setCIRedirect(_ on: Bool) {
        let l = local
        Task { @MainActor in
            let failed = await self.call("Send CI polls to OverSire") { _ in
                let new = try await l.setHookSettings(HookSettings(ciRedirect: on))
                self.snapshot.hookSettings = new
                let me = self.snapshot.info?.machine.rawValue ?? self.desk().machine()
                self.desk().action(.settingsChanged, item: nil, verb: "settings", "Hooks settings changed from \(me)",
                                   payload: ["section": .string("hooks"), "keys": .array([.string("ciRedirect")]), "from": .string(me)])
                return nil
            }
            if failed != nil { self.changed() }
        }
    }

    /// Turns the redirect of test commands to Verify on or off for this Mac, and writes the settings.changed row.
    func setVerifyRedirect(_ on: Bool) {
        let l = local
        Task { @MainActor in
            let current = self.snapshot.hookSettings?.ciRedirect ?? true
            let failed = await self.call("Send tests to Verify") { _ in
                let new = try await l.setHookSettings(HookSettings(ciRedirect: current, verifyRedirect: on))
                self.snapshot.hookSettings = new
                let me = self.snapshot.info?.machine.rawValue ?? self.desk().machine()
                self.desk().action(.settingsChanged, item: nil, verb: "settings", "Hooks settings changed from \(me)",
                                   payload: ["section": .string("hooks"), "keys": .array([.string("verifyRedirect")]), "from": .string(me)])
                return nil
            }
            if failed != nil { self.changed() }
        }
    }

    /// Sets the test slots of a machine.
    func setTestSlots(_ machine: String, _ slots: Int) {
        setVerify(machine, key: "slots") { $0.slots = slots }
    }

    /// Lets a machine take heavy runs from the other machines, or not.
    func setTakeRemote(_ machine: String, _ on: Bool) {
        setVerify(machine, key: "takeRemote") { $0.takeRemote = on }
    }

    private func setVerify(_ machine: String, key: String, _ edit: @escaping (inout VerifyMachineSettings) -> Void) {
        guard var settings = snapshot.verify[machine], let client = daemon(machine) else { return }
        edit(&settings)
        let new = settings
        Task { @MainActor in
            let failed = await self.call("Test slots on \(machine)") { _ in
                self.snapshot.verify[machine] = try await client.setVerifyMachineSettings(new)
                let me = self.snapshot.info?.machine.rawValue ?? self.desk().machine()
                self.desk().action(.settingsChanged, item: nil, verb: "settings", "Verify settings of \(machine) changed from \(me)",
                                   payload: ["section": .string("verify"), "keys": .array([.string(key)]), "from": .string(me)])
                return nil
            }
            if failed != nil { self.changed() }
        }
    }

    /// Sets what runs go to other machines. The order stays. The home daemon writes the settings.changed row.
    func setPlace(_ p: VerifyPlace) {
        guard snapshot.placement != nil else { return }
        putPlacement("Send runs to other machines", VerifyPlacement(order: snapshot.placement?.order ?? [], place: p))
    }

    /// Moves a machine one place up (-1) or down (+1) in the order, and sends the full order shown on the page.
    func move(_ machine: String, by delta: Int) {
        guard let v = model.verify, v.editable else { return }
        var order = v.rows.map(\.machine)
        guard let i = order.firstIndex(of: machine), order.indices.contains(i + delta) else { return }
        order.swapAt(i, i + delta)
        putPlacement("Move \(machine)", VerifyPlacement(order: order, place: v.place))
    }

    private func putPlacement(_ what: String, _ p: VerifyPlacement) {
        let me = snapshot.info?.machine.rawValue
        let home = model.machines.first(where: \.home)?.name
        guard let client = home == nil || home == me ? local : daemon(home ?? "") else { return }
        Task { @MainActor in
            let failed = await self.call(what) { _ in
                self.snapshot.placement = try await client.setVerifyPlacement(p)
                return nil
            }
            if failed != nil { self.changed() }
        }
    }

    func setMuted(_ machine: String, _ on: Bool) {
        if on { MACHINES.muted.insert(machine) } else { MACHINES.muted.remove(machine) }
        configChanged()
    }

    /// The machine that runs the agent sessions. This Mac is the default, kept as nil.
    func setSessions(_ machine: String) {
        MACHINES.sessions = machine == snapshot.info?.machine.rawValue ? nil : machine
        configChanged()
    }

    /// The answer to the hooks question. Yes installs the hooks that are missing.
    func consent(_ yes: Bool) {
        MACHINES.hooksConsent = yes
        saveConfig()
        if yes { installHooks(model.missingHooks) } else { changed() }
    }

    /// The page asks once, when the daemon runs and a hook is missing.
    var wantsConsent: Bool { !frozen && config().hooksConsent == nil && snapshot.info != nil && !model.missingHooks.isEmpty }

    private func configChanged() {
        saveConfig()
        hub?.onLinks()
        changed()
    }
}

// MARK: Page

extension SettingsPage {
    func machines(_ b: NSStackView) {
        let c = MachinesController.shared
        c.loadIfStale()
        let m = c.model
        b.addFull(NSTextField.text("The Macs and boxes that run your agents. OverSire gets live session state from the daemon on each one.",
                                   size: 12.5, color: Palette.dim, lines: 2))
        // A recovery of the home shows this banner one time for each `group.home_recovered` row.
        if let r = c.recovery {
            b.addFull(Banner(.info, title: r.text, actions: [ActionButton("Dismiss") { [weak self] in c.dismissRecovery(); self?.reload() }]))
        }
        if let n = c.notice {
            b.addFull(Banner(.warning, title: n, actions: [ActionButton("Dismiss") { [weak self] in c.notice = nil; self?.reload() }]))
        }
        if c.reading { machineReading(b); return }
        machineMode(b, m.mode)
        if m.state == .noDaemon { machineSetup(b, m) }
        if m.state == .solo && !m.found.isEmpty { machineFound(b, m) }
        if m.state != .noDaemon || !m.machines.isEmpty { machineList(b, m) }
        if !m.devices.isEmpty { machineDevices(b, m) }
        machineVerify(b, m)
        machineRuntimes(b, m)
        if m.state != .noDaemon { machineAgents(b, m); machineHooks(b, m); machineDaemon(b, m) }
        if c.wantsConsent, MachineSheets.open == nil {
            DispatchQueue.main.async { [weak self] in
                guard let w = self?.view.window, MachineSheets.open == nil, c.wantsConsent else { return }
                MachineSheets.consent(over: w) { c.consent($0) }
            }
        }
    }

    private static let runSessionsNote = "Work, Intake and cleanup use the agent sessions of this machine. Each machine gives its questions."

    // The first read: gray rows, not the setup card, so the page does not say "no daemon" for a short time.
    private func machineReading(_ b: NSStackView) {
        let head = NSStackView(h: [Spinner(size: .mini), NSTextField.text("Reading the daemons…", size: 11.5, color: Palette.dim)], spacing: 6)
        let v = NSStackView(v: [SectionTitle(SettingsAnchor.machines.title, action: head)], spacing: 6)
        let card = ListCard()
        for w: CGFloat in [110, 80] {
            card.add(Row([Skeleton(width: 16, height: 16), NSStackView(v: [Skeleton(width: w), Skeleton(width: 150, height: 8)], spacing: 6),
                          Spacer(), Skeleton(width: 64, height: 18)], height: 54, label: "Machine, loading"))
        }
        let pop = PopUp(["Loading…"], selected: 0, label: "Run sessions on") { _ in }
        pop.isEnabled = false
        card.add(Row([TwoLine("Run sessions on", Self.runSessionsNote, lines: 2), Spacer(), pop], height: 62, label: "Run sessions on, loading"))
        v.addFull(card)
        v.identifier = SettingsAnchor.machines.id
        b.addFull(v)
    }

    private func machineMode(_ b: NSStackView, _ k: MachinesModel.Mode) {
        let note = NSTextField.text(k.note, size: 11.5, color: Palette.dim, lines: 2)
        var sub: NSView = note
        if k.reason != nil { sub = NSStackView(h: [Glyph("info.circle", color: Palette.dim, size: 12), note], spacing: 5) }
        let seg = Segmented(["Full", "Client"], selected: k.mode == .client ? 1 : 0, label: "Mode", enabled: k.enabled) { [weak self] i in
            self?.confirmMode(k, to: i == 1 ? .client : .full)
        }
        var rows: [NSView] = [Row([TwoLine("This Mac", subView: sub, lines: 1), Spacer(), seg], height: 62, label: "Mode, \(k.mode == .client ? "Client" : "Full")")]
        if k.mode == .client {
            rows.append(Row([TwoLine(k.dataTitle, k.dataNote, lines: 2), Spacer(), Pill(k.dataTone)], height: 56, label: k.dataTitle))
            rows.append(Row([TwoLine("Accounts of this Mac", k.accountsNote, lines: 2), Spacer()], height: 56, label: "Accounts of this Mac"))
        }
        b.addFull(section(.mode, rows))
    }

    // The switch restarts the app. Cancel puts the control back.
    private func confirmMode(_ k: MachinesModel.Mode, to: AppMode) {
        guard to != k.mode else { return }
        let spec = AlertConfirm.Spec(title: k.confirmTitle(to: to), info: k.confirmInfo(to: to), buttons: [k.confirmButton(to: to), "Cancel"])
        AlertConfirm.show(spec, in: view.window) { [weak self] a in
            guard a.button == 0 else { self?.reload(); return }
            self?.data.actions.click("machine.mode", ["mode": .string(to.rawValue)], in: self?.view.window, asked: true) { _ in self?.reload() }
        }
    }

    private func machineSetup(_ b: NSStackView, _ m: MachinesModel) {
        let busy = MachinesController.shared.busy
        let install = ActionButton(busy ? "Installing…" : m.installed ? "Install again" : "Install", style: .primary) {
            MachinesController.shared.install()
        }
        install.isEnabled = !busy
        let note = m.installed
            ? "The oversire CLI is at \(m.path), but the daemon does not answer on loopback :7690."
            : m.sessionsMachine != nil
            ? "OverSire shows the agent sessions of your machines. Install the daemon to run sessions on this Mac too."
            : "The daemon sends session state the moment an agent stops or asks a question. Without it, OverSire shows no agent sessions."
        let text = NSStackView(v: [NSTextField.text(m.setupTitle, size: 13.5, weight: .semibold),
                                   NSTextField.text(note, size: 12, color: Palette.dim, lines: 3),
                                   NSTextField.text("Installs \(m.path) from the GitHub release, checks the signature, then runs oversire daemon install. No password.",
                                                    size: 11.5, color: Palette.dim, lines: 3, mono: true)], spacing: 5)
        text.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(h: [Glyph("desktopcomputer", color: Palette.mut, size: 18), text, install], spacing: 14, align: .top)
        b.addFull(section(.thisMac, [Padded(row, vertical: 16, side: 16)]))
        b.addFull(section(.joinOnly, [Row([TwoLine("Join with code",
                                                    "For a Mac that only shows the agents of other machines. Get the code from \"Add machine\" on a member.",
                                                    lines: 2), Spacer(), joinCodeButton(.plain)], height: 66, label: "Join with code")]))
    }

    private func machineFound(_ b: NSStackView, _ m: MachinesModel) {
        let rows: [NSView] = m.found.enumerated().map { i, f in
            Row([Glyph(f.info.roles.contains("runner") ? "server.rack" : "laptopcomputer", color: Palette.mut, size: 16),
                 TwoLine(f.name, f.detail), Spacer(),
                 ActionButton("Join", style: i == 0 ? .primary : .plain) { [weak self] in self?.ask(f.info) }],
                height: 52, label: "Found \(f.name)")
        }
        let v = NSStackView(v: [SectionTitle(SettingsAnchor.found.title)], spacing: 6)
        let card = ListCard()
        rows.forEach { card.add($0) }
        v.addFull(card)
        v.addFull(NSTextField.text("Join sends a request. A member approves it once. After that, this Mac sees all members.",
                                   size: 11.5, color: Palette.dim, lines: 2))
        v.identifier = SettingsAnchor.found.id
        b.addFull(v)
    }

    private func machineList(_ b: NSStackView, _ m: MachinesModel) {
        let c = MachinesController.shared
        let canEdit = m.daemon != nil
        var actions: [NSView] = [joinCodeButton(.link)]
        if canEdit { actions.append(ActionButton("Add machine…") { [weak self] in self?.addMachine() }) }
        // A later read keeps the list and shows only this spinner.
        actions.insert(NotifiedView(MachinesController.loadingChanged, object: c) {
            guard c.loading else { return NSStackView(h: [], spacing: 0) }
            let s = Spinner(size: .mini)
            s.toolTip = "Reading the daemons…"
            s.setAccessibilityLabel("Reading the daemons")
            return s
        }, at: 0)
        let v = NSStackView(v: [SectionTitle(m.title, action: NSStackView(h: actions, spacing: 10))], spacing: 6)
        if let p = m.updateProblem {
            var fixes: [NSView] = []
            if let this = m.machines.first(where: { $0.isThis && $0.fix == .move }) {
                fixes.append(ActionButton(this.fixTitle ?? "") { c.fixUpdate(this.name) })
            }
            let retry = m.machines.filter { $0.fix == .retry && ($0.isThis || $0.online) }
            if !retry.isEmpty {
                let again = ActionButton("Try again") { retry.forEach { c.fixUpdate($0.name) } }
                again.isEnabled = retry.contains { !c.updating.contains($0.name) }
                fixes.append(again)
            }
            v.addFull(Banner(.warning, title: p.title, body: p.body, actions: fixes))
        }
        if let text = m.mismatch {
            let all = ActionButton("Update all") { c.updateAll() }
            all.isEnabled = m.machines.contains { $0.canUpdate && !c.updating.contains($0.name) }
            v.addFull(Banner(.warning, title: "Different oversire versions", body: text, actions: [all]))
        }
        let card = ListCard()
        for x in m.machines {
            var badges: [NSView] = [NSTextField.text(x.name, size: 13, weight: .medium)]
            if x.isThis { badges.append(NSTextField.text("this Mac", size: 11.5, color: Palette.dim)) }
            if x.home { badges.append(Chiplet("HOME")) }
            if x.worker { badges.append(Chiplet("WORKER")) }
            if x.runner { badges.append(Chiplet("RUNNER")) }
            if x.client {
                // Another idea than the role CLIENT: the app on this machine is in Client mode.
                let mode = Chiplet("CLIENT MODE", symbol: "eye")
                mode.setAccessibilityLabel("Client mode")
                mode.toolTip = "The app on \(x.name) is in Client mode. It reads the data of the home."
                badges.append(mode)
            }
            if x.muted { badges.append(Chiplet("MUTED", symbol: "speaker.slash")) }
            if x.runsSessions { badges.append(Chiplet("SESSIONS", symbol: "terminal")) }
            var host: [NSView] = [NSTextField.text(x.hostText, size: 11.5, color: Palette.dim, mono: true)]
            if let e = x.updateError {
                let failed = Pill(Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: "Update failed"))
                failed.toolTip = e
                host.append(failed)
            }
            let name = NSStackView(v: [NSStackView(h: badges, spacing: 6), NSStackView(h: host, spacing: 8)], spacing: 3)
            name.setContentHuggingPriority(.init(1), for: .horizontal)
            let status = Pill(Tone(symbol: x.online ? "circle.fill" : "circle", color: x.online ? Palette.ok : Palette.dim, word: x.status))
            let sessions = Pill(x.waiting > 0 ? Tone(symbol: "exclamationmark.circle.fill", color: Palette.warn, word: x.sessionsText)
                                              : x.limited > 0 ? Tone(symbol: "hourglass.circle.fill", color: Palette.limit, word: x.sessionsText)
                                              : Tone(symbol: "terminal", color: Palette.dim, word: x.sessionsText))
            // Only the app on the home Mac makes another machine the home.
            let tips = m.here ? ["Make home", "Mute sessions", "Remove…"] : ["Mute sessions", "Remove…"]
            let more = IconButton("ellipsis.circle", label: "More for \(x.name)", tip: tips.joined(separator: " · "))
            let menu = NSMenu()
            if m.here {
                let make = ClosureItem("Make home") { [weak self] in self?.confirmHome(x.name) }
                make.isEnabled = canEdit && !x.home
                menu.addItem(make)
            }
            menu.autoenablesItems = false
            let mute = ClosureItem("Mute sessions") { c.setMuted(x.name, !x.muted) }
            mute.state = x.muted ? .on : .off
            menu.addItem(mute)
            menu.addItem(.separator())
            let remove = ClosureItem("Remove…") { [weak self] in self?.confirmRemove(x.name, group: m.groupName) }
            remove.isEnabled = canEdit && !x.isThis
            menu.addItem(remove)
            more.menu = menu
            more.target = MenuOpener.shared
            more.action = #selector(MenuOpener.open(_:))
            var cells: [NSView] = [Glyph(x.runner && !x.isThis ? "server.rack" : "laptopcomputer", color: Palette.mut, size: 16), name, Spacer(),
                                   status, sessions]
            // This Mac has the fix in the banner and in the Daemon section.
            if x.updateError != nil {
                if let title = x.fixTitle, !x.isThis && x.online {
                    let busy = c.updating.contains(x.name)
                    let fix = ActionButton(busy ? "Updating…" : title) { c.fixUpdate(x.name) }
                    fix.isEnabled = !busy
                    fix.setAccessibilityLabel("\(title) for oversire on \(x.name)")
                    cells.append(fix)
                }
            } else if x.behind && !x.isThis && x.online {
                // This Mac updates from the Daemon section.
                let busy = c.updating.contains(x.name)
                let up = ActionButton(busy ? "Updating…" : "Update") { c.update(x.name) }
                up.isEnabled = !busy
                up.setAccessibilityLabel("Update oversire on \(x.name)")
                cells.append(up)
            }
            card.add(Row(cells + [more], height: 54, label: x.label))
        }
        if !m.sessionChoices.isEmpty {
            let titles = m.sessionChoices.map { n in m.machines.first { $0.name == n }?.isThis == true ? "\(n) (this Mac)" : n }
            let picked = m.sessionsMachine.flatMap { m.sessionChoices.firstIndex(of: $0) }
            let pop = PopUp(titles + (picked == nil ? ["None"] : []), selected: picked ?? titles.count, label: "Run sessions on") { i in
                if i < m.sessionChoices.count { c.setSessions(m.sessionChoices[i]) }
            }
            if let l = offlineLink { pop.lock(l.refusal(l.homeName ?? data.clientName) ?? "") }
            card.add(Row([TwoLine("Run sessions on", Self.runSessionsNote, lines: 2), Spacer(), pop], height: 62, label: "Run sessions on"))
        }
        if let a = m.automations { card.add(automationsRow(a)) }
        v.addFull(card)
        v.addFull(NSTextField.text(m.here ? "Home keeps the shared OverSire state and runs the automations. Use the row menu to make another machine home."
                                         : "Home keeps the shared OverSire state and runs the automations. Only the app on the home Mac can make another machine home.",
                                    size: 11.5, color: Palette.dim, lines: 2))
        v.identifier = SettingsAnchor.machines.id
        b.addFull(v)
    }

    private func machineDevices(_ b: NSStackView, _ m: MachinesModel) {
        let rows: [NSView] = m.devices.map { d in
            var chips: [NSView] = [Chiplet(d.kindText.uppercased(), symbol: d.symbol)]
            // The role CLIENT: the machine of the device has no member daemon.
            if d.client {
                let role = Chiplet("CLIENT")
                role.toolTip = "\(d.machine) has no daemon. Its app and CLI get their data from the home."
                chips.append(role)
            }
            let title = NSStackView(h: [NSTextField.text(d.name, size: 13, weight: .medium)] + chips, spacing: 6)
            let name = NSStackView(v: [title, NSTextField.text(d.detail, size: 11.5, color: Palette.dim, mono: true)], spacing: 3)
            name.setContentHuggingPriority(.init(1), for: .horizontal)
            let revoke = ActionButton("Revoke…") { [weak self] in self?.confirmRevoke(d) }
            revoke.isEnabled = m.revokeTip == nil
            revoke.toolTip = m.revokeTip
            revoke.setAccessibilityLabel("Revoke \(d.name)")
            return Row([Glyph(d.symbol, color: Palette.mut, size: 16), name, Spacer(), revoke], height: 54, label: d.label)
        }
        let v = NSStackView(v: [SectionTitle(SettingsAnchor.devices.title)], spacing: 6)
        let card = ListCard()
        rows.forEach { card.add($0) }
        v.addFull(card)
        let note = m.revokeTip.map { "Apps and CLIs that use the daemons of the group. \($0)" }
            ?? "Apps and CLIs that use the daemons of the group. Revoke stops the credential of one device."
        v.addFull(NSTextField.text(note, size: 11.5, color: Palette.dim, lines: 2))
        v.identifier = SettingsAnchor.devices.id
        b.addFull(v)
    }

    static let testSlotsNote = "Tests that run at the same time. Other machines can send runs here when \"Take runs\" is on."
    static let slotChoices = Array(1...8)

    private func automationsRow(_ a: MachinesModel.Automations) -> NSView {
        let c = MachinesController.shared
        let tone: Tone
        switch a.state {
        case .here: tone = Tone(symbol: "checkmark.circle", color: Palette.ok, word: a.status)
        case .away(_, .some): tone = Tone(symbol: "laptopcomputer", color: Palette.acc, word: a.status)
        // The app on the home is closed, or the home is offline: the automations pause.
        case .away, .paused: tone = Tone(symbol: "exclamationmark.triangle", color: Palette.warn, word: a.status)
        }
        // The line that names the recovery command makes a third line.
        let lines = a.recover == nil ? 2 : 3
        let note = NSTextField.text(a.detail, size: 11.5, color: Palette.dim, lines: lines)
        var cells: [NSView] = [TwoLine("Automations", subView: note), Spacer(), Pill(tone)]
        // "Retry" asks the home daemon again after a pause.
        if let verb = a.action {
            let busy = c.automationCall == verb
            let b = ActionButton(busy ? "Retrying…" : verb) { if case .paused = a.state { c.retryAutomations() } }
            b.isEnabled = c.automationCall == nil
            b.setAccessibilityLabel("Retry the automations")
            cells.append(b)
        }
        return Row(cells, height: a.recover == nil ? 66 : 82, label: "Automations, \(a.status)")
    }

    private func machineRuntimes(_ b: NSStackView, _ m: MachinesModel) {
        guard !m.runtimes.isEmpty else { return }
        let c = MachinesController.shared
        let rows: [NSView] = m.runtimes.map { r in
            let tone: Tone
            switch r.state {
            case .live, .running: tone = Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: r.status)
            case .textOnly, .down: tone = Tone(symbol: "exclamationmark.circle.fill", color: Palette.warn, word: r.status)
            case .connecting: tone = Tone(symbol: "circle.dashed", color: Palette.acc, word: r.status)
            case .missing: tone = Tone(symbol: "circle.dashed", color: Palette.dim, word: r.status)
            }
            var cells: [NSView] = [Glyph("terminal", color: Palette.mut, size: 16), TwoLine(r.title, r.detail, lines: 2), Spacer(), Pill(tone)]
            let call = c.runtimeCalls[r.key]
            if r.canRetry {
                let retry = ActionButton(call == "Retry" ? "Retrying…" : "Retry") { c.retry(r.machine, runtime: r.id) }
                retry.isEnabled = call == nil
                retry.setAccessibilityLabel("Retry \(r.title)")
                cells.append(retry)
            }
            if r.canPair {
                let pair = ActionButton(call == "Pair" ? "Pairing…" : r.paired ? "Pair again…" : "Pair…", style: r.paired ? .plain : .primary) { [weak self] in
                    self?.askPair(r)
                }
                pair.isEnabled = call == nil
                pair.setAccessibilityLabel("Pair \(r.title)")
                cells.append(pair)
            }
            if r.canUnpair {
                let unpair = ActionButton(call == "Unpair" ? "Unpairing…" : "Unpair", style: .plain) { [weak self] in self?.askUnpair(r) }
                unpair.isEnabled = call == nil
                unpair.setAccessibilityLabel("Unpair \(r.title)")
                cells.append(unpair)
            }
            return Row(cells, height: r.note == nil ? 52 : 62, label: "\(r.title), \(r.status)\(r.note.map { ", \($0)" } ?? "")")
        }
        let v = NSStackView(v: [SectionTitle(SettingsAnchor.runtimes.title)], spacing: 6)
        let card = ListCard()
        rows.forEach { card.add($0) }
        v.addFull(card)
        v.addFull(NSTextField.text("Each daemon drives the runtimes of its own machine. Live: the session view has color and keys. "
                                   + "Text only: the daemon reads the screen as text.", size: 11.5, color: Palette.dim, lines: 2))
        v.identifier = SettingsAnchor.runtimes.id
        b.addFull(v)
    }

    // Agents on each machine: can each agent start there, and can each machine get the secrets from home.
    private func machineAgents(_ b: NSStackView, _ m: MachinesModel) {
        let catalog = data.agentCatalog
        let places = m.agentPlaces
        let table = AgentMachineTable(agents: catalog.agents, defaults: PROJECTS_CFG.runtime.agents.filter { a in !catalog.agents.contains { $0.name == a } },
                                      places: places, this: places.this)
        guard !table.lines.isEmpty, !table.columns.isEmpty else { return }
        var cells: [[NSView]] = []
        var head: [NSView] = [NSTextField.text("", size: 11)]
        for c in table.columns {
            head.append(NSStackView(v: [NSTextField.text(c.name, size: 12, weight: .semibold), NSTextField.text(c.note, size: 11, color: Palette.dim)], spacing: 1))
        }
        cells.append(head)
        for l in table.lines {
            var name: [NSView] = [NSTextField.text(l.name, size: 12, weight: .medium, mono: true)]
            if let n = l.note { name.append(NSTextField.text(n, size: 11, color: Palette.dim)) }
            var row: [NSView] = [NSStackView(v: name, spacing: 1)]
            for (c, cell) in zip(table.columns, l.cells) {
                let color: NSColor = cell.hasPrefix("✓") ? Palette.ok : cell.hasPrefix("✕") ? Palette.bad : cell.hasPrefix("△") ? Palette.warn : Palette.dim
                let t = NSTextField.text(cell, size: 11.5, color: color)
                t.setAccessibilityLabel("\(l.name) on \(c.name): \(cell)")
                row.append(t)
            }
            cells.append(row)
        }
        let grid = NSGridView(views: cells)
        grid.rowSpacing = 10
        grid.columnSpacing = 18
        grid.yPlacement = NSGridCell.Placement.center
        grid.translatesAutoresizingMaskIntoConstraints = false
        let card = Card(spacing: 8)
        card.add(grid)
        let v = NSStackView(v: [SectionTitle("Agents on each machine")], spacing: 6)
        v.addFull(card)
        v.addFull(NSTextField.text("Work, Intake and cleanup start on the Run sessions on machine. The start menu shows an agent dim when it cannot run there. "
                                   + "Settings › Agents sets the machines of each agent.", size: 11.5, color: Palette.dim, lines: 2))
        b.addFull(v)
    }

    private func machineHooks(_ b: NSStackView, _ m: MachinesModel) {
        let c = MachinesController.shared
        var rows: [NSView] = m.hooks.map { h in
            let tone: Tone
            switch h.state {
            case _ where h.problem != nil: tone = Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: h.status)
            case .installed: tone = Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: h.status)
            case .untrusted, .outdated: tone = Tone(symbol: "exclamationmark.circle.fill", color: Palette.warn, word: h.status)
            case .missing, .unsupported: tone = Tone(symbol: "circle.dashed", color: Palette.dim, word: h.status)
            }
            var cells: [NSView] = [TwoLine(h.title, h.note, lines: 2), Spacer(), Pill(tone)]
            switch h.action {
            case .install: cells.append(ActionButton("Install hooks") { c.installHooks([h.name]) })
            case .remove: cells.append(ActionButton("Remove hooks") { c.removeHooks([h.name]) })
            case .none: break
            }
            return Row(cells, height: 54, label: "\(h.title) hooks: \(h.status)")
        }
        if rows.isEmpty {
            rows = [Padded(NSTextField.text("The daemon found no agent CLI on this Mac.", size: 12, color: Palette.dim))]
        } else {
            let old = m.ciRedirect == nil
            rows.append(SwitchRow("Send CI polls to OverSire",
                                  note: old ? "Update oversire to use this."
                                  : "Agents that run gh run watch, gh run view, gh run list, gh pr checks or glab ci get the oversire ci command instead. This saves the GitHub quota.",
                                  on: m.ciRedirect ?? false, enabled: !old) { c.setCIRedirect($0) })
            let oldVerify = m.verifyRedirect == nil
            rows.append(SwitchRow("Send tests to Verify",
                                  note: oldVerify ? "Update oversire to use this."
                                  : "Agents that run go test, swift test, xcodebuild test, npm test and other test commands get oversire verify instead. Runs wait in one queue and share results.",
                                  on: m.verifyRedirect ?? false, enabled: !oldVerify) { c.setVerifyRedirect($0) })
        }
        let v = NSStackView(v: [SectionTitle(SettingsAnchor.hooks.title)], spacing: 6)
        let card = ListCard()
        rows.forEach { card.add($0) }
        v.addFull(card)
        v.addFull(NSTextField.text("OverSire adds its own entries only. Your other hooks and Orca's hooks stay.", size: 11.5, color: Palette.dim))
        v.identifier = SettingsAnchor.hooks.id
        b.addFull(v)
    }

    private func machineDaemon(_ b: NSStackView, _ m: MachinesModel) {
        guard let d = m.daemon else { return }
        let where_ = ["loopback \(d.listen.loopback)", d.listen.tailscale.map { "tailnet \($0)" }].compactMap { $0 }.joined(separator: " · ")
        let runner = d.roles.contains("runner")
        var top: [NSView] = [TwoLine("oversire \(d.version)", where_), Spacer(), Pill(Tone(symbol: "circle.fill", color: Palette.ok, word: "Running"))]
        let c = MachinesController.shared
        let busy = c.busy || c.updating.contains(d.machine.rawValue)
        if let u = m.update {
            let up = ActionButton(busy ? "Updating…" : "Update to \(u)", style: .plain) { c.update(d.machine.rawValue) }
            up.isEnabled = !busy
            top.append(up)
        }
        let failed = m.updateStatus?.error != nil
        let move = m.updateStatus?.fix == .move
        let check = ActionButton(busy ? "Checking…" : move ? "Move to ~/.local/bin" : failed ? "Try again" : "Check now", style: .plain) {
            if move { c.fixUpdate(d.machine.rawValue) } else { c.update(d.machine.rawValue) }
        }
        check.isEnabled = !busy
        var cells: [NSView] = [TwoLine("Updates", subView: NSTextField.text(m.updateNote(), size: 11.5, color: Palette.dim, lines: 3)), Spacer()]
        if failed { cells.append(Pill(Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: "Failed"))) }
        let updates = Row(cells + [check], height: failed ? 80 : 66, label: "Updates, \(m.updateNote())")
        var rows: [NSView] = [
            Row(top, height: 52, label: "oversire \(d.version), running\(m.update.map { ", update to \($0)" } ?? "")"),
            Row([TwoLine("Runner", "Do work orders from the cloud hub and from your other Macs."), Spacer(),
                 Pill(runner ? Tone(symbol: "checkmark.circle.fill", color: Palette.acc, word: "On") : Tone(symbol: "circle", color: Palette.dim, word: "Off"))],
                height: 52, label: "Runner, \(runner ? "on" : "off")"),
        ]
        if let a = d.arbor { rows.append(arborRow(a, machine: d.machine.rawValue)) }
        rows += [updates, pathRow(m)]
        b.addFull(section(.daemon, rows))
    }

    /// The Arbor row of this Mac: the version, the state, and Open for the workspace list.
    private func arborRow(_ a: ArborInfo, machine: String) -> NSView {
        let version = a.version.map { " \($0)" } ?? ""
        let tone: Tone
        switch a.state {
        case .running: tone = Tone(symbol: "checkmark.circle.fill", color: Palette.ok, word: "Running")
        case .starting: tone = Tone(symbol: "circle.dashed", color: Palette.run, word: "Starting")
        case .off: tone = Tone(symbol: "circle", color: Palette.dim, word: "Off")
        case .old: tone = Tone(symbol: "exclamationmark.triangle.fill", color: Palette.warn, word: "Old")
        case .failed: tone = Tone(symbol: "exclamationmark.triangle.fill", color: Palette.bad, word: "Failed")
        case .unsupported: tone = Tone(symbol: "circle.dashed", color: Palette.dim, word: "Unsupported")
        default: tone = Tone(symbol: "circle", color: Palette.dim, word: a.state.rawValue)
        }
        var cells: [NSView] = [TwoLine("Arbor\(version)", "The Arbor hub of this Mac."), Spacer(), Pill(tone)]
        if let base = ArborBase.pick(a, machine: machine, local: true) {
            let raw = base.url.absoluteString
            if let url = URL(string: raw.hasSuffix("/") ? raw : raw + "/") {
                let open = ActionButton("Open", style: .plain) { NSWorkspace.shared.open(url) }
                open.setAccessibilityLabel("Open Arbor on \(machine)")
                open.toolTip = url.absoluteString
                cells.append(open)
            }
        }
        return Row(cells, height: 52, label: "Arbor\(version), \(a.state.rawValue)")
    }

    /// The daemon runs the CLI by its full path. PATH is only for a terminal.
    private func pathRow(_ m: MachinesModel) -> NSView {
        if let note = m.staleNote {
            let link = ActionButton("Link", style: .plain) { MachinesController.shared.linkOnPath() }
            return Row([TwoLine("Terminal command", note, lines: 2), Spacer(), link], height: 66, label: "Terminal command, old copy")
        }
        if m.onPath || !m.installed {
            return Row([TwoLine("Terminal command", m.path), Spacer(), Pill(Tone(symbol: "checkmark.circle.fill", color: Palette.acc, word: "In PATH"))],
                       height: 52, label: "Terminal command, in PATH")
        }
        let add = ActionButton("Add to PATH", style: .plain) { MachinesController.shared.linkOnPath() }
        return Row([TwoLine("Terminal command", "\(m.path) is not in PATH. The link in /usr/local/bin can ask for your password.", lines: 2),
                    Spacer(), add], height: 66, label: "Terminal command, not in PATH")
    }

    private func joinCodeButton(_ style: ActionButton.Style) -> ActionButton {
        ActionButton("Join with code…", style: style) { [weak self] in
            guard let w = self?.view.window, let hub = MachinesController.shared.hub else { return }
            MainActor.assumeIsolated { MachineSheets.joinCode(over: w, flow: hub.joins) }
        }
    }

    private func ask(_ found: DaemonInfo) {
        guard let w = view.window, let hub = MachinesController.shared.hub else { return }
        MainActor.assumeIsolated {
            let flow = hub.joins
            MachineSheets.waiting(over: w, flow: flow)
            Task { await flow.join(found: found) }
        }
    }

    private func addMachine() {
        MachinesController.shared.invite { [weak self] inv in
            guard let w = self?.view.window else { return }
            MachineSheets.add(over: w, invite: inv)
        }
    }

    private func askPair(_ r: MachinesModel.Runtime) {
        AlertConfirm.input("Pair \(r.title)",
                           info: "In \(r.name), open Settings and make a runtime pairing link. Pick This computer only. Paste the link here. "
                               + "The daemon on \(r.machine) checks the link, then keeps it in the Keychain.",
                           placeholder: "orca://pair?code=…", button: "Pair", width: 420, in: view.window) {
            MachinesController.shared.pair(r.machine, runtime: r.id, link: $0)
        }
    }

    private func askUnpair(_ r: MachinesModel.Runtime) {
        AlertConfirm.ask("Unpair \(r.title)?",
                         info: "The session view goes back to text only. The daemon forgets the link. The device stays in \(r.name) › Settings until you remove it there.",
                         button: "Unpair", in: view.window) { MachinesController.shared.unpair(r.machine, runtime: r.id) }
    }

    private func confirmRevoke(_ d: MachinesModel.Device) {
        AlertConfirm.ask(d.confirmTitle, info: d.confirmInfo, button: "Revoke", in: view.window) {
            Task { @MainActor in await MachinesController.shared.revoke(d) }
        }
    }

    private func confirmRemove(_ machine: String, group: String) {
        AlertConfirm.ask("Remove \(machine) from \(group)?",
                         info: "\(machine) gets no more state from the group, and its credential stops. To add it again, use Add machine.",
                         button: "Remove", in: view.window) { MachinesController.shared.remove(machine) }
    }

    // The store and the automations move to the machine. The daemon names an error on the page.
    private func confirmHome(_ machine: String) {
        let text = MachinesModel.homeConfirm(machine)
        AlertConfirm.ask(text.title, info: text.info, button: "Make home", in: view.window) { MachinesController.shared.setHome(machine) }
    }
}

/// Opens the menu of a button under it.
/// The banner of Work and the Session tab when this Mac needs a daemon. It has the install button of Settings › Machines.
enum DaemonBanner {
    static var shown: () -> Bool = { ENV.machines?.needsDaemon == true }
    /// The home machine when its daemon is too old to run actions, or nil. The app sets it.
    static var oldHome: () -> String? = { nil }

    static func rows() -> [PageRow] {
        if let home = oldHome() {
            return [PageRow("daemonOld", home) {
                Banner(.warning, title: "The OverSire daemon on \(home) is too old for this app. Run oversire update there.")
            }]
        }
        guard shown() else { return [] }
        let busy = DaemonSetup.shared.busy
        return [PageRow("daemon", busy) {
            let install = ActionButton(busy ? "Installing…" : "Install", style: .primary) { MachinesController.shared.install() }
            install.isEnabled = !busy
            return Banner(.warning, title: "Install the OverSire daemon to see agent sessions",
                          body: "The daemon on this Mac runs the agent sessions and sends their state. Installs the oversire CLI from the GitHub release.",
                          actions: [install])
        }]
    }
}

final class MenuOpener: NSObject {
    static let shared = MenuOpener()
    @objc func open(_ sender: NSButton) {
        sender.menu?.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }
}

// MARK: Sheets

/// A small dialog: a title, notes, a code box, and buttons. Return presses the primary button, Escape the cancel button.
/// It shows as a sheet on a window, or alone when no window is open.
final class DialogSheet: NSWindow {
    let stack = NSStackView(v: [], spacing: 12)
    private(set) var cancelButton: ActionButton?
    private(set) var primaryButton: ActionButton?
    private(set) var extraButton: ActionButton?
    private let foot = NSStackView(h: [], spacing: 8)
    private var onCancel: () -> Void = {}
    private var timer: Timer?
    var onClose: () -> Void = {}

    init(title: String, width: CGFloat = 460) {
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 200), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false
        autorecalculatesKeyViewLoop = true
        let card = Box(fill: Palette.panel, border: nil, radius: 0)
        card.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 22),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -22),
            card.widthAnchor.constraint(equalToConstant: width),
        ])
        contentView = card
        setTitle(title)
    }

    private let heading = NSTextField.text("", size: 15, weight: .semibold, lines: 2)

    func setTitle(_ t: String) {
        title = t
        heading.stringValue = t
        heading.setAccessibilityRole(.staticText)
        if heading.superview == nil { stack.addFull(heading) }
    }

    func note(_ s: String, mono: Bool = false, color: NSColor = Palette.dim) -> NSTextField {
        let f = NSTextField.text(s, size: mono ? 12 : 12.5, color: color, lines: 4, mono: mono)
        stack.addFull(f)
        return f
    }

    /// A large code, for example "mbp · K7Q2-M9XD".
    @discardableResult
    func code(_ s: String, label: String) -> NSTextField {
        let box = Box(fill: Palette.raise, border: Palette.line, radius: 10)
        let f = NSTextField.text(s, size: 26, weight: .semibold, mono: true)
        f.alignment = .center
        f.setAccessibilityLabel(label)
        box.addSubview(f)
        NSLayoutConstraint.activate([
            f.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 14), f.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -14),
            f.topAnchor.constraint(equalTo: box.topAnchor, constant: 14), f.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -14),
        ])
        stack.addFull(box)
        return f
    }

    /// A line that counts down to `end` each second.
    func countdown(to end: Date, _ text: @escaping (String) -> String) -> NSTextField {
        let f = note("")
        let tick = { f.stringValue = text(DialogSheet.clock(end.timeIntervalSinceNow)) }
        tick()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in tick() }
        return f
    }

    static func clock(_ s: TimeInterval) -> String {
        let n = max(0, Int(s.rounded()))
        return String(format: "%d:%02d", n / 60, n % 60)
    }

    /// cancel: Escape. primary: Return. extra: a second action at the left of cancel.
    /// onPrimary stays the last parameter, so that a trailing closure is the primary action.
    func buttons(cancel: String, primary: String? = nil, extra: String? = nil, onCancel: @escaping () -> Void, onExtra: (() -> Void)? = nil,
                 onPrimary: (() -> Void)? = nil) {
        foot.arrangedSubviews.forEach { $0.removeFromSuperview() }
        self.onCancel = onCancel
        let c = ActionButton(cancel, key: "\u{1b}") { onCancel() }
        cancelButton = c
        var views: [NSView] = [Spacer()]
        if let extra, let onExtra {
            let x = ActionButton(extra) { onExtra() }
            extraButton = x
            views.append(x)
        } else {
            extraButton = nil
        }
        views.append(c)
        if let primary, let onPrimary {
            let p = ActionButton(primary, style: .primary, key: "\r") { onPrimary() }
            primaryButton = p
            views.append(p)
        } else {
            primaryButton = nil
            c.keyEquivalent = "\r"   // the only button: Return and Escape both close
        }
        views.forEach(foot.addArrangedSubview)
        if foot.superview == nil { stack.addFull(foot) }
        recalculateKeyViewLoop()
    }

    override func cancelOperation(_ sender: Any?) {
        UILog.write("Dialog", "\(title): Escape")
        onCancel()
    }

    func present(over parent: NSWindow?) {
        MachineSheets.open = self
        if let parent, parent.isVisible {
            parent.beginSheet(self)
        } else {
            styleMask = [.titled, .closable]
            level = .floating
            center()
            NSApp.activate(ignoringOtherApps: true)
            makeKeyAndOrderFront(nil)
        }
        makeFirstResponder(stack.arrangedSubviews.first { $0 is NSTextField && ($0 as! NSTextField).isEditable } ?? primaryButton ?? cancelButton)
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        if let p = sheetParent { p.endSheet(self) } else { orderOut(nil) }
        if MachineSheets.open === self { MachineSheets.open = nil }
        onClose()
    }
}

/// The sheets of the Machines page. Main thread only.
enum MachineSheets {
    static weak var open: DialogSheet?
    static var windowNumber: Int? { open?.windowNumber }
    private static var observers: [Any] = []

    @discardableResult
    static func add(over w: NSWindow?, invite: GroupInvite) -> DialogSheet {
        let s = DialogSheet(title: "Add a machine")
        _ = s.note("On the new machine, open OverSire › Machines › Join with code. Or run the command below on a box with no app.")
        s.code("\(invite.via) · \(invite.code)", label: "Host \(invite.via), code \(invite.code)")
        let command = "oversire join \(invite.via) \(invite.code)"
        let cmd = NSTextField(labelWithString: command)
        cmd.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        cmd.isSelectable = true
        cmd.setAccessibilityLabel("Command for a box with no app")
        let copy = ActionButton("Copy") { RowActions.copy(command) }
        s.stack.addFull(NSStackView(h: [cmd, Spacer(), copy], spacing: 8))
        _ = s.countdown(to: invite.expiresAt) { "The code works once and expires in \($0)." }
        s.buttons(cancel: "Done") { [weak s] in s?.dismiss() }
        s.present(over: w)
        return s
    }

    @MainActor @discardableResult
    static func joinCode(over w: NSWindow?, flow: JoinFlow) -> DialogSheet {
        let s = DialogSheet(title: "Join with code")
        _ = s.note("Get the code from Add machine on a member of the group.")
        let host = NSTextField(), code = NSTextField()
        for (f, label, hint) in [(host, "Machine", "mbp or 100.97.81.23"), (code, "Code", "XXXX-XXXX")] {
            f.placeholderString = hint
            f.font = .monospacedSystemFont(ofSize: 12.5, weight: .regular)
            f.setAccessibilityLabel(label)
            f.translatesAutoresizingMaskIntoConstraints = false
            let v = NSStackView(v: [NSTextField.text(label, size: 12, weight: .medium), f], spacing: 5)
            f.widthAnchor.constraint(equalTo: v.widthAnchor).isActive = true
            s.stack.addFull(v)
        }
        let status = s.note("")
        status.isHidden = true
        let watcher = NotificationCenter.default.addObserver(forName: JoinFlow.changed, object: flow, queue: .main) { [weak s] _ in
            guard let s else { return }
            MainActor.assumeIsolated {
                switch flow.phase {
                case .sending(let h): status.stringValue = "Joining \(h)…"; status.textColor = Palette.dim; status.isHidden = false
                case .failed(let why): status.stringValue = "▲ " + why; status.textColor = Palette.bad; status.isHidden = false
                case .joined: s.dismiss()
                default: break
                }
            }
        }
        s.onClose = { NotificationCenter.default.removeObserver(watcher) }
        s.buttons(cancel: "Cancel", primary: "Join", onCancel: { [weak s] in flow.cancel(); s?.dismiss() }) {
            Task { await flow.join(host: host.stringValue, code: code.stringValue) }
        }
        s.present(over: w)
        s.makeFirstResponder(host)
        return s
    }

    /// The wait for the approval on a member. It closes when the member approves, and shows the reason when the join fails.
    @MainActor @discardableResult
    static func waiting(over w: NSWindow?, flow: JoinFlow) -> DialogSheet {
        let s = waiting(over: w, phase: flow.phase, expires: flow.expiresAt) { flow.cancel() }
        let watcher = NotificationCenter.default.addObserver(forName: JoinFlow.changed, object: flow, queue: .main) { [weak s] _ in
            guard let s else { return }
            MainActor.assumeIsolated {
                if case .joined = flow.phase { s.dismiss(); return }
                fill(s, phase: flow.phase, expires: flow.expiresAt) { flow.cancel() }
            }
        }
        s.onClose = { NotificationCenter.default.removeObserver(watcher) }
        return s
    }

    @MainActor @discardableResult
    static func waiting(over w: NSWindow?, phase: JoinFlow.Phase, expires: Date?, cancel: @escaping () -> Void) -> DialogSheet {
        let s = DialogSheet(title: "Join")
        fill(s, phase: phase, expires: expires, cancel: cancel)
        s.present(over: w)
        return s
    }

    @MainActor private static func fill(_ s: DialogSheet, phase: JoinFlow.Phase, expires: Date?, cancel: @escaping () -> Void) {
        s.stack.arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        switch phase {
        case .idle, .sending:
            let host: String
            if case .sending(let h) = phase { host = h } else { host = "the member" }
            s.setTitle("Sending the request to \(host)…")
            _ = s.note("The daemon on this Mac asks \(host) to admit it.")
        case .waiting(let confirm, let host):
            s.setTitle("Waiting for approval on \(host)")
            _ = s.note("Approve the request on \(host). Make sure that \(host) shows the same code.")
            s.code(confirm, label: "Code \(confirm)")
            if let expires { _ = s.countdown(to: expires) { "The request expires in \($0)." } }
        case .joined(let m):
            s.setTitle("Joined \(m)")
        case .failed(let why):
            s.setTitle("Could not join")
            _ = s.note("▲ " + why, color: Palette.bad)
        }
        let failed: Bool
        if case .failed = phase { failed = true } else { failed = false }
        s.buttons(cancel: failed ? "Close" : "Cancel") { [weak s] in cancel(); s?.dismiss() }
    }

    /// A join request on this member. The code must match the code on the new machine.
    @discardableResult
    static func approve(_ r: JoinRequestFrame, group: String, over w: NSWindow?, decide: @escaping (Bool) -> Void) -> DialogSheet {
        let s = DialogSheet(title: ApproveCenter.title(r, group: group))
        let t = approveTexts(r)
        _ = s.note(t.note)
        s.code(r.confirm, label: "Code \(r.confirm)")
        _ = s.note(t.from, mono: true)
        _ = s.countdown(to: r.expiresAt) { "The request expires in \($0)." }
        s.buttons(cancel: "Deny", primary: "Approve", onCancel: { [weak s] in decide(false); s?.dismiss() }) { [weak s] in
            decide(true)
            s?.dismiss()
        }
        s.present(over: w)
        return s
    }

    /// The note and the source line of the approve sheet.
    static func approveTexts(_ r: JoinRequestFrame) -> (note: String, from: String) {
        let check = "Approve only if \(r.machine) shows the same code. "
        switch r.kind {
        case .cli:
            return (check + "\(r.machine) can then run oversire commands on this Mac, also app commands and vendor CLIs.",
                    "from \(r.host) · the oversire CLI on \(r.machine)")
        case .app:
            return (check + "\(r.machine) can then see the sessions of all members.", "from \(r.host) · the app on \(r.machine)")
        default:
            return (check + "\(r.machine) can then see the sessions of all members and send work orders.", "from \(r.host) · the daemon on \(r.machine)")
        }
    }

    @discardableResult
    static func consent(over w: NSWindow?, answer: @escaping (Bool) -> Void) -> DialogSheet {
        let s = DialogSheet(title: "Install agent hooks for live status?")
        _ = s.note("OverSire adds entries to ~/.claude/settings.json and ~/.codex/hooks.json. Your other hooks and Orca's hooks stay.")
        _ = s.note("If you say no, OverSire still reads Orca, about each 20 s. You can change this later on this page.")
        s.buttons(cancel: "Not now", primary: "Install hooks", onCancel: { [weak s] in answer(false); s?.dismiss() }) { [weak s] in
            answer(true)
            s?.dismiss()
        }
        s.present(over: w)
        return s
    }
}
