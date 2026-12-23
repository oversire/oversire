import Foundation
import OverSireCore
import OverSireAssistant

// The `oversire` commands that the app runs (app-call.json). The local daemon sends each call on its WebSocket.
// The app runs only the actions of `allowed` and `humanOnly`, with no confirm. The event rows name the agent as the actor.
// Some of them leave the Mac (ci.dispatch, ci.approve). The agent rights of CIOps guard them (see `guarded`).
// Each action of the catalog has one decision: `allowed`, `humanOnly` or `excluded` (AppActionsParityTests).
// Each family sub-item of OVERSIRE-652 edits only its own block in the three sets. Keep one comment line for each block.
final class AppCalls: @unchecked Sendable {
    /// Run from the CLI by a human or an agent.
    static let allowed: Set<String> = [
        // existing
        "item.get", "item.list", "item.history", "item.markdown", "item.setEpic", "epic.list", "epic.show", "epic.plan", "epic.scope", "epic.create", "epic.update", "epic.close", "epic.addItems", "epic.removeItems", "epic.autoClose",
        "project.northStar", "project.setNorthStar", "project.review", "project.setReview", "project.links", "project.setLinks", "project.runbooks", "project.setRunbooks", "project.sessions", "project.setSessions", "review.openPR", "review.mergePR",
        "project.artifacts", "project.setArtifacts",
        "item.setStatus", "item.setPriority", "item.update", "item.edit", "item.comment", "item.assignMe", "item.assign", "item.start", "item.reopen",
        "item.create", "item.bindWorktree", "item.relate", "item.link", "item.attach", "project.statuses", "project.labels", "project.people", "search.all",
        "ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain",
        "ci.rerun", "ci.rerunJob", "ci.cancel", "ci.dispatch", "ci.approve",
        "vendor.list", "vendor.run", "vendor.skill", "vendor.install", "vendor.remove",
        "item.setLabels", "item.setAreas", "project.addLabel", "project.refresh", "intake.create", "intake.list", "intake.accept", "intake.decline", "intake.snooze", "intake.merge", "intake.edit", "people.list", "activity.list",
        // F-SES sessions and questions
        "question.list", "question.answer", "question.dismiss", "session.reveal", "session.history", "session.tail",
        "status.approve", "status.ask", "status.hold", "status.markBlocked", "status.snooze",
        // F-RB runbooks
        "runbook.list","runbook.get", "runbook.validate", "runbook.status", "runbook.create", "runbook.update", "runbook.fix", "runbook.setDefault", "runbook.undo",
        "runbook.approve", "runbook.pause", "runbook.resume", "runbook.retry", "runbook.skip",
        // F-RT runtimes, workspaces and worktrees
        // F-Q queue and planner
        "queue.list", "queue.add", "queue.remove", "queue.move", "queue.pin", "plan.list", "plan.accept", "plan.dismiss",
        "autopilot.get", "autopilot.preview", "autopilot.set", "autopilot.pause", "autopilot.resume", "autopilot.skip", "autopilot.list", "autopilot.pauseAll", "autopilot.resumeAll",
        // F-PR pull requests
        "pr.list", "pr.get", "pr.approve", "pr.requestChanges", "pr.comment", "pr.merge", "pr.close", "pr.deleteBranch",
        // F-CI CI, verify and test maps
        "run.ignore",
        // F-MAC machines and group
        "machine.sessions", "session.read", "order.get", "question.answerRemote",
        // F-MISC project, item, people, insights, groom, intake and daemon
        "work.context", "item.favorite", "intake.triageAll", "people.get", "project.updateSettings", "insights.summary", "cloud.status", "groom.undo",
        "alerts.show", "alerts.history",
        "app.loginItem",
        // Agents and accounts (OVERSIRE-887). An agent can read, save, test and check. A person removes, imports and sets secrets.
        "agent.list", "agent.get", "agent.save", "agent.test", "account.list", "account.get", "account.save", "account.check", "account.importScan",
        // F-ACC vendor and cloud accounts (OVERSIRE-889)
        "vendorAccount.list", "vendorAccount.check",
    ]

