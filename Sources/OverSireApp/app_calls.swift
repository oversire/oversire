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
        "item.get", "item.list", "item.history", "item.markdown", "item.setEpic", "epic.list", "epic.show", "epic.plan", "epic.create", "epic.update", "epic.close", "epic.addItems", "epic.removeItems",
        "project.northStar", "project.setNorthStar", "project.review", "project.setReview", "project.links", "project.setLinks", "review.openPR", "review.mergePR",
        "item.setStatus", "item.setPriority", "item.update", "item.edit", "item.comment", "item.assignMe", "item.assign", "item.start", "item.reopen",
        "item.create", "item.bindWorktree", "item.relate", "item.link", "item.attach", "project.statuses", "project.labels", "project.people", "search.all",
        "ci.log", "ci.jobs", "ci.workflows", "ci.refresh", "ci.explain",
        "ci.rerun", "ci.rerunJob", "ci.cancel", "ci.dispatch", "ci.approve",
        "vendor.list", "vendor.run", "vendor.skill", "vendor.install", "vendor.remove",
        "item.setLabels", "item.setAreas", "project.addLabel", "project.refresh", "intake.create", "intake.list", "intake.accept", "intake.decline", "intake.snooze", "intake.merge", "intake.edit", "people.list", "activity.list",
        // F-SES sessions and questions
        // F-RB runbooks
        // F-RT runtimes, workspaces and worktrees
        // F-Q queue and planner
        // F-PR pull requests
        // F-CI CI, verify and test maps
        // F-MAC machines and group
        // F-MISC project, item, people, insights, groom, intake and daemon
    ]

    /// Run from the CLI only when no agent runs the call (`call.agent == nil`).
    static let humanOnly: Set<String> = [
        // F-SES sessions and questions
        // F-RB runbooks
        // F-RT runtimes, workspaces and worktrees
        // F-Q queue and planner
        // F-PR pull requests
        // F-CI CI, verify and test maps
        // F-MAC machines and group
        // F-MISC project, item, people, insights, groom, intake and daemon
    ]

    /// The `.outward` ids of `allowed`. An agent right guards each one. An `.outward` id without a right goes in `humanOnly`.
    static let guarded: Set<String> = [
        "ci.dispatch", "ci.approve",
        // F-PR pull requests
    ]

    /// An action with no command, and the reason. A "gap: <family>" reason names a command that a family sub-item adds. That item moves the id out of this list.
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
        "item.closeSubItems": "copy of `item done KEY --sub-items`",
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
        // F-SES sessions and questions
        "question.list": "gap: F-SES",
        "question.answer": "gap: F-SES",
        "question.dismiss": "gap: F-SES",
        "session.start": "gap: F-SES",
        "session.send": "gap: F-SES",
        "session.reveal": "gap: F-SES",
        "session.history": "gap: F-SES",
        "session.tail": "gap: F-SES",
        "status.approve": "gap: F-SES",
        "status.ask": "gap: F-SES",
        "status.hold": "gap: F-SES",
        "status.markBlocked": "gap: F-SES",
        "status.snooze": "gap: F-SES",
        // F-RB runbooks
        "runbook.list": "gap: F-RB",
        "runbook.get": "gap: F-RB",
        "runbook.validate": "gap: F-RB",
        "runbook.status": "gap: F-RB",
        "runbook.create": "gap: F-RB",
        "runbook.update": "gap: F-RB",
        "runbook.setDefault": "gap: F-RB",
        "runbook.undo": "gap: F-RB",
        "runbook.delete": "gap: F-RB",
        "runbook.start": "gap: F-RB",
        "runbook.stop": "gap: F-RB",
        "runbook.approve": "gap: F-RB",
        "runbook.pause": "gap: F-RB",
        "runbook.resume": "gap: F-RB",
        "runbook.retry": "gap: F-RB",
        "runbook.skip": "gap: F-RB",
        // F-RT runtimes, workspaces and worktrees
        "worktree.remove": "gap: F-RT",
        // F-Q queue and planner
        "queue.list": "gap: F-Q",
        "queue.add": "gap: F-Q",
        "queue.remove": "gap: F-Q",
        "queue.move": "gap: F-Q",
        "queue.start": "gap: F-Q",
        "queue.setSlots": "gap: F-Q",
        "plan.accept": "gap: F-Q",
        "plan.dismiss": "gap: F-Q",
        // F-PR pull requests
        "pr.list": "gap: F-PR",
        "pr.get": "gap: F-PR",
        "pr.approve": "gap: F-PR",
        "pr.requestChanges": "gap: F-PR",
        "pr.comment": "gap: F-PR",
        "pr.merge": "gap: F-PR",
        "pr.close": "gap: F-PR",
        "pr.deleteBranch": "gap: F-PR",
        // F-CI CI, verify and test maps
        "run.ignore": "gap: F-CI",
        "finding.fix": "gap: F-CI",
        // F-MAC machines and group
        "machine.sessions": "gap: F-MAC",
        "session.read": "gap: F-MAC",
        "order.get": "gap: F-MAC",
        "session.ask": "gap: F-MAC",
        "order.start": "gap: F-MAC",
        "question.answerRemote": "gap: F-MAC",
        // F-MISC project, item, people, insights, groom, intake and daemon
        "groom.undo": "gap: F-MISC",
        "intake.triageAll": "gap: F-MISC",
        "intake.delete": "gap: F-MISC",
        "item.favorite": "gap: F-MISC",
        "item.markRead": "gap: F-MISC",
        "people.get": "gap: F-MISC",
        "project.updateSettings": "gap: F-MISC",
        "work.context": "gap: F-MISC",
        "insights.summary": "gap: F-MISC",
        "cloud.status": "gap: F-MISC",
    ]

    private let catalog: any ActionCatalog
    private let vendor: VendorCalls?
    private let humanOnlyIds: Set<String>
    private let post: @Sendable (AppCallResult) async throws -> Void

    /// `post` sends the result to the daemon that sent the call. `vendor` runs the vendor CLI calls. Not in the catalog.
    /// `humanOnly` is a test hook. The app uses `AppCalls.humanOnly`.
    init(catalog: any ActionCatalog, vendor: VendorCalls? = nil, humanOnly: Set<String> = AppCalls.humanOnly, post: @escaping @Sendable (AppCallResult) async throws -> Void) {
        self.catalog = catalog
        self.vendor = vendor
        humanOnlyIds = humanOnly
        self.post = post
    }

    /// A failed post is only logged: the daemon times out the call.
    func handle(_ call: AppCall) async {
        let r = await run(call)
        do { try await post(r) } catch { log.error("app call \(call.id, privacy: .public) \(call.action, privacy: .public): the result did not post: \(error.localizedDescription, privacy: .public)") }
    }

    func run(_ call: AppCall) async -> AppCallResult {
        guard Self.allowed.contains(call.action) || humanOnlyIds.contains(call.action) else {
            return AppCallResult(id: call.id, status: .notAllowed, summary: "The app does not run \(call.action) from the CLI.")
        }
        if call.agent != nil, humanOnlyIds.contains(call.action) {
            return AppCallResult(id: call.id, status: .notAllowed, summary: "An agent cannot run \(call.action). Ask the user to run it.")
        }
        if VendorCalls.actions.contains(call.action) {
            guard let vendor else { return AppCallResult(id: call.id, status: .notAllowed, summary: "The app does not run \(call.action) from the CLI.") }
            return await vendor.handle(call)
        }
        switch await catalog.run(call.action, ActionArgs(call.args, caller: .cli(agent: call.agent))) {
        case .ok(let summary, let data, _): return AppCallResult(id: call.id, status: .ok, summary: summary, data: data)
        case .failed(let m): return AppCallResult(id: call.id, status: .failed, summary: m)
        case .notAllowed(let m): return AppCallResult(id: call.id, status: .notAllowed, summary: m)
        }
    }
}