    /// Run from the CLI only when no agent runs the call (`call.agent == nil`).
    static let humanOnly: Set<String> = [
        // F-SES sessions and questions
        "session.start", "session.plan", "session.send",
        // F-RB runbooks
        "runbook.delete","runbook.start", "runbook.stop",
        // F-RT runtimes, workspaces and worktrees
        "worktree.remove",
        // F-Q queue and planner
        "queue.start", "queue.setSlots", "queue.setRules",
        // F-PR pull requests
        // F-CI CI, verify and test maps
        "finding.fix",
        // F-MAC machines and group
        "session.ask", "order.start",
        // F-MISC project, item, people, insights, groom, intake and daemon
        "item.markRead", "intake.delete", "item.closeSubItems",
        "alerts.set", "alerts.channelAdd", "alerts.channelTest", "alerts.channelRemove",
        "app.setLoginItem",
        // Agents and accounts (OVERSIRE-887)
        "agent.remove", "account.remove", "account.import",
        // F-ACC vendor and cloud accounts (OVERSIRE-889)
        "vendorAccount.add", "vendorAccount.remove", "cloud.login", "cloud.logout", "cloud.setEnabled",
    ]

    /// The `.outward` ids of `allowed`. An agent right guards each one. An `.outward` id without a right goes in `humanOnly`.
    static let guarded: Set<String> = [
        "ci.dispatch", "ci.approve",
        // F-PR pull requests
        "pr.approve", "pr.requestChanges", "pr.comment", "pr.merge", "pr.close", "pr.deleteBranch",
        // F-Q queue and planner: the confirm and the agent right agentsMay of the project
        "autopilot.set",
    ]

    /// An action with no command, and the reason: UI only, member only, a copy of a command, or not safe without a confirm.
    static let excluded: [String: String] = [
        // existing
        "app.refresh": "member only: a client app asks the home app for a mirror",
        "mirror.read": "member only: a client app reads the mirror of the home app",
        "settings.patch": "member only: a client app sends its settings to the home app",
        "machine.mode": "UI only: it restarts the app and refuses all callers but the user",
        "page.navigate": "UI only: it moves the page of the window (`oversire open` opens a page)",
        "page.current": "UI only: it reads the page of the window (`oversire open` opens a page)",
        "project.catalogRefresh": "UI only: it fills the project pickers of a client",
        "repo.catalogRefresh": "UI only: it fills the repo pickers of a client",
        "groom.apply": "UI only: its input is the lines of the Groom review page. Agents use `item` commands and `ticket applied groom`",
        "run.explain": "copy of `ci explain`",
        "run.list": "copy of `ci ls`",
        "run.get": "copy of `ci show`",
        "run.log": "copy of `ci logs`",
        "run.rerun": "copy of `ci rerun`",
        "run.rerunJob": "copy of `ci rerun --job`",
        "run.cancel": "copy of `ci cancel`",
        "finding.list": "copy of `verify findings`",
        "finding.get": "copy of `verify findings show`",
        "finding.ignore": "copy of `verify findings ignore`",
        "machine.list": "copy of `group show`",
        "machine.installHooks": "copy of `hooks install`",
        "machine.remove": "copy of `group remove`",
        "machine.setHome": "copy of `group home`",
        "runbook.markDone": "copy of `step done`",
        "session.list": "copy of `session ls`",
        // Agent limits (OVERSIRE-844)
        "limits.show": "copy of `agent account limits`",
        "limits.ack": "copy of `agent account limits ack`",
        "limits.setLevels": "copy of `agent account limits levels`",
        // Prices (OVERSIRE-902)
        "prices.list": "copy of `agent prices ls`",
        "prices.card": "copy of `agent prices show`",
        "prices.saveCard": "copy of `agent prices set`",
        "prices.removeCard": "copy of `agent prices rm`",
        "prices.setAccount": "copy of `agent account price`",
        // Agent time (OVERSIRE-931)
        "time.tie": "copy of `item time tie`",
        // Conductor runs (OVERSIRE-1151). The CLI calls the daemon routes of OVERSIRE-1149 directly.
        "conduct.list": "copy of `conduct status`",
        "conduct.status": "copy of `conduct status RUN`",
        "conduct.preview": "copy of `conduct start --dry-run`",
        "conduct.start": "copy of `conduct start` (the CLI start makes the calling session the conductor; the app launches one)",
        "conduct.pause": "copy of `conduct pause`",
        "conduct.resume": "copy of `conduct resume`",
        "conduct.stop": "copy of `conduct stop`",
        "conduct.openConductor": "UI only: it shows the conductor session in its terminal",
        // F-SES sessions and questions
        // F-RB runbooks
        // F-RT runtimes, workspaces and worktrees
        // F-Q queue and planner
        // F-PR pull requests
        // F-CI CI, verify and test maps
        // F-MAC machines and group
        // F-MISC project, item, people, insights, groom, intake and daemon
    ]

    /// Actions that change the setup or the Keychain of this Mac. A paired CLI on another Mac cannot run them.
    static let thisMacOnly: Set<String> = [
        "cloud.login", "cloud.logout", "cloud.setEnabled", "vendorAccount.add", "vendorAccount.remove", "app.setLoginItem",
        "vendor.install", "vendor.remove",
    ]

    /// The actions about the app or the setup of the Mac where the command runs. A daemon with no app does not send them to the home (OVERSIRE-1027). `run(_:)` does not use it.
    static let stayOnThisMac: Set<String> = thisMacOnly.union(["app.loginItem"])

    private let catalog: any ActionCatalog
    private let vendor: VendorCalls?
    private let humanOnlyIds: Set<String>
    private let machine: @Sendable () -> String
    private let flush: @Sendable () async -> Void
    private let post: @Sendable (AppCallResult) async throws -> Void

    /// `flush` gives the accounts to the daemon. It runs before the post of an account add or remove.
    /// `post` sends the result to the daemon that sent the call. `vendor` runs the vendor CLI calls. Not in the catalog.
    /// `humanOnly` is a test hook. The app uses `AppCalls.humanOnly`. `machine` is the name of this Mac in the group.
    init(catalog: any ActionCatalog, vendor: VendorCalls? = nil, humanOnly: Set<String> = AppCalls.humanOnly,
         machine: @escaping @Sendable () -> String = { EVENTS.machine() }, flush: @escaping @Sendable () async -> Void = {},
         post: @escaping @Sendable (AppCallResult) async throws -> Void) {
        self.catalog = catalog
        self.vendor = vendor
        humanOnlyIds = humanOnly
        self.machine = machine
        self.flush = flush
        self.post = post
    }

    /// A failed post is only logged: the daemon times out the call.
    func handle(_ call: AppCall) async {
        let r = await run(call)
        // The daemon does not use its copy until the new list comes.
        if ["vendorAccount.add", "vendorAccount.remove"].contains(call.action) { await flush() }
        do { try await post(r) } catch { log.error("app call \(call.id, privacy: .public) \(call.action, privacy: .public): the result did not post: \(error.localizedDescription, privacy: .public)") }
    }

    func run(_ call: AppCall) async -> AppCallResult {
        guard Self.allowed.contains(call.action) || humanOnlyIds.contains(call.action) else {
            return AppCallResult(id: call.id, status: .notAllowed, summary: "The app does not run \(call.action) from the CLI.")
        }
        if call.agent != nil, humanOnlyIds.contains(call.action) {
            return AppCallResult(id: call.id, status: .notAllowed, summary: "An agent cannot run \(call.action). Ask the user to run it.")
        }
        let thisMac = machine()
        let caller = call.caller(thisMac: thisMac)
        if case .remoteCLI = caller, Self.thisMacOnly.contains(call.action) {
            return AppCallResult(id: call.id, status: .notAllowed, summary: "\(call.action) runs only from a CLI on \(thisMac).")
        }
        if VendorCalls.actions.contains(call.action) {
            guard let vendor else { return AppCallResult(id: call.id, status: .notAllowed, summary: "The app does not run \(call.action) from the CLI.") }
            return await vendor.handle(call)
        }
        switch await catalog.run(call.action, ActionArgs(call.args, caller: caller)) {
        case .ok(let summary, let data, _): return AppCallResult(id: call.id, status: .ok, summary: summary, data: data)
        case .failed(let m): return AppCallResult(id: call.id, status: .failed, summary: m)
        case .notAllowed(let m): return AppCallResult(id: call.id, status: .notAllowed, summary: m)
        }
    }
}

extension AppCall {
    /// The caller of a call. A paired CLI on another Mac runs as that Mac (the rule of MemberCalls).
    func caller(thisMac: String) -> ActionCaller {
        guard let client, client.machine != thisMac else { return .cli(agent: agent) }
        return .remoteCLI(machine: client.machine, agent: agent)
    }
}
